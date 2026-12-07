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

    @list_of_drawn_routes : Array(DrawnRoute)

    def initialize(@router : Router)
      @list_of_drawn_routes = @router.list_of_drawn_routes
    end

    def perform : Report
      list_of_expanded_paths = read_expanded_paths_from_tree
      list_of_expanded_paths.group_by(&.verb).each_value do |list_for_verb|
        audit_one_verb(list_for_verb.sort_by(&.priority))
      end
      find_paths_missing_from_tree
      find_ignored_and_inherited_constraints

      list_of_drawn_routes = @list_of_drawn_routes
      Report.new(
        list_of_findings: @list_of_findings.sort_by { |finding| {finding.declared_in_file, finding.declared_on_line, finding.verb, finding.path} },
        declared_route_count: list_of_drawn_routes.count { |route| !route.drawn_as_companion? },
        drawn_route_count: list_of_drawn_routes.size,
        expanded_path_count: list_of_expanded_paths.size,
        node_count: @router.routes.node_count,
        table_bytes: measure_table_bytes(list_of_drawn_routes)
      )
    end

    private MEASURED_BYTES_WANTED  = 1_u64 << 20
    private MAX_MEASURING_REBUILDS = 10_000

    private def read_expanded_paths_from_tree : Array(ExpandedPath)
      list_of_expanded_paths = [] of ExpandedPath
      @router.routes.list_of_terminal_paths.each do |(list_of_leading_segments, terminal)|
        next if list_of_leading_segments.empty?
        drawn_order = @router.drawn_order_of(terminal.priority)
        verb = list_of_leading_segments.first.segment
        list_of_elements = list_of_leading_segments[1..].map { |segment| PathElement.from_segment(segment) }
        path = ExpandedPath.new(@list_of_drawn_routes[drawn_order], drawn_order, verb, list_of_elements, terminal.priority, terminal.full_path)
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
    private def audit_one_route(route : DrawnRoute, drawn_order : Int32, list_of_route_paths : Array(ExpandedPath), list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : Nil
      list_of_reachable = [] of ExpandedPath
      list_of_unreachable = [] of ExpandedPath
      list_of_unproven = [] of ExpandedPath
      list_of_unmatchable = [] of ExpandedPath
      list_of_refused_by_own_rule = [] of ExpandedPath

      list_of_route_paths.each do |path|
        if !path.matchable?
          list_of_unmatchable << path
        elsif PathLanguage.proven_covered?(path, [] of ExpandedPath, alphabet)
          # Covered by nothing at all: one of its own rules accepts no
          # segment a request can hold.
          list_of_refused_by_own_rule << path
        elsif PathLanguage.proven_covered?(path, list_of_competing_paths(path, list_of_earlier), alphabet)
          list_of_unreachable << path
        elsif PathLanguage.request_proving_reachable(path, list_of_competing_paths(path, list_of_earlier), alphabet)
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
      list_of_refused_by_own_rule.each do |path|
        add_finding(Finding::Category::NeverMatches, severity, route, path.readable_path,
          "#{part_prefix(whole_route_unreachable)}never matches: a parameter rule on it accepts no segment a request can hold (an empty value, a value with `/`, or a length no segment has).")
      end
      list_of_unreachable.each do |path|
        report_unreachable(route, path, list_of_competing_paths(path, list_of_earlier), alphabet, severity, whole_route_unreachable)
      end
      list_of_unproven.each do |path|
        report_unproven(route, path, list_of_competing_paths(path, list_of_earlier), alphabet)
      end
      list_of_reachable.each do |path|
        report_ambiguous_overlap(route, drawn_order, path, list_of_competing_paths(path, list_of_earlier), alphabet)
      end
    end

    # The earlier paths that can take requests from *path*. A request that a
    # `constraint` block's route rejects goes on to the routes drawn after it
    # on the same tree path (see `HTTP::Request#matched_route`). So when every
    # earlier route on *path*'s own tree path sits in a constraint block, none
    # of them keeps a request from it. Nor does any route drawn after the
    # first of them on another path: the first matches every request *path*
    # matches and wins over those. Only the routes drawn before it compete.
    #
    # A path that ends in a response extension (`/export.json`) is the
    # exception: `Router#match` checks the first route's constraint itself
    # there and does not hand a rejected request on, so every earlier route
    # still competes.
    private def list_of_competing_paths(path : ExpandedPath, list_of_earlier : Array(ExpandedPath)) : Array(ExpandedPath)
      return list_of_earlier if spells_response_extension?(path)

      list_of_same_tree_path = list_of_earlier.select { |earlier| earlier.stored_path == path.stored_path }
      return list_of_earlier if list_of_same_tree_path.empty?
      return list_of_earlier unless list_of_same_tree_path.all?(&.route.request_constraint)

      first_priority = list_of_same_tree_path.min_of(&.priority)
      list_of_earlier.select { |earlier| earlier.priority < first_priority }
    end

    # Whether *path* ends in a fixed segment that spells a known response
    # extension, as `Router#match` reads it.
    private def spells_response_extension?(path : ExpandedPath) : Bool
      last_element = path.list_of_elements.last?
      return false unless last_element && last_element.kind.fixed?

      Router::PATH_EXTENSIONS.any? { |extension| last_element.text.ends_with?(extension) }
    end

    private def part_prefix(whole_route : Bool) : String
      whole_route ? "This route " : "This part of the route (its optional segments expanded) "
    end

    private def report_unreachable(route : DrawnRoute, path : ExpandedPath, list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol), severity : Finding::Severity, whole_route : Bool) : Nil
      list_of_declared_earlier = list_of_earlier.reject(&.route.drawn_as_companion?)
      if COMPANION_VERBS.includes?(path.verb) && !PathLanguage.proven_covered?(path, list_of_declared_earlier, alphabet)
        # A companion answers it. When the companion repeats this line
        # exactly, the line is merely redundant; otherwise a broader route's
        # companion swallows it, and it is shadowed like any other route.
        if companion = list_of_earlier.find { |earlier| earlier.route.drawn_as_companion? && earlier.same_shape?(path) }
          add_finding(Finding::Category::RedundantVerb, Finding::Severity::Warning, route, path.readable_path,
            "The line that draws this path for another verb already draws its #{path.verb.upcase} route, as every `get` (and, for OPTIONS, every verb) line does; this line is never reached.",
            companion.route, companion.readable_path)
          return
        end
        list_of_declared_earlier = list_of_earlier
      end

      prefix = part_prefix(whole_route)
      # A same-shape route with no constraint answers every request, so it is
      # the one to name.
      duplicate = list_of_declared_earlier.find { |earlier| earlier.same_shape?(path) && earlier.route.request_constraint.nil? }
      duplicate ||= list_of_declared_earlier.find(&.same_shape?(path))
      if duplicate
        add_finding(Finding::Category::Duplicate, severity, route, path.readable_path,
          "#{prefix}matches exactly the requests the earlier route matches, and the earlier route answers them all.#{constraint_note(duplicate, path)}",
          duplicate.route, duplicate.readable_path)
      elsif single = list_of_declared_earlier.find { |earlier| PathLanguage.contained_in?(path, earlier, alphabet) }
        add_finding(Finding::Category::Shadowed, severity, route, path.readable_path,
          "#{prefix}is never reached: every request it matches also matches the earlier route, which was drawn first and wins.#{constraint_note(single, path)}",
          single.route, single.readable_path, sample_of(PathLanguage.request_both_match(path, single, alphabet)))
      else
        list_of_overlapping = list_of_declared_earlier.select { |earlier| PathLanguage.may_both_match?(path, earlier, alphabet) }
        first_overlapping = list_of_overlapping.first?
        add_finding(Finding::Category::Shadowed, severity, route, path.readable_path,
          "#{prefix}is never reached: earlier routes together (#{list_of_overlapping.size} of them, the first shown) match every request it matches.",
          first_overlapping.try(&.route), first_overlapping.try(&.readable_path))
      end
    end

    private def report_unproven(route : DrawnRoute, path : ExpandedPath, list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : Nil
      earlier = list_of_earlier.find { |candidate| PathLanguage.may_both_match?(path, candidate, alphabet) }
      if earlier
        add_finding(Finding::Category::MayBeShadowed, Finding::Severity::Warning, route, path.readable_path,
          "The audit cannot tell whether any request reaches this path: an earlier route's parameter rule may accept the same segments, and the audit cannot compare the two rules (custom rules, or rules of different kinds). Check it by hand, or draw it before the earlier route.",
          earlier.route, earlier.readable_path)
      else
        add_finding(Finding::Category::MayBeShadowed, Finding::Severity::Warning, route, path.readable_path,
          "The audit found no segment this path's custom rule accepts among the table's words and its everyday probes (numbers, words, dates, UUIDs), so it cannot tell whether any request reaches the path. Check the rule by hand.")
      end
    end

    # Reports the first earlier route that takes some, not all, of this
    # path's requests while not being a narrower case of it. An earlier
    # narrower route (`/pets/new` before `/pets/:id`) is the usual way to
    # carve out an exception and is not reported.
    private def report_ambiguous_overlap(route : DrawnRoute, drawn_order : Int32, path : ExpandedPath, list_of_earlier : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : Nil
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
      list_of_drawn_routes = @list_of_drawn_routes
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
            replacing, replacing.try { |later| readable(later.trail) }, nil, Finding::Relation::ReplacedBy)
        end
      end
    end

    # The first of *list_of_later_routes* with a glob of another name at the
    # position of *stored_path*'s first glob, after the same segments.
    private def route_replacing_glob_of(stored_path : String, list_of_later_routes : Array(DrawnRoute)) : DrawnRoute?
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
      @list_of_drawn_routes.each_with_index do |route, drawn_order|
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

    private def report_constraint_mismatch(route : DrawnRoute, parameter_name : String, declared_rule : ParamConstraint?, applied_rule : ParamConstraint?) : Nil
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

    private def constraint_note(earlier : ExpandedPath, path : ExpandedPath) : String
      return "" unless earlier.route.request_constraint
      if earlier.stored_path == path.stored_path && spells_response_extension?(path)
        return " The earlier route sits in a constraint block on this same path, but the path ends in a response extension: there a request the earlier route's constraint rejects is not handed on to later routes on the path, so later versions on it are unreachable and get 404 (or the route without the extension)."
      end
      " The earlier route sits in a constraint block; a request its constraint rejects goes on only to later routes drawn on that same path (parameter names included), or gets 404, so it still never reaches this one."
    end

    private def sample_of(list_of_symbols : Array(SegmentSymbol)?) : String?
      if list_of_symbols
        "/" + list_of_symbols.join('/')
      end
    end

    private def add_finding(category : Finding::Category, severity : Finding::Severity, route : DrawnRoute, path : String, explanation : String,
                            other : DrawnRoute? = nil, other_path : String? = nil, sample : String? = nil, relation : Finding::Relation = Finding::Relation::Earlier) : Nil
      @list_of_findings << Finding.new(category, severity, route, path, explanation, other, other_path, sample, relation)
    end

    # Rebuilds the tree from the drawn routes and counts the bytes that took.
    # The collector counts allocated bytes only as each thread refills its
    # free lists, so one small rebuild can read as nothing. Rebuild until at
    # least a mebibyte has been counted and divide by the rebuilds.
    private def measure_table_bytes(list_of_drawn_routes : Array(DrawnRoute)) : Int64
      return 0_i64 if list_of_drawn_routes.empty?
      before = GC.stats.total_bytes
      rebuilds = 0
      counted = 0_u64
      while counted < MEASURED_BYTES_WANTED && rebuilds < MAX_MEASURING_REBUILDS
        rebuilt = RouteSet(Route).new
        list_of_drawn_routes.each { |drawn| rebuilt.add(drawn.trail, drawn.route, drawn.constraints) }
        rebuilds += 1
        counted = GC.stats.total_bytes - before
      end
      (counted // rebuilds).to_i64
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

      # Words (the table's, those passing a rule, and `OneOf` values), then
      # samples for the character runs, then `{any}`, then a `{rule}` symbol
      # for each other rule.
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
        list_of_rules.each do |rule|
          words.concat(words_passing(rule))
          if rule.is_a?(ParamConstraints::OneOf)
            # A segment is never empty and never holds `/`.
            rule.list_of_values.each { |value| words << value if segment_word?(value) }
          end
          if needs_everyday_probes?(rule)
            LIST_OF_EVERYDAY_PROBES.each { |probe| words << probe if rule.matches?(probe) }
          end
        end
        list_of_runs = list_of_rules.compact_map(&.as?(ParamConstraints::CharacterRun))
        list_of_samples = CharacterRunSamples.new(list_of_runs, words).list_of_samples

        symbols = words.map { |word| SegmentSymbol.new(word) }
        list_of_samples.each { |sample| symbols << SegmentSymbol.sample(sample) }
        symbols << SegmentSymbol.new
        list_of_rules.each do |rule|
          symbols << SegmentSymbol.new(rule: rule) unless RuleRelation.judges_samples_exactly?(rule)
        end
        symbols
      end

      # Everyday segments a custom rule is tried on, so a rule written for
      # ordinary values gets a concrete witness.
      LIST_OF_EVERYDAY_PROBES = [
        "1", "42", "2026", "0", "-1", "1.5", "a", "z", "abc", "Abc", "ABC", "abc1", "a-b", "a_b", "a.b",
        "hello-world", "2026-12-03", "en", "en-US", "550e8400-e29b-41d4-a716-446655440000", "deadbeef",
        "x" * 64, SegmentSymbol::PROBE,
      ]

      private def segment_word?(value : String) : Bool
        !value.empty? && !value.includes?('/')
      end

      # A rule the audit judges only through words: not a character run or a
      # one-of (judged exactly), not slug or UUID (which have a `{rule}`
      # witness of their own).
      private def needs_everyday_probes?(rule : ParamConstraint) : Bool
        !RuleRelation.judges_samples_exactly?(rule) && !RuleRelation.has_members_beyond_any_word_list?(rule)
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
    # rules in every combination a real segment can. A character run judges
    # a segment by the set of character classes it uses (characters every run
    # treats alike form one class) and by its length, so one sample is made
    # for each set of classes that gives a distinct answer, at each length
    # where some run's length bound changes its answer. Judged by the runs
    # themselves, the samples make the audit exact for character runs.
    private struct CharacterRunSamples
      # Every byte a segment can hold below 128 (a segment never holds `/`),
      # readable ones first so samples print well.
      LIST_OF_CANDIDATE_BYTES = ((33_u8..126_u8).to_a + (0_u8..32_u8).to_a + [127_u8]).reject { |byte| byte == '/'.ord }

      # *taken_words* are the table's words; a sample must differ from them,
      # since a word is already its own symbol.
      def initialize(@list_of_runs : Array(ParamConstraints::CharacterRun), @taken_words : Set(String))
      end

      def list_of_samples : Array(String)
        return [] of String if @list_of_runs.empty?

        list_of_classes = characters_per_class
        list_of_lengths = interesting_lengths
        samples = Set(String).new
        class_sets_with_distinct_answers(list_of_classes).each do |answer, list_of_class_indexes|
          ([list_of_class_indexes.size] + list_of_lengths).uniq.each do |length|
            next if length < list_of_class_indexes.size
            # Every length up to the next breakpoint gets the same answers.
            band_end = list_of_lengths.select { |breakpoint| breakpoint > length }.min?
            if sample = untaken_sample(list_of_classes, answer, list_of_class_indexes, length, band_end)
              samples << sample
            end
          end
        end
        samples.to_a
      end

      # The candidate characters grouped by how the runs treat them, each
      # group with the runs that accept it.
      private def characters_per_class : Array({Array(Bool), Array(UInt8)})
        classes = {} of Array(Bool) => Array(UInt8)
        LIST_OF_CANDIDATE_BYTES.each do |byte|
          signature = @list_of_runs.map(&.accepts_character?(byte))
          (classes[signature] ||= [] of UInt8) << byte
        end
        classes.to_a
      end

      # One set of classes for each distinct answer the runs can give on the
      # characters alone: a segment's answer is the classes' answers combined
      # (a run accepts it when it accepts every class used), so the answers
      # are closed under combining, found here breadth first.
      private def class_sets_with_distinct_answers(list_of_classes : Array({Array(Bool), Array(UInt8)})) : Array({Array(Bool), Array(Int32)})
        found = {} of Array(Bool) => Array(Int32)
        queue = Deque(Array(Bool)).new
        list_of_classes.each_with_index do |(signature, _), index|
          next if found.has_key?(signature)
          found[signature] = [index]
          queue << signature
        end
        while answer = queue.shift?
          list_of_class_indexes = found[answer]
          list_of_classes.each_with_index do |(signature, _), index|
            combined = answer.zip(signature).map { |(mine, theirs)| mine && theirs }
            next if found.has_key?(combined)
            found[combined] = (list_of_class_indexes + [index]).uniq
            queue << combined
          end
        end
        found.to_a
      end

      # A segment whose characters give the runs *answer* and that is not
      # one of the table's words, *length* characters long or longer but
      # shorter than *band_end*, where the runs' answers are the same. `nil`
      # only when every such segment is a table word, so the words already
      # stand for the answer.
      private def untaken_sample(list_of_classes : Array({Array(Bool), Array(UInt8)}), answer : Array(Bool), list_of_class_indexes : Array(Int32), length : Int32, band_end : Int32?) : String?
        longest_word = @taken_words.max_of?(&.bytesize) || 0
        # A segment longer than every word is never a word.
        last_length = Math.max(length, Math.min(band_end ? band_end - 1 : Int32::MAX, longest_word + 1))
        (length..last_length).each do |candidate_length|
          if sample = first_untaken_of_length(list_of_classes, answer, list_of_class_indexes, candidate_length)
            return sample
          end
        end
        nil
      end

      # The first segment of *length* characters, in counting order, whose
      # characters give the runs *answer* and that is not a table word. Every
      # such segment uses only classes each run that *answer* accepts also
      # accepts, so the count runs over those classes' characters: first
      # those of *list_of_class_indexes*, one set known to give *answer*, so
      # the first candidates already give it in the common case.
      private def first_untaken_of_length(list_of_classes : Array({Array(Bool), Array(UInt8)}), answer : Array(Bool), list_of_class_indexes : Array(Int32), length : Int32) : String?
        list_of_allowed_indexes = list_of_class_indexes.dup
        list_of_classes.each_with_index do |(signature, _), index|
          next if list_of_allowed_indexes.includes?(index)
          keeps_answer = answer.each_with_index.all? { |(accepted, run_index)| !accepted || signature[run_index] }
          list_of_allowed_indexes << index if keeps_answer
        end
        list_of_members = list_of_allowed_indexes.flat_map { |index| list_of_classes[index][1] }
        class_of_byte = {} of UInt8 => Int32
        list_of_allowed_indexes.each { |index| list_of_classes[index][1].each { |byte| class_of_byte[byte] = index } }

        # Start from one character of each known class in turn.
        counter = Array.new(length) do |position|
          members_index = 0
          if position < list_of_class_indexes.size
            first_byte = list_of_classes[list_of_class_indexes[position]][1].first
            members_index = list_of_members.index(first_byte) || 0
          end
          members_index
        end
        start = counter.dup
        loop do
          bytes = Bytes.new(length) { |position| list_of_members[counter[position]] }
          if answer_of(bytes, list_of_classes, class_of_byte) == answer
            sample = String.new(bytes)
            return sample unless @taken_words.includes?(sample)
          end
          advance(counter, list_of_members.size)
          return nil if counter == start
        end
      end

      # The runs' answers on the characters alone: a run accepts the segment
      # when it accepts every character's class.
      private def answer_of(bytes : Bytes, list_of_classes : Array({Array(Bool), Array(UInt8)}), class_of_byte : Hash(UInt8, Int32)) : Array(Bool)
        combined = Array.new(@list_of_runs.size, true)
        bytes.each do |byte|
          signature = list_of_classes[class_of_byte[byte]][0]
          signature.each_with_index { |accepted, run_index| combined[run_index] = false unless accepted }
        end
        combined
      end

      # Moves *counter* to the next combination, last position fastest,
      # wrapping around after the last one.
      private def advance(counter : Array(Int32), member_count : Int32) : Nil
        position = counter.size - 1
        while position >= 0
          counter[position] += 1
          return if counter[position] < member_count
          counter[position] = 0
          position -= 1
        end
      end

      # Lengths where some run's answer can change: 1, each run's least
      # length, its greatest, and one past its greatest.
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
