module Amber::Router::RouteAudit
  # Audits a router's whole table and reports, for each route the
  # application drew (HEAD and OPTIONS companions are judged only as the
  # routes that shadow others):
  #
  # - errors, for a route no request can reach: a duplicate, a route earlier
  #   routes shadow (alone or together), or one the router never matches;
  # - warnings: part of a route unreachable, a route the audit cannot prove
  #   reachable, ambiguous overlaps, redundant HEAD and OPTIONS routes, and
  #   parameter rules the router ignores or applies unasked;
  #
  # plus the table's size.
  #
  # ```
  # report = Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform
  # report.has_errors? # => false
  # ```
  class AuditRouteTable
    # The verbs whose routes the routing DSL also draws on its own.
    COMPANION_VERBS = {"head", "options"}

    @list_of_findings = [] of Finding
    @collection_of_paths_by_drawn_order = {} of Int32 => Array(ExpandedPath)
    @collection_of_leading_segments_by_drawn_order = {} of Int32 => Array(Array(Segment(Route)))

    def initialize(@router : Router)
    end

    def perform : Report
      list_of_expanded_paths = read_expanded_paths_from_tree
      list_of_expanded_paths.group_by(&.verb).each_value do |list_for_verb|
        audit_one_verb(list_for_verb.sort_by(&.priority))
      end
      find_paths_missing_from_tree
      find_ignored_and_inherited_constraints

      list_of_drawn_routes = @router.list_of_drawn_routes
      Report.new(
        list_of_findings: @list_of_findings.sort_by { |finding| {finding.declared_in_file, finding.declared_on_line, finding.verb, finding.path} },
        declared_route_count: list_of_drawn_routes.count { |route| !route.drawn_as_companion? },
        drawn_route_count: list_of_drawn_routes.size,
        expanded_path_count: list_of_expanded_paths.size,
        node_count: @router.routes.node_count,
        table_bytes: measure_table_bytes(list_of_drawn_routes)
      )
    end

    private def read_expanded_paths_from_tree : Array(ExpandedPath)
      list_of_expanded_paths = [] of ExpandedPath
      @router.routes.list_of_terminal_paths.each do |(list_of_leading_segments, terminal)|
        next if list_of_leading_segments.empty?
        drawn_order = @router.drawn_order_of(terminal.priority)
        verb = list_of_leading_segments.first.segment
        list_of_elements = list_of_leading_segments[1..].map { |segment| PathElement.from_segment(segment) }
        path = ExpandedPath.new(terminal.route, drawn_order, verb, list_of_elements, terminal.priority, terminal.full_path)
        list_of_expanded_paths << path
        (@collection_of_paths_by_drawn_order[drawn_order] ||= [] of ExpandedPath) << path
        (@collection_of_leading_segments_by_drawn_order[drawn_order] ||= [] of Array(Segment(Route))) << list_of_leading_segments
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
          alphabet = verb_alphabet.symbols_for(list_of_route_paths + list_of_nearby)
          audit_one_route(route, drawn_order, list_of_route_paths, list_of_nearby, alphabet)
        end
        list_of_route_paths.each { |path| earlier_index.add(path) if path.matchable? }
      end
    end

    # *list_of_earlier* holds only the earlier paths that may share a
    # request with one of this route's paths; no other path can take
    # requests from it.
    private def audit_one_route(route : Route, drawn_order : Int32, list_of_route_paths : Array(ExpandedPath), list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : Nil
      list_of_reachable = [] of ExpandedPath
      list_of_unreachable = [] of ExpandedPath
      list_of_unproven = [] of ExpandedPath
      list_of_unmatchable = [] of ExpandedPath

      list_of_route_paths.each do |path|
        if !path.matchable?
          list_of_unmatchable << path
        elsif PathLanguage.proven_covered?(path, list_of_earlier, alphabet)
          list_of_unreachable << path
        elsif PathLanguage.request_proving_reachable(path, list_of_earlier, alphabet)
          list_of_reachable << path
        else
          list_of_unproven << path
        end
      end

      # A route is an error only when none of its paths can be reached.
      whole_route_unreachable = list_of_reachable.empty? && list_of_unproven.empty?
      severity = whole_route_unreachable ? Finding::Severity::Error : Finding::Severity::Warning

      list_of_unmatchable.each do |path|
        add_finding(Finding::Category::NeverMatches, severity, route, path.readable_path,
          "#{part_prefix(whole_route_unreachable)}never matches: the router does not match a path with two globs, which keeps each lookup linear in the request's length.")
      end
      list_of_unreachable.each do |path|
        report_unreachable(route, path, list_of_earlier, alphabet, severity, whole_route_unreachable)
      end
      list_of_unproven.each do |path|
        report_unproven(route, path, list_of_earlier, alphabet)
      end
      list_of_reachable.each do |path|
        report_ambiguous_overlap(route, drawn_order, path, list_of_earlier, alphabet)
      end
    end

    private def part_prefix(whole_route : Bool) : String
      whole_route ? "This route " : "This part of the route (its optional segments expanded) "
    end

    private def report_unreachable(route : Route, path : ExpandedPath, list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol), severity : Finding::Severity, whole_route : Bool) : Nil
      list_of_declared_earlier = list_of_earlier.reject(&.route.drawn_as_companion?)
      if COMPANION_VERBS.includes?(path.verb) && !PathLanguage.proven_covered?(path, list_of_declared_earlier, alphabet)
        companion = list_of_earlier.find { |earlier| earlier.route.drawn_as_companion? && PathLanguage.contained_in?(path, earlier, alphabet) }
        add_finding(Finding::Category::RedundantVerb, Finding::Severity::Warning, route, path.readable_path,
          "The line that draws the #{companion ? companion.route.verb.upcase : "earlier"} route already draws a #{path.verb.upcase} route for this path; this line is never reached.",
          companion.try(&.route), companion.try(&.readable_path))
        return
      end

      prefix = part_prefix(whole_route)
      if duplicate = list_of_declared_earlier.find(&.same_shape?(path))
        add_finding(Finding::Category::Duplicate, severity, route, path.readable_path,
          "#{prefix}matches exactly the requests the earlier route matches, and the earlier route answers them all.#{constraint_note(duplicate)}",
          duplicate.route, duplicate.readable_path)
      elsif single = list_of_declared_earlier.find { |earlier| PathLanguage.contained_in?(path, earlier, alphabet) }
        add_finding(Finding::Category::Shadowed, severity, route, path.readable_path,
          "#{prefix}is never reached: every request it matches also matches the earlier route, which was drawn first and wins.#{constraint_note(single)}",
          single.route, single.readable_path, sample_of(PathLanguage.request_both_match(path, single, alphabet)))
      else
        list_of_overlapping = list_of_declared_earlier.select { |earlier| PathLanguage.may_both_match?(path, earlier, alphabet) }
        first_overlapping = list_of_overlapping.first?
        add_finding(Finding::Category::Shadowed, severity, route, path.readable_path,
          "#{prefix}is never reached: earlier routes together (#{list_of_overlapping.size} of them, the first shown) match every request it matches.",
          first_overlapping.try(&.route), first_overlapping.try(&.readable_path))
      end
    end

    private def report_unproven(route : Route, path : ExpandedPath, list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : Nil
      earlier = list_of_earlier.find { |candidate| PathLanguage.may_both_match?(path, candidate, alphabet) }
      add_finding(Finding::Category::MayBeShadowed, Finding::Severity::Warning, route, path.readable_path,
        "The audit cannot tell whether any request reaches this path: an earlier route's parameter rule may accept the same segments, and the audit cannot compare the two rules (custom rules, or rules of different kinds). Check it by hand, or draw it before the earlier route.",
        earlier.try(&.route), earlier.try(&.readable_path))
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

        add_finding(Finding::Category::AmbiguousOverlap, Finding::Severity::Warning, route, path.readable_path,
          "Some requests match both routes and the earlier one answers them; neither path is a narrower case of the other.",
          earlier.route, earlier.readable_path, sample_of(sample))
        return
      end
    end

    # A path a drawn route added that is no longer in the tree: a later route
    # drew a glob with another name at the same position, and a tree position
    # holds one glob, so the later glob replaced the branch.
    private def find_paths_missing_from_tree : Nil
      list_of_drawn_routes = @router.list_of_drawn_routes
      list_of_drawn_routes.each_with_index do |route, drawn_order|
        next if route.drawn_as_companion?
        list_of_present = (@collection_of_paths_by_drawn_order[drawn_order]? || [] of ExpandedPath).map(&.stored_path)
        list_of_expected = expansions_of(route.trail)
        list_of_missing = list_of_expected - list_of_present
        next if list_of_missing.empty?

        severity = list_of_present.empty? ? Finding::Severity::Error : Finding::Severity::Warning
        list_of_missing.each do |stored_path|
          replacing = route_replacing_glob_of(stored_path, list_of_drawn_routes[(drawn_order + 1)..])
          add_finding(Finding::Category::NeverMatches, severity, route, readable(stored_path),
            "#{part_prefix(list_of_present.empty?)}was dropped from the router's tree: a later route drew a glob with a different name at the same position, and the tree keeps one glob per position, the last one drawn. Give the globs the same name.",
            replacing, replacing.try { |later| readable(later.trail) }, nil, "replaced by")
        end
      end
    end

    # The first of *list_of_later_routes* with a glob of another name at the
    # position of *stored_path*'s first glob, after the same segments.
    private def route_replacing_glob_of(stored_path : String, list_of_later_routes : Array(Route)) : Route?
      list_of_segments = stored_path.split('/', remove_empty: true)
      glob_index = list_of_segments.index(&.starts_with?('*'))
      return nil unless glob_index
      leading = list_of_segments[0, glob_index]

      list_of_later_routes.find do |later|
        expansions_of(later.trail).any? do |later_path|
          later_segments = later_path.split('/', remove_empty: true)
          later_segments.size > glob_index && later_segments[0, glob_index] == leading &&
            later_segments[glob_index].starts_with?('*') && later_segments[glob_index] != list_of_segments[glob_index]
        end
      end
    end

    private def expansions_of(trail : String) : Array(String)
      Parsers::OptionalSegmentResolver.necessary?(trail) ? Parsers::OptionalSegmentResolver.resolve(trail) : [trail]
    end

    private def readable(stored_path : String) : String
      "/" + stored_path.split('/', remove_empty: true)[1..].join('/')
    end

    # Routes that draw `:name` at the same position share that tree segment
    # and its rule, the one the first of them declared. Reports a route
    # whose declared rule is not applied, and one that declared no rule but
    # gets an earlier route's.
    private def find_ignored_and_inherited_constraints : Nil
      @router.list_of_drawn_routes.each_with_index do |route, drawn_order|
        next if route.drawn_as_companion?
        reported = Set(String).new
        (@collection_of_leading_segments_by_drawn_order[drawn_order]? || [] of Array(Segment(Route))).each do |list_of_leading_segments|
          list_of_leading_segments.each do |segment|
            next unless segment.is_a?(VariableSegment(Route))
            parameter_name = segment.parameter
            next if reported.includes?(parameter_name)
            declared_rule = route.constraints[parameter_name]?
            applied_rule = segment.constraint
            next if declared_rule == applied_rule

            reported << parameter_name
            report_constraint_mismatch(route, parameter_name, declared_rule, applied_rule)
          end
        end
      end
    end

    private def report_constraint_mismatch(route : Route, parameter_name : String, declared_rule : ParamConstraint?, applied_rule : ParamConstraint?) : Nil
      path = "#{route.scope}#{route.resource}"
      if declared_rule
        applied_description = applied_rule ? "with the rule #{applied_rule}" : "with no rule"
        add_finding(Finding::Category::IgnoredConstraint, Finding::Severity::Warning, route, path,
          "Its rule for :#{parameter_name} (#{declared_rule}) is not applied: an earlier route drew :#{parameter_name} at the same position #{applied_description}, and routes share that segment's rule.")
      elsif applied_rule
        add_finding(Finding::Category::InheritedConstraint, Finding::Severity::Warning, route, path,
          "It declares no rule for :#{parameter_name}, but an earlier route drew :#{parameter_name} at the same position with the rule #{applied_rule}, and routes share that segment's rule: a request whose :#{parameter_name} fails #{applied_rule} never reaches this route.")
      end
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

    private def add_finding(category : Finding::Category, severity : Finding::Severity, route : Route, path : String, explanation : String,
                            other : Route? = nil, other_path : String? = nil, sample : String? = nil, relation : String = "earlier") : Nil
      @list_of_findings << Finding.new(category, severity, route, path, explanation, other, other_path, sample, relation)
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
    # `{any}` is.
    private class VerbAlphabet
      @list_of_words : Array(String)
      @list_of_words_passing_rule = [] of {ParamConstraint, Array(String)}

      def initialize(list_of_paths : Array(ExpandedPath))
        words = Set(String).new
        list_of_paths.each do |path|
          path.list_of_elements.each { |element| words << element.text if element.kind.fixed? }
        end
        @list_of_words = words.to_a
      end

      # Words, then `{any}`, then one `{rule}` symbol per distinct rule.
      def symbols_for(list_of_paths : Array(ExpandedPath)) : Array(SegmentSymbol)
        words = Set(String).new
        list_of_rules = [] of ParamConstraint
        list_of_paths.each do |path|
          path.list_of_elements.each do |element|
            words << element.text if element.kind.fixed?
            if rule = element.constraint
              list_of_rules << rule unless list_of_rules.includes?(rule)
            end
          end
        end
        list_of_rules.each { |rule| words.concat(words_passing(rule)) }
        list_of_runs = list_of_rules.compact_map(&.as?(ParamConstraints::CharacterRun))
        words.concat(CharacterRunSamples.new(list_of_runs, words).list_of_samples)

        symbols = words.map { |word| SegmentSymbol.new(word) }
        symbols << SegmentSymbol.new
        # Character runs are judged on the samples above; other rules keep a
        # symbol of their own.
        list_of_rules.each do |rule|
          symbols << SegmentSymbol.new(rule: rule) unless rule.is_a?(ParamConstraints::CharacterRun)
        end
        symbols
      end

      private def words_passing(rule : ParamConstraint) : Array(String)
        if cached = @list_of_words_passing_rule.find { |(cached_rule, _)| cached_rule == rule }
          return cached[1]
        end
        passing = @list_of_words.select { |word| rule.matches?(word) }
        @list_of_words_passing_rule << {rule, passing}
        passing
      end
    end

    # Concrete segments that, together, pass and fail a set of character-run
    # rules in every combination a real segment can: one per set of
    # character classes the rules tell apart (characters every rule treats
    # alike form one class), at each length where a rule's length bound
    # changes its answer. Judged by the rules themselves, they make the
    # audit exact for character runs.
    private struct CharacterRunSamples
      # Characters a sample may use: segment-safe and readable.
      LIST_OF_CANDIDATE_BYTES = ((('0'.ord)..('9'.ord)).to_a + (('a'.ord)..('z'.ord)).to_a + (('A'.ord)..('Z'.ord)).to_a + ['-'.ord, '_'.ord, '.'.ord, '~'.ord, '!'.ord]).map(&.to_u8)
      # Past this many classes, samples combine at most two classes.
      MOST_CLASSES_FOR_EVERY_COMBINATION = 8

      # *taken_words* are the table's words; a sample must differ from them,
      # since a word is already its own symbol.
      def initialize(@list_of_runs : Array(ParamConstraints::CharacterRun), @taken_words : Set(String))
      end

      def list_of_samples : Array(String)
        return [] of String if @list_of_runs.empty?

        list_of_classes = characters_per_class
        list_of_lengths = interesting_lengths
        samples = Set(String).new
        combinations_of(list_of_classes.size).each do |list_of_class_indexes|
          ([list_of_class_indexes.size] + list_of_lengths).uniq.each do |length|
            next if length < list_of_class_indexes.size
            if sample = untaken_sample(list_of_classes, list_of_class_indexes, length)
              samples << sample
            end
          end
        end
        samples.to_a
      end

      # A segment of *length* characters using every class in
      # *list_of_class_indexes*, built from the classes' characters in turn,
      # shifted until it is not one of the table's words.
      private def untaken_sample(list_of_classes : Array(Array(UInt8)), list_of_class_indexes : Array(Int32), length : Int32) : String?
        most_members = list_of_class_indexes.max_of { |index| list_of_classes[index].size }
        most_members.times do |shift|
          bytes = Bytes.new(length) do |position|
            members = list_of_classes[list_of_class_indexes[position % list_of_class_indexes.size]]
            members[(position // list_of_class_indexes.size + shift) % members.size]
          end
          sample = String.new(bytes)
          return sample unless @taken_words.includes?(sample)
        end
        nil
      end

      # The candidate characters grouped by how the rules treat them.
      private def characters_per_class : Array(Array(UInt8))
        classes = {} of Array(Bool) => Array(UInt8)
        LIST_OF_CANDIDATE_BYTES.each do |byte|
          signature = @list_of_runs.map(&.accepts_character?(byte))
          (classes[signature] ||= [] of UInt8) << byte
        end
        classes.values
      end

      private def combinations_of(class_count : Int32) : Array(Array(Int32))
        largest = class_count <= MOST_CLASSES_FOR_EVERY_COMBINATION ? class_count : 2
        indexes = (0...class_count).to_a
        (1..largest).flat_map { |size| indexes.each_combination(size).to_a }
      end

      private def interesting_lengths : Array(Int32)
        lengths = Set{1}
        @list_of_runs.each do |run|
          lengths << run.min_length if run.min_length > 0
          if maximum = run.max_length
            lengths << maximum
            lengths << maximum + 1
          end
        end
        lengths.to_a
      end
    end

    # Earlier paths filed under their leading fixed words, so a path is
    # compared only with paths whose leading words agree with its own.
    private class EarlierPathIndex
      @list_here = [] of ExpandedPath
      @collection_of_children_by_word = {} of String => EarlierPathIndex

      def add(path : ExpandedPath, depth : Int32 = 0) : Nil
        element = path.list_of_elements[depth]?
        if element && element.kind.fixed?
          (@collection_of_children_by_word[element.text] ||= EarlierPathIndex.new).add(path, depth + 1)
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
          if child = @collection_of_children_by_word[element.text]?
            child.collect(path, depth + 1, collected)
          end
        else
          @collection_of_children_by_word.each_value { |child| child.collect_all(collected) }
        end
      end

      protected def collect_all(collected : Array(ExpandedPath)) : Nil
        collected.concat(@list_here)
        @collection_of_children_by_word.each_value { |child| child.collect_all(collected) }
      end
    end
  end
end
