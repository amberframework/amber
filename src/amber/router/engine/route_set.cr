require "./route_path"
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
    # How many tail segments a glob lookup keeps on its stack; deeper ones go
    # to an array allocated only when a request reaches that depth.
    private TAIL_SEGMENTS_KEPT = 64
    # The most words a tail filter compares one by one.
    private MAX_TAIL_FILTER_WORDS = 32
    # The most parameter rules a tail filter asks one by one.
    private MAX_TAIL_FILTER_RULES = 8
    # 64-bit words of rule answers a glob lookup keeps on its stack: rules
    # times distances past this are judged afresh.
    private VERDICT_WORDS = 8
    # The most distinct rules below one glob whose answers a lookup keeps.
    private MAX_REMEMBERED_RULES = 16

    # Set only on a glob's own set: each depth a route has below the glob,
    # ordered by the priority of the first route drawn at that depth.
    @list_of_glob_tail_depths : Array(GlobTailDepth(T))? = nil
    # Set only on a glob's own set: the distinct rules on the nodes below it.
    @list_of_tail_rules : Array(ParamConstraint)? = nil
    # Set only on a glob's own set: whether a route below it has a second glob.
    protected getter? has_a_glob_below : Bool = false

    # Split segment storage by type for faster lookups.
    # Fixed segments use a Hash for O(1) lookup (the common case).
    # Variable segments are stored in a small Array (usually 0-2 per node).
    # At most one glob segment per node.
    # Terminal segments stored separately.
    @fixed_segments = Hash(String, FixedSegment(T)).new
    @fixed_span_segments = Hash(SegmentView, FixedSegment(T)).new
    @variable_segments = Array(VariableSegment(T)).new(initial_capacity: 2)
    @glob_segment : GlobSegment(T)? = nil
    # The longest fixed word among this set's children.
    @longest_fixed_word = 0
    @terminal_segments = Array(TerminalSegment(T)).new
    # Kept on the root set only, and only for tree nodes that more than one
    # route ends at: each such node's terminals, in drawn order, keyed by
    # each terminal's priority. A path one route ends at has no entry, so
    # lookups never touch this table and allocate nothing for it.
    @collection_of_shared_terminals_by_priority : Hash(Int32, Array(TerminalSegment(T)))? = nil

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
          @longest_fixed_word = segment.bytesize if segment.bytesize > @longest_fixed_word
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
            matched_route[segment.parameter] = RoutePath.for_capture(current_segment)
            matches << matched_route
          end
        end

        # Check glob segment
        if glob = @glob_segment
          glob_matches = reverse_select_routes(glob.route_set, path, path_offset.to_u32)

          glob_matches.each do |glob_match|
            if glob.parametric?
              glob_match.routed_result[glob.parameter] = decode_joined_path(path, path_offset, glob_match.match_position)
            end

            matches << glob_match.routed_result
          end
        end
      end

      matches
    end

    # Recursively matches the right hand side of a glob segment.
    # Allows for routes like `/a/b/*/d/e` and `/a/b/*/f/g` to coexist.
    private def reverse_select_routes(tail : RouteSet(T), path : Array(String), minimum : UInt32) : Array(GlobMatch(T))
      # Reserve at least one component for the glob before considering a tail.
      return [] of GlobMatch(T) if minimum >= path.size
      matches = [] of GlobMatch(T)

      # Check terminal segments
      tail.@terminal_segments.each do |terminal|
        match = GlobMatch(T).new terminal, path
        matches << match
      end

      # Check fixed segments
      tail.@fixed_segments.each_value do |segment|
        glob_matches = reverse_select_routes(segment.route_set, path, minimum + 1)

        glob_matches.each do |glob_match|
          if segment.match? glob_match.current_segment
            glob_match.match_position -= 1
            matches << glob_match
          end
        end
      end

      # Check variable segments
      tail.@variable_segments.each do |segment|
        glob_matches = reverse_select_routes(segment.route_set, path, minimum + 1)

        glob_matches.each do |glob_match|
          if segment.match? glob_match.current_segment
            if segment.parametric?
              glob_match.routed_result[segment.parameter] = RoutePath.for_capture(glob_match.current_segment)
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
      path = RoutePath.for_match(path) || return RoutedResult(T).new(nil)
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
      path = RoutePath.for_match(path) || return RoutedResult(T).new(nil)
      select_best_route(split_path(path)) || RoutedResult(T).new(nil)
    end

    # Selects a fixed root branch without concatenating it onto the request
    # path. HTTP routers use this to avoid constructing "get/path" per request.
    def find_best(root_segment : String, path : String) : RoutedResult(T)
      path = RoutePath.for_match(path) || return RoutedResult(T).new(nil)
      if fixed = @fixed_segments[root_segment]?
        fixed.route_set.select_best_route(split_path(path)) || RoutedResult(T).new(nil)
      else
        RoutedResult(T).new(nil)
      end
    end

    # Matches directly against byte spans in the source path. This avoids the
    # Array(String) and substring allocations made by #split_path.
    def find_span(path : String) : RoutedResult(T)
      path = RoutePath.for_match(path) || return RoutedResult(T).new(nil)
      select_best_span(path) || RoutedResult(T).new(nil)
    end

    # Selects an already-normalized fixed root before scanning the path.
    def find_span(root_segment : String, path : String) : RoutedResult(T)
      path = RoutePath.for_match(path) || return RoutedResult(T).new(nil)
      if fixed = @fixed_segments[root_segment]?
        fixed.route_set.select_best_span(path) || RoutedResult(T).new(nil)
      else
        RoutedResult(T).new(nil)
      end
    end

    # Returns the routes which are compatible with the provided *path*.
    def find_routes(path : String) : Array(RoutedResult(T))
      path = RoutePath.for_match(path) || return [] of RoutedResult(T)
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
            if glob_match = reverse_select_best_route(glob.route_set, path, path_offset.to_u32)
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

    private def reverse_select_best_route(tail : RouteSet(T), path : Array(String), minimum : UInt32) : GlobMatch(T)?
      return nil if minimum >= path.size
      best : GlobMatch(T)? = nil

      tail.@terminal_segments.each do |terminal|
        best = pick_better_glob_match(best, GlobMatch(T).new(terminal, path))
      end

      tail.@fixed_segments.each_value do |segment|
        next unless branch_can_beat_glob?(best, segment.route_set.min_priority)

        if glob_match = reverse_select_best_route(segment.route_set, path, minimum + 1)
          if segment.match?(glob_match.current_segment)
            glob_match.match_position -= 1
            best = pick_better_glob_match(best, glob_match)
          end
        end
      end

      tail.@variable_segments.each do |segment|
        next unless branch_can_beat_glob?(best, segment.route_set.min_priority)

        if glob_match = reverse_select_best_route(segment.route_set, path, minimum + 1)
          if segment.match?(glob_match.current_segment)
            if segment.parametric?
              glob_match.routed_result[segment.parameter] = RoutePath.for_capture(glob_match.current_segment)
            end
            glob_match.match_position -= 1
            best = pick_better_glob_match(best, glob_match)
          end
        end
      end

      best
    end

    protected def select_best_span(path : String, path_offset = 0) : RoutedResult(T)?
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
          if candidate = fixed.route_set.select_best_span(path, next_offset)
            best = pick_better_route(best, candidate)
          end
        end
      end

      @variable_segments.each do |segment|
        next unless segment.match_span?(path, current_segment.byte_offset, current_segment.bytesize)
        next unless branch_can_beat?(best, segment.route_set.min_priority)

        if candidate = segment.route_set.select_best_span(path, next_offset)
          candidate.capture(segment.parameter, path, current_segment.byte_offset, current_segment.bytesize)
          best = pick_better_route(best, candidate)
        end
      end

      if glob = @glob_segment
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
    # the winner. The segments are found walking back from the request's end,
    # once, and kept; a depth is checked against the fixed words its routes
    # have at each distance from the end, last segment first, and the walk
    # goes no further back than a depth that still fits needs. Returns the
    # winner and where the glob's capture ends.
    private def select_best_glob_tail(glob_set : RouteSet(T), path : String, glob_start : Int32, best : RoutedResult(T)?) : {RoutedResult(T), Int32}?
      list_of_glob_tail_depths = glob_set.list_of_glob_tail_depths
      return unless list_of_glob_tail_depths

      # Only routes that end in the glob, like the generated app's `/*`: the
      # glob takes the whole rest of the request, so no tail needs finding.
      if list_of_glob_tail_depths.size == 1 && list_of_glob_tail_depths[0].depth == 0
        return unless branch_can_beat?(best, list_of_glob_tail_depths[0].priority)
        if winner = glob_set.select_best_terminal
          return {winner, trim_separators(path, path.bytesize, glob_start)}
        end
        return
      end

      # The segments found walking back, the last segment first; those past
      # the first TAIL_SEGMENTS_KEPT go to an array allocated only then.
      list_of_tail_segments = uninitialized StaticArray(SegmentView, TAIL_SEGMENTS_KEPT)
      deeper_tail_segments = StaticArray(Array(SegmentView)?, 1).new(nil)
      # Each rule's answer on each tail segment, as bits, when several route
      # lengths may ask the same question: one bit says the answer is known,
      # the other gives it. Kept on the stack; cleared only when used.
      known_verdict_bits = uninitialized StaticArray(UInt64, VERDICT_WORDS)
      verdict_bits = uninitialized StaticArray(UInt64, VERDICT_WORDS)
      # Routes of one length below the glob (and no second glob) ask each
      # rule once per segment, so they keep no answers.
      has_one_length = list_of_glob_tail_depths.size == 1 && !glob_set.has_a_glob_below?
      list_of_remembered_rules = has_one_length ? nil : glob_set.list_of_rules_worth_remembering
      if list_of_remembered_rules
        known_verdict_bits.fill(0_u64)
        verdict_bits.fill(0_u64)
      end
      tail = TailSegments.new(list_of_tail_segments.to_unsafe, deeper_tail_segments.to_unsafe,
        list_of_remembered_rules, known_verdict_bits.to_unsafe, verdict_bits.to_unsafe)
      if has_one_length
        tail_depth = list_of_glob_tail_depths[0]
        return unless branch_can_beat?(best, tail_depth.priority)
        depth = tail_depth.depth
        tail_start = path.bytesize
        # Walk back the tail once, keeping its segments on the stack; a last
        # segment that is none of the fixed words every route ends with ends
        # the lookup at once. A tail deeper than the stack keeps is matched
        # forward from its start instead.
        depth.times do |index|
          previous = previous_segment(path, tail_start)
          return unless previous && previous.byte_offset > glob_start
          return if index == 0 && !tail_depth.may_take_word?(1, previous)
          list_of_tail_segments[index] = previous if index < TAIL_SEGMENTS_KEPT
          tail_start = previous.byte_offset
        end
        winner = depth <= TAIL_SEGMENTS_KEPT ? glob_set.select_best_tail(path, tail, depth) : glob_set.select_best_span(path, tail_start)
        return {winner, trim_separators(path, tail_start, glob_start)} if winner
        return
      end

      segments_found = 0
      # Set once the walk reaches the glob's own first segment: no depth
      # past it can leave the glob a segment.
      deepest_possible = Int32::MAX
      glob_winner : RoutedResult(T)? = nil
      glob_winner_tail_start = 0

      list_of_glob_tail_depths.each do |tail_depth|
        break unless branch_can_beat?(glob_winner, tail_depth.priority)
        break unless branch_can_beat?(best, tail_depth.priority)
        depth = tail_depth.depth
        next if depth > deepest_possible

        if depth <= segments_found
          # The segments are already found: fixed words first, since they
          # cost almost nothing, then rules, whose answers are kept.
          next unless (1..depth).all? { |word_distance| tail_depth.may_take_by_word?(word_distance, tail) }
          if tail_depth.has_rules?
            next unless (1..depth).all? { |rule_distance| tail_depth.takes?(rule_distance, tail, path) }
          end
        else
          # Walk further back only while this length still fits: a segment
          # it refuses, by word or by rule, ends the walk for it.
          fits = true
          distance = 1
          while distance <= depth
            if distance > segments_found
              offset = segments_found > 0 ? tail.at_distance(segments_found).byte_offset : path.bytesize
              previous = previous_segment(path, offset)
              unless previous && previous.byte_offset > glob_start
                deepest_possible = segments_found
                fits = false
                break
              end
              if segments_found < TAIL_SEGMENTS_KEPT
                list_of_tail_segments[segments_found] = previous
              else
                (deeper_tail_segments[0] ||= [] of SegmentView) << previous
              end
              segments_found += 1
            end
            unless tail_depth.takes?(distance, tail, path)
              fits = false
              break
            end
            distance += 1
          end
          next unless fits
        end

        tail_start = depth == 0 ? path.bytesize : tail.at_distance(depth).byte_offset
        # Every tail start lies past the glob's first segment, which starts
        # at *glob_start*, so the glob always keeps at least that segment.
        if candidate = glob_set.select_best_tail(path, tail, depth)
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
        normalized = RoutePath.for_match(p) || raise ArgumentError.new("Invalid percent escape in route path")
        segments = split_path normalized
        list_of_terminals_at_node = add(segments, payload, p, constraints, @insert_count)
        remember_shared_terminals(list_of_terminals_at_node) if list_of_terminals_at_node.size > 1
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
      RoutePath.for_capture(value)
    end

    private def decode_joined_path(path : Array(String), start_index : Int32, end_index : Int32) : String
      decode_if_escaped(path[start_index..end_index].join('/'))
    end

    # Recursively find or create subtrees matching a given path, and store the
    # application route at the leaf. Uses an index to avoid O(n) Array#shift.
    # Returns the terminals of the node the route ends at, the new one last.
    protected def add(url_segments : Array(String), route : T, full_path : String, constraints : Hash(String, ParamConstraint), priority : Int32 = 0, index : Int32 = 0) : Array(TerminalSegment(T))
      @min_priority = priority if priority < @min_priority

      if index >= url_segments.size
        segment = TerminalSegment(T).new(route, full_path, priority)
        @terminal_segments.push segment
        return @terminal_segments
      end

      segment = find_subtree! url_segments[index], constraints
      list_of_terminals_at_node = segment.route_set.add(url_segments, route, full_path, constraints, priority, index + 1)
      if segment.is_a?(GlobSegment(T))
        # After the insert, so the route's nodes below the glob exist.
        segment.route_set.note_route_below_glob(url_segments, index + 1, priority)
      end
      list_of_terminals_at_node
    end

    # :nodoc:
    # Whether a route was drawn after *result*'s route on the same path (the
    # same tree node), so it matches exactly the same requests. A hash lookup
    # by priority; it allocates nothing.
    def has_a_later_route_at_same_path?(result : RoutedResult(T)) : Bool
      return false unless result.found?
      collection_of_terminals = @collection_of_shared_terminals_by_priority
      return false unless collection_of_terminals
      list_of_terminals = collection_of_terminals[result.priority]?
      return false unless list_of_terminals

      # The list is in drawn order, so its last terminal is the latest one.
      list_of_terminals.last.priority > result.priority
    end

    # :nodoc:
    # Yields a result for each route drawn after *result*'s route on the same
    # path, in drawn order, carrying *result*'s route parameters.
    def each_later_result_at_same_path(result : RoutedResult(T), & : RoutedResult(T) ->) : Nil
      return unless result.found?
      collection_of_terminals = @collection_of_shared_terminals_by_priority
      return unless collection_of_terminals
      list_of_terminals = collection_of_terminals[result.priority]?
      return unless list_of_terminals

      list_of_terminals.each do |terminal|
        next unless terminal.priority > result.priority

        later_result = RoutedResult(T).new(terminal)
        later_result.copy_params_from(result)
        yield later_result
      end
    end

    private def remember_shared_terminals(list_of_terminals : Array(TerminalSegment(T))) : Nil
      collection_of_terminals = @collection_of_shared_terminals_by_priority ||= {} of Int32 => Array(TerminalSegment(T))
      list_of_terminals.each do |terminal|
        collection_of_terminals[terminal.priority] = list_of_terminals
      end
    end

    # The depths routes have below this glob set, ordered by the priority of
    # the first route drawn at each.
    protected getter list_of_glob_tail_depths : Array(GlobTailDepth(T))?

    # The first-drawn of the routes that end at this set.
    protected def select_best_terminal : RoutedResult(T)?
      best : RoutedResult(T)? = nil
      @terminal_segments.each do |terminal|
        best = pick_better_route(best, RoutedResult(T).new(terminal))
      end
      best
    end

    # Matches the last *distance* segments of the request, held in *tail*,
    # below this set (a glob's set): the same choice as `#select_best_span`,
    # but over segments already found, so the request is not read again.
    # A route below a glob has no second glob.
    protected def select_best_tail(path : String, tail : TailSegments, distance : Int32) : RoutedResult(T)?
      best : RoutedResult(T)? = nil
      return select_best_terminal if distance == 0

      current_segment = tail.at_distance(distance)
      # A segment longer than every fixed word here matches none of them,
      # and is not hashed.
      if current_segment.bytesize <= @longest_fixed_word
        if fixed = @fixed_span_segments[current_segment]?
          if branch_can_beat?(best, fixed.route_set.min_priority)
            if candidate = fixed.route_set.select_best_tail(path, tail, distance - 1)
              best = pick_better_route(best, candidate)
            end
          end
        end
      end

      @variable_segments.each do |segment|
        if rule = segment.constraint
          next unless tail.rule_accepts?(rule, segment.tail_rule_number, distance, path)
        end
        next unless branch_can_beat?(best, segment.route_set.min_priority)

        if candidate = segment.route_set.select_best_tail(path, tail, distance - 1)
          candidate.capture(segment.parameter, path, current_segment.byte_offset, current_segment.bytesize)
          best = pick_better_route(best, candidate)
        end
      end

      best
    end

    # The segments a glob lookup found walking back from the request's end,
    # by distance from the end (1 is the last segment). The first
    # TAIL_SEGMENTS_KEPT live on the lookup's stack, which outlives every use.
    private struct TailSegments
      def initialize(@list_on_stack : Pointer(SegmentView), @deeper : Pointer(Array(SegmentView)?),
                     @list_of_remembered_rules : Array(ParamConstraint)?,
                     @known_verdict_bits : Pointer(UInt64), @verdict_bits : Pointer(UInt64))
      end

      def at_distance(distance : Int32) : SegmentView
        return @list_on_stack[distance - 1] if distance <= TAIL_SEGMENTS_KEPT
        list_of_deeper = @deeper.value
        raise MissingTailSegmentError.new("no segment kept #{distance} from the end") unless list_of_deeper
        list_of_deeper[distance - TAIL_SEGMENTS_KEPT - 1]
      end

      # Whether *rule*, number *rule_number* in the glob set's list (-1 when
      # it has none), accepts the segment *distance* from the request's end.
      # Each answer is kept, so each rule judges each segment at most once.
      def rule_accepts?(rule : ParamConstraint, rule_number : Int32, distance : Int32, path : String) : Bool
        view = at_distance(distance)
        list_of_rules = @list_of_remembered_rules
        return rule.matches_span?(path, view.byte_offset, view.bytesize) unless list_of_rules && rule_number >= 0

        bit = (distance - 1) * list_of_rules.size + rule_number
        return rule.matches_span?(path, view.byte_offset, view.bytesize) if bit >= VERDICT_WORDS * 64

        word = bit >> 6
        mask = 1_u64 << (bit & 63)
        return (@verdict_bits[word] & mask) != 0 if (@known_verdict_bits[word] & mask) != 0

        answer = rule.matches_span?(path, view.byte_offset, view.bytesize)
        @known_verdict_bits[word] |= mask
        @verdict_bits[word] |= mask if answer
        answer
      end
    end

    # Raised if the glob bookkeeping breaks its own invariant: a lookup asks
    # for a tail segment its backward pass did not keep, or a route just added
    # below a glob has no node. Neither can happen with a consistent tree.
    # The engine loads without the rest of Amber, so this derives from
    # Exception, not Amber::Exceptions::Base.
    class MissingTailSegmentError < Exception
    end

    # The rules below this glob set whose answers a lookup keeps (the filter
    # and the match, and each route length, may ask the same question), when
    # there are any and few enough to number.
    protected def list_of_rules_worth_remembering : Array(ParamConstraint)?
      list_of_rules = @list_of_tail_rules
      return unless list_of_rules && !list_of_rules.empty?
      list_of_rules if list_of_rules.size <= MAX_REMEMBERED_RULES
    end

    protected def child_for(url_segment : String) : Segment(T)?
      find_subtree(url_segment)
    end

    protected def note_route_below_glob(url_segments : Array(String), first_index : Int32, priority : Int32) : Nil
      depth = url_segments.size - first_index
      list = @list_of_glob_tail_depths ||= [] of GlobTailDepth(T)
      tail_depth = list.find { |listed| listed.depth == depth }
      unless tail_depth
        tail_depth = GlobTailDepth(T).new(depth, priority)
        list << tail_depth
      end
      list_of_nodes = [] of Segment(T)
      route_set = self
      (first_index...url_segments.size).each do |segment_index|
        node = route_set.child_for(url_segments[segment_index])
        raise MissingTailSegmentError.new("no node for #{url_segments[segment_index]} below a glob") unless node
        list_of_nodes << node
        route_set = node.route_set
      end
      list_of_rules = @list_of_tail_rules ||= [] of ParamConstraint
      list_of_nodes.each do |node|
        # Nodes past a second glob belong to that glob's set and its numbers;
        # such a route never matches.
        if node.is_a?(GlobSegment(T))
          @has_a_glob_below = true
          break
        end
        if node.is_a?(VariableSegment(T)) && (rule = node.constraint)
          rule_number = list_of_rules.index(rule)
          unless rule_number
            rule_number = list_of_rules.size
            list_of_rules << rule
          end
          node.tail_rule_number = rule_number
        end
      end
      tail_depth.note_route(list_of_nodes, priority, list_of_rules)
      list.sort_by!(&.priority)
    end

    # :nodoc:
    # The routes one depth below a glob: the priority of the first drawn,
    # and for each distance from the request's end the fixed words they have
    # there, or nil once one of them has a parameter there or the words are
    # too many to compare one by one. The words only let a lookup skip the
    # depth early, so nil (any word) is always safe.
    class GlobTailDepth(T)
      getter depth : Int32
      getter priority : Int32
      # Whether any route of this depth has a parameter rule.
      getter? has_rules : Bool = false
      # By distance from the end (index 0 is the last segment): the fixed
      # words routes of this depth have there, or nil once one takes any
      # segment there (a parameter with no rule, or too many words or rules
      # to compare one by one).
      @list_of_words_by_distance : Array(Array(SegmentView)?)
      # By distance from the end: the parameter rules routes of this depth
      # apply there (each node's own rule, which a shared node takes from
      # the first route drawn through it), with the rule's number in the
      # glob set's list.
      @list_of_rules_by_distance : Array(Array({ParamConstraint, Int32}))

      def initialize(@depth : Int32, @priority : Int32)
        @list_of_words_by_distance = Array(Array(SegmentView)?).new(@depth) { [] of SegmentView }
        @list_of_rules_by_distance = Array(Array({ParamConstraint, Int32})).new(@depth) { [] of {ParamConstraint, Int32} }
      end

      def note_route(list_of_nodes : Array(Segment(T)), priority : Int32, list_of_glob_rules : Array(ParamConstraint)) : Nil
        @priority = priority if priority < @priority
        @depth.times do |distance_index|
          node = list_of_nodes[list_of_nodes.size - 1 - distance_index]
          words = @list_of_words_by_distance[distance_index]
          next unless words
          rules = @list_of_rules_by_distance[distance_index]
          if node.is_a?(FixedSegment(T))
            view = SegmentView.new(node.segment)
            words << view unless words.includes?(view)
          elsif node.is_a?(VariableSegment(T)) && (rule = node.constraint)
            unless rules.any? { |(listed, _)| listed == rule }
              rules << {rule, list_of_glob_rules.index(rule) || -1}
              @has_rules = true
            end
          else
            @list_of_words_by_distance[distance_index] = nil
            next
          end
          if words.size > MAX_TAIL_FILTER_WORDS || rules.size > MAX_TAIL_FILTER_RULES
            @list_of_words_by_distance[distance_index] = nil
          end
        end
      end

      # False only when no route at this depth can take the segment
      # *distance* from the request's end, judged by fixed words alone: a
      # distance where some route has a rule is left to `#takes?`.
      def may_take_by_word?(distance : Int32, tail : TailSegments) : Bool
        may_take_word?(distance, tail.at_distance(distance))
      end

      # As `#may_take_by_word?`, for the segment *view* at *distance*.
      def may_take_word?(distance : Int32, view : SegmentView) : Bool
        words = @list_of_words_by_distance[distance - 1]
        return true unless words
        return true unless @list_of_rules_by_distance[distance - 1].empty?
        words.includes?(view)
      end

      # Whether some route at this depth takes the segment *distance*
      # segments from the request's end (1 is the last segment).
      def takes?(distance : Int32, tail : TailSegments, path : String) : Bool
        words = @list_of_words_by_distance[distance - 1]
        return true unless words
        return true if words.includes?(tail.at_distance(distance))
        @list_of_rules_by_distance[distance - 1].any? { |(rule, rule_number)| tail.rule_accepts?(rule, rule_number, distance, path) }
      end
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
