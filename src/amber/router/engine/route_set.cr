require "uri"
require "./segment_view"

module Amber::Router
  # A tree which stores and navigates routes associated with a web application.
  #
  # A route set represents the branches of the tree, and each vertex
  # is a `Segment`. Leaf nodes are `TerminalSegment`s.
  #
  # ```
  # route_set = Amber::Router::RouteSet(Symbol).new
  # route_set.add "/get/", :root
  # route_set.add "/get/users/:id", :users
  # route_set.add "/get/users/:id/books", :users_books
  # route_set.add "/get/*/slug", :slug
  # route_set.add "/get/*", :catch_all
  # route_set.add "/get/posts/:page", :pages, {"page" => :numeric}
  #
  # route_set.formatted_s # => a textual representation of the routing tree
  #
  # route_set.find("/get/users/3").payload           # => :users
  # route_set.find("/get/users/3/books").payload     # => :users_books
  # route_set.find("/get/coffee_maker/slug").payload # => :slug
  # route_set.find("/get/made/up/url").payload       # => :catch_all
  #
  # route_set.find("/get/posts/123").found? # => true
  # route_set.find("/get/posts/one").found? # => false
  # ```
  class RouteSet(T)
    @trunk : RouteSet(T)?
    @route : T?
    @min_priority : Int32
    # How many tail starts a glob lookup keeps on the stack; deeper ones go
    # to an array allocated only when a request reaches that depth.
    private TAIL_STARTS_KEPT = 16
    # The most words a tail filter compares one by one.
    private MAX_TAIL_FILTER_WORDS = 32

    # Set only on a glob's own set: each depth a route has below the glob,
    # with the priority of the first route drawn at that depth, ordered by
    # that priority.
    @list_of_depth_priorities : Array({Int32, Int32})? = nil
    # Set only on a glob's own set: for each distance from the path's end
    # (index 0 is the last segment), the fixed words a route below the glob
    # has there, or nil once some route has a parameter there or the words
    # are too many to be worth comparing one by one. The filter only lets a
    # lookup stop early, so nil (any word) is always safe.
    @list_of_tail_filters : Array(Array(SegmentView)?)? = nil

    # Split segment storage by type for faster lookups.
    # Fixed segments use a Hash for O(1) lookup (the common case).
    # Variable segments are stored in a small Array (usually 0-2 per node).
    # At most one glob segment per node.
    # Terminal segments stored separately.
    @fixed_segments = Hash(String, FixedSegment(T)).new
    @fixed_span_segments = Hash(SegmentView, FixedSegment(T)).new
    @variable_segments = Array(VariableSegment(T)).new(initial_capacity: 2)
    @glob_segment : GlobSegment(T)? = nil
    @terminal_segments = Array(TerminalSegment(T)).new

    def initialize(@root = true)
      @insert_count = 0
      @min_priority = Int32::MAX
    end

    # How many paths have been added, optional expansions counted: the
    # priority the next path added will get.
    getter insert_count : Int32

    # The lowest priority (the earliest drawn path) anywhere below this set.
    def min_priority : Int32
      @min_priority
    end

    # Look for or create a subtree matching a given segment.
    private def find_subtree!(segment : String, constraints : Hash(String, ParamConstraint)) : Segment(T)
      if subtree = find_subtree segment
        subtree
      else
        case segment
        when .starts_with? ':'
          new_segment = VariableSegment(T).new(segment, constraints[segment.lchop(':')]?)
          @variable_segments.push new_segment
        when .starts_with? '*'
          new_segment = GlobSegment(T).new(segment)
          @glob_segment = new_segment
        else
          new_segment = FixedSegment(T).new(segment)
          @fixed_segments[segment] = new_segment
          @fixed_span_segments[SegmentView.new(segment)] = new_segment
        end

        new_segment
      end
    end

    # Look for and return a subtree matching a given segment.
    private def find_subtree(url_segment : String) : Segment(T)?
      # Check fixed segments first (O(1) hash lookup)
      if fixed = @fixed_segments[url_segment]?
        return fixed
      end

      # Check variable segments (O(n) but n is typically 0-2)
      @variable_segments.each do |segment|
        return segment if segment.literal_match? url_segment
      end

      # Check glob segment
      if glob = @glob_segment
        return glob if glob.literal_match? url_segment
      end

      nil
    end

    def routes? : Bool
      @fixed_segments.any? || @variable_segments.any? || !@glob_segment.nil? || @terminal_segments.any?
    end

    # Recursively search the routing tree for potential matches to a given path.
    protected def select_routes(path : Array(String), path_offset = 0) : Array(RoutedResult(T))
      accepting_terminal_segments = path_offset == path.size
      can_recurse = path_offset <= path.size - 1

      matches = [] of RoutedResult(T)

      # Check terminal segments
      if accepting_terminal_segments
        @terminal_segments.each do |terminal|
          matches << RoutedResult(T).new terminal
        end
      end

      if can_recurse
        current_segment = path[path_offset]

        # Check fixed segments (O(1) hash lookup)
        if fixed = @fixed_segments[current_segment]?
          matched_routes = fixed.route_set.select_routes(path, path_offset + 1)
          matched_routes.each do |matched_route|
            matches << matched_route
          end
        end

        # Check variable segments
        @variable_segments.each do |segment|
          next unless segment.match? current_segment

          matched_routes = segment.route_set.select_routes(path, path_offset + 1)
          matched_routes.each do |matched_route|
            matched_route[segment.parameter] = URI.decode current_segment
            matches << matched_route
          end
        end

        # Check glob segment
        if glob = @glob_segment
          glob_matches = glob.route_set.reverse_select_routes(path)

          glob_matches.each do |glob_match|
            if glob.parametric?
              glob_match.routed_result[glob.parameter] = URI.decode path[path_offset..glob_match.match_position].join('/')
            end

            matches << glob_match.routed_result
          end
        end
      end

      matches
    end

    # Recursively matches the right hand side of a glob segment.
    # Allows for routes like `/a/b/*/d/e` and `/a/b/*/f/g` to coexist.
    protected def reverse_select_routes(path : Array(String)) : Array(GlobMatch(T))
      matches = [] of GlobMatch(T)

      # Check terminal segments
      @terminal_segments.each do |terminal|
        match = GlobMatch(T).new terminal, path
        matches << match
      end

      # Check fixed segments
      @fixed_segments.each_value do |segment|
        glob_matches = segment.route_set.reverse_select_routes path

        glob_matches.each do |glob_match|
          if segment.match? glob_match.current_segment
            glob_match.match_position -= 1
            matches << glob_match
          end
        end
      end

      # Check variable segments
      @variable_segments.each do |segment|
        glob_matches = segment.route_set.reverse_select_routes path

        glob_matches.each do |glob_match|
          if segment.match? glob_match.current_segment
            if segment.parametric?
              # Defer decoding path paramter to `#select_routes` to avoid double decoding.
              glob_match.routed_result[segment.parameter] = glob_match.current_segment
            end

            glob_match.match_position -= 1
            matches << glob_match
          end
        end
      end

      matches
    end

    # Find a route which is compatible with a path.
    def find(path : String) : RoutedResult(T)
      segments = split_path path
      matches = select_routes(segments)

      case matches.size
      when 0
        RoutedResult(T).new nil
      when 1
        matches.first
      else
        matches.sort.first
      end
    end

    # Finds only the insertion-order winner and prunes subtrees that cannot
    # improve it. Kept separate from #find while the strategy is benchmarked.
    def find_best(path : String) : RoutedResult(T)
      select_best_route(split_path(path)) || RoutedResult(T).new(nil)
    end

    # Selects a fixed root branch without concatenating it onto the request
    # path. HTTP routers use this to avoid constructing "get/path" per request.
    def find_best(root_segment : String, path : String) : RoutedResult(T)
      if fixed = @fixed_segments[root_segment]?
        fixed.route_set.select_best_route(split_path(path)) || RoutedResult(T).new(nil)
      else
        RoutedResult(T).new(nil)
      end
    end

    # Matches directly against byte spans in the source path. This avoids the
    # Array(String) and substring allocations made by #split_path.
    def find_span(path : String) : RoutedResult(T)
      select_best_span(path) || RoutedResult(T).new(nil)
    end

    # Selects an already-normalized fixed root before scanning the path.
    def find_span(root_segment : String, path : String) : RoutedResult(T)
      if fixed = @fixed_segments[root_segment]?
        fixed.route_set.select_best_span(path) || RoutedResult(T).new(nil)
      else
        RoutedResult(T).new(nil)
      end
    end

    # Returns the routes which are compatible with the provided *path*.
    def find_routes(path : String) : Array(RoutedResult(T))
      select_routes split_path path
    end

    protected def select_best_route(path : Array(String), path_offset = 0) : RoutedResult(T)?
      best : RoutedResult(T)? = nil

      if path_offset == path.size
        @terminal_segments.each do |terminal|
          best = pick_better_route(best, RoutedResult(T).new(terminal))
        end
      end

      if path_offset < path.size
        current_segment = path[path_offset]

        if fixed = @fixed_segments[current_segment]?
          if branch_can_beat?(best, fixed.route_set.min_priority)
            if candidate = fixed.route_set.select_best_route(path, path_offset + 1)
              best = pick_better_route(best, candidate)
            end
          end
        end

        @variable_segments.each do |segment|
          next unless segment.match?(current_segment)
          next unless branch_can_beat?(best, segment.route_set.min_priority)

          if candidate = segment.route_set.select_best_route(path, path_offset + 1)
            candidate[segment.parameter] = decode_if_escaped(current_segment)
            best = pick_better_route(best, candidate)
          end
        end

        if glob = @glob_segment
          if branch_can_beat?(best, glob.route_set.min_priority)
            if glob_match = glob.route_set.reverse_select_best_route(path)
              if glob.parametric?
                glob_match.routed_result[glob.parameter] = decode_joined_path(path, path_offset, glob_match.match_position)
              end
              best = pick_better_route(best, glob_match.routed_result)
            end
          end
        end
      end

      best
    end

    protected def reverse_select_best_route(path : Array(String)) : GlobMatch(T)?
      best : GlobMatch(T)? = nil

      @terminal_segments.each do |terminal|
        best = pick_better_glob_match(best, GlobMatch(T).new(terminal, path))
      end

      @fixed_segments.each_value do |segment|
        next unless branch_can_beat_glob?(best, segment.route_set.min_priority)

        if glob_match = segment.route_set.reverse_select_best_route(path)
          if segment.match?(glob_match.current_segment)
            glob_match.match_position -= 1
            best = pick_better_glob_match(best, glob_match)
          end
        end
      end

      @variable_segments.each do |segment|
        next unless branch_can_beat_glob?(best, segment.route_set.min_priority)

        if glob_match = segment.route_set.reverse_select_best_route(path)
          if segment.match?(glob_match.current_segment)
            if segment.parametric?
              glob_match.routed_result[segment.parameter] = glob_match.current_segment
            end
            glob_match.match_position -= 1
            best = pick_better_glob_match(best, glob_match)
          end
        end
      end

      best
    end

    # *inside_glob* is true below a glob: there the router matches no
    # second glob, which keeps a lookup linear in the path's segment count.
    protected def select_best_span(path : String, path_offset = 0, inside_glob = false) : RoutedResult(T)?
      current = next_segment(path, path_offset)
      best : RoutedResult(T)? = nil

      unless current
        @terminal_segments.each do |terminal|
          best = pick_better_route(best, RoutedResult(T).new(terminal))
        end
        return best
      end

      current_segment, next_offset = current

      if fixed = @fixed_span_segments[current_segment]?
        if branch_can_beat?(best, fixed.route_set.min_priority)
          if candidate = fixed.route_set.select_best_span(path, next_offset, inside_glob)
            best = pick_better_route(best, candidate)
          end
        end
      end

      @variable_segments.each do |segment|
        next unless segment.match_span?(path, current_segment.byte_offset, current_segment.bytesize)
        next unless branch_can_beat?(best, segment.route_set.min_priority)

        if candidate = segment.route_set.select_best_span(path, next_offset, inside_glob)
          candidate.capture(segment.parameter, path, current_segment.byte_offset, current_segment.bytesize)
          best = pick_better_route(best, candidate)
        end
      end

      glob = @glob_segment
      if glob && !inside_glob
        if glob_winner = select_best_glob_tail(glob.route_set, path, current_segment.byte_offset, best)
          winner, glob_end = glob_winner
          if glob.parametric?
            winner.capture(
              glob.parameter,
              path,
              current_segment.byte_offset,
              glob_end - current_segment.byte_offset,
              collapse_slashes: true
            )
          end
          best = pick_better_route(best, winner)
        end
      end

      best
    end

    # The glob takes one or more segments and a route below it matches the
    # rest, so a route *depth* segments below the glob can only match the last
    # *depth* segments of the path. Depths are tried in order of their
    # first-drawn route, and the search stops once no untried depth can beat
    # the winner. Tail starts come from one backward pass over the path, which
    # stops at the first segment no route below the glob takes at that
    # distance from the end. Returns the winner and where the glob's capture
    # ends.
    private def select_best_glob_tail(glob_set : RouteSet(T), path : String, glob_start : Int32, best : RoutedResult(T)?) : {RoutedResult(T), Int32}?
      list_of_depth_priorities = glob_set.list_of_depth_priorities
      return unless list_of_depth_priorities

      list_of_tail_starts = uninitialized StaticArray(Int32, TAIL_STARTS_KEPT)
      # Tail starts past the first TAIL_STARTS_KEPT, kept so no depth walks
      # the request again.
      list_of_deeper_tail_starts : Array(Int32)? = nil
      tail_starts_found = 0
      deepest_possible = Int32::MAX
      glob_winner : RoutedResult(T)? = nil
      glob_winner_tail_start = 0

      list_of_depth_priorities.each do |depth_priority, depth|
        break unless branch_can_beat?(glob_winner, depth_priority)
        break unless branch_can_beat?(best, depth_priority)
        next if depth > deepest_possible

        if depth == 0
          tail_start = path.bytesize
        elsif depth <= tail_starts_found
          tail_start = tail_start_at(list_of_tail_starts, list_of_deeper_tail_starts, depth)
        else
          walked = tail_starts_found
          offset = walked > 0 ? tail_start_at(list_of_tail_starts, list_of_deeper_tail_starts, walked) : path.bytesize
          while walked < depth
            previous = previous_segment(path, offset)
            unless previous && previous.byte_offset > glob_start && glob_set.takes_at_distance_from_end?(walked + 1, previous)
              deepest_possible = walked
              break
            end
            offset = previous.byte_offset
            walked += 1
            if walked <= TAIL_STARTS_KEPT
              list_of_tail_starts[walked - 1] = offset
            else
              (list_of_deeper_tail_starts ||= [] of Int32) << offset
            end
            tail_starts_found = walked
          end
          next unless walked == depth
          tail_start = offset
        end

        # Every tail start lies past the glob's first segment, which starts
        # at *glob_start*, so the glob always keeps at least that segment.
        if candidate = glob_set.select_best_span(path, tail_start, inside_glob: true)
          if branch_can_beat?(glob_winner, candidate.priority)
            glob_winner = candidate
            glob_winner_tail_start = tail_start
          end
        end
      end

      if winner = glob_winner
        {winner, trim_separators(path, glob_winner_tail_start, glob_start)}
      end
    end

    # Returns how many segments the tree holds: every fixed, variable, glob and
    # terminal segment below this set.
    def node_count : Int32
      count = @terminal_segments.size
      each_child_segment do |segment|
        count += 1 + segment.route_set.node_count
      end
      count
    end

    # Returns every terminal segment below this set with the segments that
    # lead to it from this set, outermost first.
    def list_of_terminal_paths : Array({Array(Segment(T)), TerminalSegment(T)})
      collected = [] of {Array(Segment(T)), TerminalSegment(T)}
      collect_terminal_paths([] of Segment(T), collected)
      collected
    end

    protected def collect_terminal_paths(list_of_leading_segments : Array(Segment(T)), collected : Array({Array(Segment(T)), TerminalSegment(T)})) : Nil
      @terminal_segments.each do |terminal|
        collected << {list_of_leading_segments.dup, terminal}
      end
      each_child_segment do |segment|
        list_of_leading_segments.push(segment)
        segment.route_set.collect_terminal_paths(list_of_leading_segments, collected)
        list_of_leading_segments.pop
      end
    end

    private def each_child_segment(& : Segment(T) ->) : Nil
      @fixed_segments.each_value { |segment| yield segment }
      @variable_segments.each { |segment| yield segment }
      if glob = @glob_segment
        yield glob
      end
    end

    # Produces a readable, indented rendering of the tree.
    def formatted_s(*, ts = 0)
      result = ""

      @terminal_segments.each do |terminal|
        result += terminal.formatted_s(ts: ts + 1)
      end

      @fixed_segments.each_value do |segment|
        result += segment.formatted_s(ts: ts + 1)
      end

      @variable_segments.each do |segment|
        result += segment.formatted_s(ts: ts + 1)
      end

      if glob = @glob_segment
        result += glob.formatted_s(ts: ts + 1)
      end

      result
    end

    private def parse_subpaths(path : String) : Array(String)
      Parsers::OptionalSegmentResolver.resolve path
    end

    private def pick_better_route(current : RoutedResult(T)?, candidate : RoutedResult(T)) : RoutedResult(T)
      return candidate unless current
      candidate.priority < current.priority ? candidate : current
    end

    private def pick_better_glob_match(current : GlobMatch(T)?, candidate : GlobMatch(T)) : GlobMatch(T)
      return candidate unless current
      candidate.routed_result.priority < current.routed_result.priority ? candidate : current
    end

    private def branch_can_beat?(current : RoutedResult(T)?, branch_min_priority : Int32) : Bool
      current.nil? || branch_min_priority < current.priority
    end

    private def branch_can_beat_glob?(current : GlobMatch(T)?, branch_min_priority : Int32) : Bool
      current.nil? || branch_min_priority < current.routed_result.priority
    end

    private def next_segment(path : String, path_offset : Int32) : {SegmentView, Int32}?
      offset = path_offset
      path_size = path.bytesize
      while offset < path_size && path.byte_at(offset) == '/'.ord
        offset += 1
      end
      return nil if offset >= path_size

      segment_start = offset
      while offset < path_size && path.byte_at(offset) != '/'.ord
        offset += 1
      end
      {SegmentView.new(path, segment_start, offset - segment_start), offset}
    end

    private def previous_segment(path : String, path_end : Int32) : SegmentView?
      offset = path_end
      while offset > 0 && path.byte_at(offset - 1) == '/'.ord
        offset -= 1
      end
      return nil if offset <= 0

      segment_end = offset
      while offset > 0 && path.byte_at(offset - 1) != '/'.ord
        offset -= 1
      end
      SegmentView.new(path, offset, segment_end - offset)
    end

    private def trim_separators(path : String, path_end : Int32, lower_bound : Int32) : Int32
      offset = path_end
      while offset > lower_bound && path.byte_at(offset - 1) == '/'.ord
        offset -= 1
      end
      offset
    end

    private def add_route(path, payload : T, constraints : Hash(String, ParamConstraint)) : Nil
      if path.includes?('(') || path.includes?(')')
        paths = parse_subpaths path
      else
        paths = [path]
      end

      paths.each do |p|
        segments = split_path p
        add(segments, payload, p, constraints, @insert_count)
        @insert_count += 1
      end
    end

    # Add a route to the tree. *constraints* maps a parameter name (String or
    # Symbol) to a `ParamConstraint` or a preset symbol such as `:numeric`;
    # see `ParamConstraints.normalize`.
    def add(path, payload : T, constraints : Hash | NamedTuple = {} of String => ParamConstraint) : Nil
      add_route path, payload, ParamConstraints.normalize(constraints)
    end

    private def decode_if_escaped(value : String) : String
      value.includes?('%') ? URI.decode(value) : value
    end

    private def decode_joined_path(path : Array(String), start_index : Int32, end_index : Int32) : String
      decode_if_escaped(path[start_index..end_index].join('/'))
    end

    # Recursively find or create subtrees matching a given path, and store the
    # application route at the leaf. Uses an index to avoid O(n) Array#shift.
    protected def add(url_segments : Array(String), route : T, full_path : String, constraints : Hash(String, ParamConstraint), priority : Int32 = 0, index : Int32 = 0) : Nil
      @min_priority = priority if priority < @min_priority
      remaining_segments = url_segments.size - index

      if index >= url_segments.size
        segment = TerminalSegment(T).new(route, full_path, priority)
        @terminal_segments.push segment
        return
      end

      segment = find_subtree! url_segments[index], constraints
      if segment.is_a?(GlobSegment(T))
        segment.route_set.note_route_below_glob(url_segments, index + 1, priority)
      end
      segment.route_set.add(url_segments, route, full_path, constraints, priority, index + 1)
    end

    # The depths routes have below this glob set, with the first-drawn
    # priority at each, ordered by that priority.
    protected getter list_of_depth_priorities : Array({Int32, Int32})?

    private def tail_start_at(list_of_tail_starts : StaticArray(Int32, TAIL_STARTS_KEPT), list_of_deeper_tail_starts : Array(Int32)?, depth : Int32) : Int32
      return list_of_tail_starts[depth - 1] if depth <= TAIL_STARTS_KEPT
      deeper = list_of_deeper_tail_starts
      raise "BUG: no tail start kept for depth #{depth}" unless deeper
      deeper[depth - TAIL_STARTS_KEPT - 1]
    end

    protected def note_route_below_glob(url_segments : Array(String), first_index : Int32, priority : Int32) : Nil
      depth = url_segments.size - first_index
      list = @list_of_depth_priorities ||= [] of {Int32, Int32}
      if index = list.index { |_, listed_depth| listed_depth == depth }
        if list[index][0] > priority
          list[index] = {priority, depth}
          list.sort!
        end
      else
        list << {priority, depth}
        list.sort!
      end

      filters = @list_of_tail_filters ||= [] of Array(SegmentView)?
      depth.times do |distance|
        word = url_segments[url_segments.size - 1 - distance]
        takes_any_word = word.starts_with?(':') || word.starts_with?('*')
        if distance == filters.size
          filters << (takes_any_word ? nil : [SegmentView.new(word)])
        elsif takes_any_word
          filters[distance] = nil
        elsif filter = filters[distance]
          view = SegmentView.new(word)
          filter << view unless filter.includes?(view)
          filters[distance] = nil if filter.size > MAX_TAIL_FILTER_WORDS
        end
      end
    end

    # Whether some route below this glob set takes *segment* when it lies
    # *distance* segments from the path's end (1 is the last segment).
    protected def takes_at_distance_from_end?(distance : Int32, segment : SegmentView) : Bool
      filters = @list_of_tail_filters
      return false unless filters && distance <= filters.size
      filter = filters[distance - 1]
      filter.nil? || filter.includes?(segment)
    end

    # Split a path by slashes, remove blanks, and compact the path array.
    # Uses block form of split and pre-allocates to avoid intermediate array.
    #
    # ```
    # split_path("/a/b/c/d") # => ["a", "b", "c", "d"]
    # ```
    private def split_path(path : String) : Array(String)
      segments = Array(String).new(path.count('/'))
      path.split('/') do |segment|
        segments << segment unless segment.empty?
      end
      segments
    end
  end
end
