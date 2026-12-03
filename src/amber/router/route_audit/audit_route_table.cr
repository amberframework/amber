module Amber::Router::RouteAudit
  # Audits a router's whole table: duplicates, shadowed and never-matching
  # routes (errors), ambiguous overlaps, redundant HEAD and OPTIONS routes and
  # ignored parameter rules (warnings), plus the table's size.
  #
  # ```
  # report = Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform
  # report.has_errors? # => false
  # ```
  class AuditRouteTable
    # The verbs whose routes the routing DSL also draws on its own.
    COMPANION_VERBS = {"head", "options"}

    @list_of_findings = [] of Finding
    @list_of_terminal_paths = [] of {Array(Segment(Route)), TerminalSegment(Route)}

    def initialize(@router : Router)
    end

    def perform : Report
      @list_of_terminal_paths = @router.routes.list_of_terminal_paths
      list_of_expanded_paths = read_expanded_paths_from_tree
      list_of_expanded_paths.group_by(&.verb).each_value do |list_for_verb|
        audit_one_verb(list_for_verb.sort_by(&.priority))
      end
      find_routes_missing_from_tree(list_of_expanded_paths)
      find_ignored_constraints

      list_of_drawn_routes = @router.list_of_drawn_routes
      Report.new(
        list_of_findings: @list_of_findings.sort_by { |finding| {finding.declared_in_file, finding.declared_on_line, finding.verb} },
        declared_route_count: list_of_drawn_routes.count { |route| !route.drawn_as_companion? },
        drawn_route_count: list_of_drawn_routes.size,
        expanded_path_count: list_of_expanded_paths.size,
        node_count: @router.routes.node_count,
        table_bytes: measure_table_bytes(list_of_drawn_routes)
      )
    end

    private def read_expanded_paths_from_tree : Array(ExpandedPath)
      list_of_expanded_paths = [] of ExpandedPath
      @list_of_terminal_paths.each do |(list_of_leading_segments, terminal)|
        next if list_of_leading_segments.empty?
        verb = list_of_leading_segments.first.segment
        list_of_elements = list_of_leading_segments[1..].map { |segment| PathElement.from_segment(segment) }
        list_of_expanded_paths << ExpandedPath.new(terminal.route, @router.drawn_order_of(terminal.priority), verb, list_of_elements, terminal.priority, terminal.full_path)
      end
      list_of_expanded_paths
    end

    private def audit_one_verb(list_of_paths : Array(ExpandedPath)) : Nil
      verb_alphabet = VerbAlphabet.new(list_of_paths)
      list_of_paths_by_route = list_of_paths.group_by(&.drawn_order)
      earlier_index = EarlierPathIndex.new

      list_of_paths_by_route.keys.sort!.each do |drawn_order|
        list_of_route_paths = list_of_paths_by_route[drawn_order]
        route = list_of_route_paths.first.route
        unless route.drawn_as_companion?
          list_of_nearby = list_of_route_paths.flat_map { |path| earlier_index.list_of_paths_that_may_overlap(path) }.uniq!
          list_of_nearby.sort_by!(&.priority)
          audit_one_route(route, drawn_order, list_of_route_paths, list_of_nearby, verb_alphabet.symbols_for(list_of_route_paths + list_of_nearby))
        end
        list_of_route_paths.each { |path| earlier_index.add(path) }
      end
    end

    # *list_of_earlier* holds only the earlier paths that may share a
    # request with one of this route's paths; no other path can take
    # requests from it.
    private def audit_one_route(route : Route, drawn_order : Int32, list_of_route_paths : Array(ExpandedPath), list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : Nil
      list_of_reachable = [] of ExpandedPath
      list_of_unreachable = [] of ExpandedPath

      list_of_route_paths.each do |path|
        if PathLanguage.request_only_candidate_matches(path, list_of_earlier, alphabet)
          list_of_reachable << path
        else
          list_of_unreachable << path
        end
      end

      list_of_unreachable.each do |path|
        report_unreachable(route, path, list_of_earlier, alphabet, whole_route: list_of_reachable.empty?)
      end
      list_of_reachable.each do |path|
        report_ambiguous_overlap(route, drawn_order, path, list_of_earlier, alphabet)
      end
    end

    private def report_unreachable(route : Route, path : ExpandedPath, list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol), whole_route : Bool) : Nil
      list_of_declared_earlier = list_of_earlier.reject(&.route.drawn_as_companion?)
      if COMPANION_VERBS.includes?(path.verb) && PathLanguage.request_only_candidate_matches(path, list_of_declared_earlier, alphabet)
        companion = list_of_earlier.find { |earlier| earlier.route.drawn_as_companion? && PathLanguage.contained_in?(path, earlier, alphabet) }
        add_finding(Finding::Category::RedundantVerb, route, path,
          "A #{path.verb.upcase} route is already drawn for this path by the line that draws the #{companion ? companion.route.verb.upcase : "earlier"} route; this line is never reached.",
          companion)
        return
      end

      part = whole_route ? "" : "This part of the route (its optional segments expanded) "
      if duplicate = list_of_declared_earlier.find { |earlier| earlier.shape_key == path.shape_key }
        add_finding(Finding::Category::Duplicate, route, path,
          "#{part.empty? ? "This route" : part}matches exactly the requests the earlier route matches, and the earlier route answers them all.#{constraint_note(duplicate)}",
          duplicate)
      elsif single = list_of_declared_earlier.find { |earlier| PathLanguage.contained_in?(path, earlier, alphabet) }
        add_finding(Finding::Category::Shadowed, route, path,
          "#{part.empty? ? "Every request this route matches" : part + "is never reached: every request it matches"} also matches the earlier route, which was drawn first and wins.#{constraint_note(single)}",
          single, sample_of(PathLanguage.request_both_match(path, single, alphabet)))
      else
        list_of_overlapping = list_of_declared_earlier.select { |earlier| PathLanguage.request_both_match(path, earlier, alphabet) }
        first_overlapping = list_of_overlapping.first?
        add_finding(Finding::Category::Shadowed, route, path,
          "Earlier routes together (#{list_of_overlapping.size} of them, the first shown) match every request this route matches, so it is never reached.",
          first_overlapping)
      end
    end

    # Reports the first earlier route that takes some, not all, of this
    # path's requests while not being a narrower case of it. An earlier
    # narrower route (`/pets/new` before `/pets/:id`) is the usual way to
    # carve out an exception and is not reported.
    private def report_ambiguous_overlap(route : Route, drawn_order : Int32, path : ExpandedPath, list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : Nil
      list_of_earlier.each do |earlier|
        next if earlier.drawn_order == drawn_order
        sample = PathLanguage.request_both_match(path, earlier, alphabet)
        next unless sample
        next if PathLanguage.contained_in?(earlier, path, alphabet)

        add_finding(Finding::Category::AmbiguousOverlap, route, path,
          "Some requests match both routes and the earlier one answers them; neither path is a narrower case of the other.",
          earlier, sample_of(sample))
        return
      end
    end

    # A drawn route with no path left in the tree: a later route drew a glob
    # with another name at the same position, and a tree node holds one glob,
    # so the later glob replaced the branch that held this route.
    private def find_routes_missing_from_tree(list_of_expanded_paths : Array(ExpandedPath)) : Nil
      list_of_orders_in_tree = list_of_expanded_paths.map(&.drawn_order).to_set
      @router.list_of_drawn_routes.each_with_index do |route, drawn_order|
        next if route.drawn_as_companion?
        next if list_of_orders_in_tree.includes?(drawn_order)

        replacing = @router.list_of_drawn_routes[(drawn_order + 1)..].find { |later| later.verb == route.verb && later.resource.includes?('*') }
        add_finding(Finding::Category::NeverMatches, route, "#{route.scope}#{route.resource}",
          "The router dropped this route: a later route drew a glob with a different name at the same position, and the tree keeps one glob per position, the last one drawn. Use the same glob name, or draw the routes in one branch.",
          nil, nil, replacing)
      end
    end

    # A route that draws `:name` through a segment an earlier route already
    # drew shares that segment's rule, so a different rule it declares is
    # not applied.
    private def find_ignored_constraints : Nil
      @router.list_of_drawn_routes.each_with_index do |route, drawn_order|
        next if route.drawn_as_companion?
        route.constraints.each do |parameter_name, declared_rule|
          segment = variable_segment_binding(drawn_order, parameter_name)
          next unless segment
          applied_rule = segment.constraint
          next if applied_rule && applied_rule.to_s == declared_rule.to_s

          applied_description = applied_rule ? "with the rule #{applied_rule}" : "with no rule"
          add_finding(Finding::Category::IgnoredConstraint, route, "#{route.scope}#{route.resource}",
            "Its rule for :#{parameter_name} (#{declared_rule}) is not applied: an earlier route drew :#{parameter_name} at the same position #{applied_description}, and routes share that segment's rule.")
        end
      end
    end

    # The tree segment that binds *parameter_name* on the paths of the route
    # drawn at *drawn_order*, or `nil` when none of its paths binds it.
    private def variable_segment_binding(drawn_order : Int32, parameter_name : String) : VariableSegment(Route)?
      @list_of_terminal_paths.each do |(list_of_leading_segments, terminal)|
        next unless @router.drawn_order_of(terminal.priority) == drawn_order
        list_of_leading_segments.each do |segment|
          return segment if segment.is_a?(VariableSegment(Route)) && segment.parameter == parameter_name
        end
      end
      nil
    end

    private def constraint_note(earlier : ExpandedPath) : String
      return "" unless earlier.route.request_constraint
      " The earlier route sits in a constraint block; a request its constraint rejects gets 404 and still never reaches this one."
    end

    private def sample_of(list_of_symbols : Array(SegmentSymbol)?) : String?
      if list_of_symbols
        "/" + list_of_symbols.join('/')
      end
    end

    private def add_finding(category : Finding::Category, route : Route, path : ExpandedPath | String, explanation : String, earlier : ExpandedPath? = nil, sample : String? = nil, other_route : Route? = nil) : Nil
      readable = path.is_a?(ExpandedPath) ? path.readable_path : path
      if other_route
        @list_of_findings << Finding.new(category, route, readable, explanation, other_route, "#{other_route.scope}#{other_route.resource}", sample, "replaced by")
      else
        @list_of_findings << Finding.new(category, route, readable, explanation,
          earlier.try(&.route), earlier.try(&.readable_path), sample)
      end
    end

    # Rebuilds the tree from the drawn routes and counts the bytes that took.
    private def measure_table_bytes(list_of_drawn_routes : Array(Route)) : Int64
      before = GC.stats.total_bytes
      rebuilt = RouteSet(Route).new
      list_of_drawn_routes.each { |route| rebuilt.add(route.trail, route, route.constraints) }
      after = GC.stats.total_bytes
      (after - before).to_i64
    end

    # The segment symbols for questions about a few of one verb's paths.
    #
    # The exact answer needs, besides the words those paths spell, only the
    # verb's other words that pass one of their parameter rules: any other
    # word is refused by all their fixed elements and rules alike, exactly as
    # the "other segment" symbol is.
    private class VerbAlphabet
      @list_of_words : Array(String)
      @words_passing_rule = {} of String => Array(String)

      def initialize(list_of_paths : Array(ExpandedPath))
        words = Set(String).new
        list_of_paths.each do |path|
          path.list_of_elements.each { |element| words << element.text if element.kind.fixed? }
        end
        @list_of_words = words.to_a
      end

      # Words, then one "other segment" symbol, then one per rule label.
      def symbols_for(list_of_paths : Array(ExpandedPath)) : Array(SegmentSymbol)
        words = Set(String).new
        rules = {} of String => ParamConstraint
        list_of_paths.each do |path|
          path.list_of_elements.each do |element|
            words << element.text if element.kind.fixed?
            if rule = element.constraint
              rules[rule.to_s] = rule
            end
          end
        end
        rules.each do |label, rule|
          words.concat(@words_passing_rule[label] ||= @list_of_words.select { |word| rule.matches?(word) })
        end

        symbols = words.map { |word| SegmentSymbol.new(word) }
        symbols << SegmentSymbol.new
        rules.each_key { |label| symbols << SegmentSymbol.new(constraint_label: label) }
        symbols
      end
    end

    # Earlier paths filed under their leading fixed words, so a path is
    # compared only with paths whose leading words agree with its own.
    private class EarlierPathIndex
      @list_here = [] of ExpandedPath
      @children = {} of String => EarlierPathIndex

      def add(path : ExpandedPath, depth : Int32 = 0) : Nil
        element = path.list_of_elements[depth]?
        if element && element.kind.fixed?
          (@children[element.text] ||= EarlierPathIndex.new).add(path, depth + 1)
        else
          @list_here << path
        end
      end

      # Paths filed along *path*'s leading fixed words (theirs end in a
      # parameter, a glob or nothing there), plus every path filed below
      # when *path* continues with a parameter or glob. Then the position
      # test of `PathLanguage.might_overlap?`.
      def list_of_paths_that_may_overlap(path : ExpandedPath) : Array(ExpandedPath)
        collected = [] of ExpandedPath
        collect(path, 0, collected)
        collected.select! { |earlier| PathLanguage.might_overlap?(path, earlier) }
        collected
      end

      protected def collect(path : ExpandedPath, depth : Int32, collected : Array(ExpandedPath)) : Nil
        collected.concat(@list_here)
        element = path.list_of_elements[depth]?
        return unless element

        if element.kind.fixed?
          if child = @children[element.text]?
            child.collect(path, depth + 1, collected)
          end
        else
          @children.each_value { |child| child.collect_all(collected) }
        end
      end

      protected def collect_all(collected : Array(ExpandedPath)) : Nil
        collected.concat(@list_here)
        @children.each_value { |child| child.collect_all(collected) }
      end
    end
  end
end
