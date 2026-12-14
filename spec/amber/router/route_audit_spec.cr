require "../../spec_helper"

module Amber::Router
  # Rejects every request, like a `constraint` block for another host.
  class RouteAuditRejectsAllConstraint
    include Constraint

    def matches?(request : HTTP::Request) : Bool
      false
    end
  end

  # Builds a route outside the DSL, named "R<index>" so a test can find it in
  # the report and in match results.
  private def self.route_audit_route(index : Int32, path : String, constraints : Hash | NamedTuple = {} of String => ParamConstraint) : Route
    Route.new("GET", path, ->(context : HTTP::Server::Context) { }, :show, :web, Scope.new, "R#{index}", constraints)
  end

  # Every request shaped like *resource* (its optional parts expanded):
  # fixed words kept, each parameter filled with each of *list_of_words*,
  # each glob with each of *list_of_glob_fillers*.
  private def self.route_shaped_requests(resource : String, list_of_words : Array(String), list_of_glob_fillers : Array(String)) : Array(String)
    list_of_paths = Parsers::OptionalSegmentResolver.necessary?(resource) ? Parsers::OptionalSegmentResolver.resolve(resource) : [resource]
    list_of_paths.flat_map do |path|
      list_of_requests = [""]
      path.split('/', remove_empty: true).each do |segment|
        list_of_choices = if segment.starts_with?(':')
                            list_of_words
                          elsif segment.starts_with?('*')
                            list_of_glob_fillers
                          else
                            [segment]
                          end
        list_of_requests = list_of_requests.flat_map { |prefix| list_of_choices.map { |choice| "#{prefix}/#{choice}" } }
      end
      list_of_requests.map { |request| request.empty? ? "/" : request }
    end
  end

  private def self.audit(router : Router) : RouteAudit::Report
    RouteAudit::AuditRouteTable.new(router).perform
  end

  private def self.finding_for(report : RouteAudit::Report, path : String, verb = "GET") : RouteAudit::Finding?
    report.list_of_findings.find { |finding| finding.path == path && finding.verb == verb }
  end

  # R0: how the default span router resolves a request two routes could
  # match. The audit's rules rest on each of these.
  describe "Router resolution when two routes could match (R0)" do
    it "lets the first drawn route win over a later fixed segment" do
      router = Router.new
      router.draw :web do
        get "/pets/:id", HelloController, :show
        get "/pets/new", HelloController, :new
      end

      router.match("GET", "/pets/new").payload.try(&.action).should eq :show
    end

    it "lets an earlier fixed segment win over a later parameter" do
      router = Router.new
      router.draw :web do
        get "/pets/new", HelloController, :new
        get "/pets/:id", HelloController, :show
      end

      router.match("GET", "/pets/new").payload.try(&.action).should eq :new
      router.match("GET", "/pets/7").payload.try(&.action).should eq :show
    end

    it "lets an earlier glob win over a later, longer fixed path" do
      router = Router.new
      router.draw :web do
        get "/files/*path", HelloController, :index
        get "/files/a/raw", HelloController, :show
      end

      router.match("GET", "/files/a/raw").payload.try(&.action).should eq :index
    end

    it "matches a glob against one or more segments, never none" do
      router = Router.new
      router.draw :web do
        get "/files/*path", HelloController, :index
      end

      router.match("GET", "/files").found?.should be_false
      router.match("GET", "/files/a").found?.should be_true
      router.match("GET", "/files/a/b/c").found?.should be_true
    end

    it "never matches a route with two globs" do
      router = Router.new
      router.draw :web do
        get "/a/*first/b/*second", HelloController, :index
      end

      router.match("GET", "/a/x/b/y").found?.should be_false
      router.match("GET", "/a/x/y/b/z/w").found?.should be_false
    end

    it "looks up a long request against glob routes in time linear in its length" do
      router = Router.new
      router.draw :web do
        get "/*a/x/*b/x/*c/y", HelloController, :index
        get "/*a/x/*b/y", HelloController, :index
        get "/*a/x/:id/y", HelloController, :show
      end
      long_path = "/x" * 4_000

      started = Time.instant
      router.match("GET", long_path).found?.should be_false
      router.match("GET", long_path + "/y").payload.try(&.action).should eq :show
      (Time.instant - started).should be < 1.second
    end

    it "keeps only the last glob drawn at one position, dropping the earlier glob's routes" do
      router = Router.new
      router.draw :web do
        get "/docs/*page/edit", HelloController, :edit
        get "/docs/*path", HelloController, :show
      end

      router.match("GET", "/docs/a/edit").payload.try(&.action).should eq :show
    end

    it "reaches a later glob route when an earlier one's tail does not fit the request" do
      router = Router.new
      router.draw :web do
        get "/*h/b", HelloController, :index
        get "/*h/b/a", HelloController, :show
      end

      router.match("GET", "/x/b/a").payload.try(&.action).should eq :show
      router.match("GET", "/x/b").payload.try(&.action).should eq :index
    end

    it "keeps the first route's rule for a shared :parameter segment" do
      router = Router.new
      router.add(route_audit_route(0, "/items/:id", {"id" => :numeric}))
      router.add(route_audit_route(1, "/items/:id/raw"))

      router.match("GET", "/items/abc/raw").found?.should be_false
      router.match("GET", "/items/7/raw").payload.try(&.controller).should eq "R1"
    end

    it "chooses a constrained route before its constraint is checked (the request, not Router#match, tries later routes on the path)" do
      router = Router.new
      rejects_all = RouteAuditRejectsAllConstraint.new
      router.draw :web do
        constraint rejects_all do
          get "/dashboard", HelloController, :index
        end
        get "/dashboard", HelloController, :show
      end

      router.match("GET", "/dashboard").payload.try(&.action).should eq :index
    end
  end

  describe RouteAudit::AuditRouteTable do
    it "reports one finding of each kind on the fixture table" do
      router = Router.new
      router.draw :web do
        get "/pets/:id", HelloController, :show
        get "/pets/new", HelloController, :new
        get "/owners", HelloController, :index
        get "/owners", HelloController, :world
        get "/files/*path", HelloController, :index
        get "/files/:name/raw", HelloController, :show
        get "/a/*first/b/*second", HelloController, :index
        get "/reports/:year/summary", HelloController, :index
        get "/reports/annual/:format", HelloController, :show
        get "/health", HelloController, :index
        head "/health", HelloController, :index
        get "/items/:id", HelloController, :show, {"id" => :numeric}
        get "/items/:id/raw", HelloController, :show, {"id" => :uuid}
        get "/docs/*page/edit", HelloController, :edit
        get "/docs/*path", HelloController, :show
      end

      report = audit(router)

      shadowed = finding_for(report, "/pets/new").should_not be_nil
      shadowed.category.should eq RouteAudit::Finding::Category::Shadowed
      shadowed.other_path.should eq "/pets/:id"
      shadowed.sample_request.should eq "/pets/new"
      shadowed.declared_in_file.should end_with "route_audit_spec.cr"
      shadowed.declared_on_line.should be > 0

      finding_for(report, "/owners").try(&.category).should eq RouteAudit::Finding::Category::Duplicate
      finding_for(report, "/files/:name/raw").try(&.category).should eq RouteAudit::Finding::Category::Shadowed

      ambiguous = finding_for(report, "/reports/annual/:format").should_not be_nil
      ambiguous.category.should eq RouteAudit::Finding::Category::AmbiguousOverlap
      ambiguous.sample_request.should eq "/reports/annual/summary"

      finding_for(report, "/health", "HEAD").try(&.category).should eq RouteAudit::Finding::Category::RedundantVerb
      finding_for(report, "/items/:id/raw").try(&.category).should eq RouteAudit::Finding::Category::IgnoredConstraint

      dropped = finding_for(report, "/docs/*page/edit").should_not be_nil
      dropped.category.should eq RouteAudit::Finding::Category::NeverMatches
      dropped.other_path.should eq "/docs/*path"

      report.list_of_findings.size.should eq 8
      report.error_count.should eq 5
      report.warning_count.should eq 3
      report.exit_status.should eq 1
    end

    it "passes a generated app's table and a resources table" do
      router = Router.new
      router.draw :web do
        get "/", HelloController, :index
        resources "pets", HelloController
        resources "owners", HelloController, only: [:index, :show]
      end
      router.draw :static do
        get "/*", HelloController, :index
      end

      report = audit(router)

      report.list_of_findings.should be_empty
      report.exit_status.should eq 0
      report.declared_route_count.should eq 12
    end

    it "finds the route that `resources ... only:` draws in the wrong order" do
      router = Router.new
      router.draw :web do
        resources "pets", HelloController, only: [:show, :new]
      end

      report = audit(router)

      finding_for(report, "/pets/new").try(&.category).should eq RouteAudit::Finding::Category::Shadowed
    end

    it "finds a route that two earlier routes cover only together" do
      router = Router.new
      router.add(route_audit_route(0, "/a/:x"))
      router.add(route_audit_route(1, "/a/:x/*rest"))
      router.add(route_audit_route(2, "/a/*rest"))

      report = audit(router)

      finding_for(report, "/a/*rest").try(&.category).should eq RouteAudit::Finding::Category::Shadowed
    end

    it "reports nothing for a later route on the same path as a constraint block's route, which gets the requests it rejects" do
      router = Router.new
      rejects_all = RouteAuditRejectsAllConstraint.new
      router.draw :web do
        constraint rejects_all do
          get "/dashboard", HelloController, :index
        end
        get "/dashboard", HelloController, :show
      end

      finding_for(audit(router), "/dashboard").should be_nil
    end

    it "reports nothing for header and media-type api_version blocks that draw the same path" do
      router = Router.new
      router.draw :api do
        api_version "v1", strategy: :header, header: "Api-Version" do
          get "/items", HelloController, :index
        end
        api_version "v2", strategy: :header, header: "Api-Version" do
          get "/items", HelloController, :show
        end
        api_version "v1", strategy: :media_type, media_type: "application/vnd.myapp" do
          get "/records/:id", HelloController, :index
        end
        api_version "v2", strategy: :media_type, media_type: "application/vnd.myapp" do
          get "/records/:id", HelloController, :show
        end
      end

      report = audit(router)
      report.has_errors?.should be_false
      finding_for(report, "/items").should be_nil
      finding_for(report, "/records/:id").should be_nil
    end

    it "reports nothing for later header versions on a path that ends in a response extension" do
      router = Router.new
      router.draw :api do
        api_version "v1", strategy: :header, header: "Api-Version" do
          get "/export", HelloController, :index
          get "/export.json", HelloController, :index
          get "/feed(.xml)", HelloController, :index
        end
        api_version "v2", strategy: :header, header: "Api-Version" do
          get "/export", HelloController, :show
          get "/export.json", HelloController, :show
          get "/feed(.xml)", HelloController, :show
        end
      end

      audit(router).list_of_findings.should be_empty
    end

    it "still reports a duplicate on a path that ends in a response extension when an earlier route there has no constraint" do
      router = Router.new
      router.draw :api do
        get "/ledger.json", HelloController, :index
        api_version "v2", strategy: :header, header: "Api-Version" do
          get "/ledger.json", HelloController, :show
        end
      end

      finding = finding_for(audit(router), "/ledger.json").should_not be_nil
      finding.category.should eq RouteAudit::Finding::Category::Duplicate
      finding.error?.should be_true
      finding.controller_action.should eq "HelloController#show"
    end

    it "still reports a duplicate when an earlier route on the same path has no constraint" do
      router = Router.new
      rejects_all = RouteAuditRejectsAllConstraint.new
      router.draw :web do
        constraint rejects_all do
          get "/panel", HelloController, :index
        end
        get "/panel", HelloController, :show
        get "/panel", HelloController, :new
      end

      finding = finding_for(audit(router), "/panel").should_not be_nil
      finding.category.should eq RouteAudit::Finding::Category::Duplicate
      finding.controller_action.should eq "HelloController#new"
    end

    it "says a route behind a constraint block still shadows a later route on another path" do
      router = Router.new
      rejects_all = RouteAuditRejectsAllConstraint.new
      router.draw :web do
        constraint rejects_all do
          get "/boards/:id", HelloController, :show
        end
        get "/boards/new", HelloController, :new
      end

      finding = finding_for(audit(router), "/boards/new").should_not be_nil
      finding.category.should eq RouteAudit::Finding::Category::Shadowed
      finding.explanation.should contain "404"
    end

    it "finds a route behind an earlier rule that accepts every segment its rule does" do
      router = Router.new
      router.add(route_audit_route(0, "/items/:id", {"id" => :alnum}))
      router.add(route_audit_route(1, "/items/:n", {"n" => :numeric}))
      router.add(route_audit_route(2, "/codes/:id", {"id" => :numeric}))
      router.add(route_audit_route(3, "/codes/:word", {"word" => :alpha}))

      report = audit(router)

      shadowed = finding_for(report, "/items/:n").should_not be_nil
      shadowed.category.should eq RouteAudit::Finding::Category::Shadowed
      shadowed.error?.should be_true
      finding_for(report, "/codes/:word").should be_nil
    end

    it "compares custom rules by value, so two with one label are different rules" do
      three_letters = ParamConstraints::Custom.new("code") { |segment| segment.size == 3 }
      four_letters = ParamConstraints::Custom.new("code") { |segment| segment.size == 4 }
      router = Router.new
      router.add(route_audit_route(0, "/x/:a", {"a" => three_letters}))
      router.add(route_audit_route(1, "/x/:b", {"b" => four_letters}))

      report = audit(router)

      # The everyday probe `abc1` passes the second rule and not the first.
      router.match("GET", "/x/abcd").payload.try(&.controller).should eq "R1"
      finding_for(report, "/x/:b").should be_nil
      report.has_errors?.should be_false
    end

    it "warns when it finds no segment a custom rule accepts" do
      never = ParamConstraints::Custom.new("never") { |_| false }
      router = Router.new
      router.add(route_audit_route(0, "/c/:x", {"x" => never}))

      report = audit(router)

      router.match("GET", "/c/a").found?.should be_false
      finding = finding_for(report, "/c/:x").should_not be_nil
      finding.category.should eq RouteAudit::Finding::Category::MayBeShadowed
      finding.other_path.should be_nil
    end

    it "reports a rule that accepts no segment, with or without earlier routes" do
      empty_run = ParamConstraints::CharacterRun.new("empty", 'a', min_length: 0, max_length: 0)
      list_of_cases = [
        {"/e/:x", {"x" => empty_run.as(ParamConstraint)}, "/e/a"},
        {"/o/:x", {"x" => ParamConstraints::OneOf.new("").as(ParamConstraint)}, "/o/"},
        {"/s/:x", {"x" => ParamConstraints::OneOf.new("a/b").as(ParamConstraint)}, "/s/a/b"},
      ]
      list_of_cases.each do |(path, constraints, request)|
        [false, true].each do |with_earlier_route|
          router = Router.new
          router.add(route_audit_route(0, path.sub(":x", "a"))) if with_earlier_route
          router.add(route_audit_route(1, path, constraints))

          report = audit(router)

          router.match("GET", request).payload.try(&.controller).should_not eq "R1"
          finding = finding_for(report, path).should_not be_nil
          finding.category.should eq RouteAudit::Finding::Category::NeverMatches
          finding.error?.should be_true
        end
      end
    end

    it "samples every set of characters that gives a run's answer, past the table's words" do
      a_or_c = ParamConstraints::CharacterRun.new("ac", 'a', 'c', min_length: 2, max_length: 2)
      a_or_b = ParamConstraints::CharacterRun.new("ab", 'a', 'b', min_length: 2, max_length: 2)
      router = Router.new
      router.add(route_audit_route(0, "/x/bb"))
      router.add(route_audit_route(1, "/x/:q", {"q" => a_or_c}))
      router.add(route_audit_route(2, "/x/:p", {"p" => a_or_b}))

      report = audit(router)

      router.match("GET", "/x/ab").payload.try(&.controller).should eq "R2"
      report.has_errors?.should be_false
      finding_for(report, "/x/:p").try(&.category).should eq RouteAudit::Finding::Category::AmbiguousOverlap
    end

    it "reports one dropped expansion as a warning and names the route that replaced it" do
      router = Router.new
      router.add(route_audit_route(0, "/docs(/*page/edit)"))
      router.add(route_audit_route(1, "/other/*path"))
      router.add(route_audit_route(2, "/docs/*path"))

      report = audit(router)

      dropped = finding_for(report, "/docs/*page/edit").should_not be_nil
      dropped.category.should eq RouteAudit::Finding::Category::NeverMatches
      dropped.error?.should be_false
      dropped.other_path.should eq "/docs/*path"
      dropped.relation_to_other.should eq RouteAudit::Finding::Relation::ReplacedBy
    end

    it "warns when a route gets a parameter rule it did not declare" do
      router = Router.new
      router.add(route_audit_route(0, "/items/:id", {"id" => :numeric}))
      router.add(route_audit_route(1, "/items/:id/raw"))

      report = audit(router)

      router.match("GET", "/items/abc/raw").found?.should be_false
      finding_for(report, "/items/:id/raw").try(&.category).should eq RouteAudit::Finding::Category::InheritedConstraint
    end

    it "makes a HEAD route an error when a broader route's companion swallows it" do
      router = Router.new
      router.draw :web do
        get "/a/:id", HelloController, :show
        head "/a/new", HelloController, :new
      end

      finding = finding_for(audit(router), "/a/new", "HEAD").should_not be_nil
      finding.category.should eq RouteAudit::Finding::Category::Shadowed
      finding.error?.should be_true
    end

    it "samples every character a run accepts, not only letters and digits" do
      router = Router.new
      router.add(route_audit_route(0, "/u/:name", {"name" => :alpha}))
      router.add(route_audit_route(1, "/u/:handle", {"handle" => ParamConstraints::CharacterRun.new("handle", 'a'..'z', '@')}))

      router.match("GET", "/u/@seth").payload.try(&.controller).should eq "R1"
      audit(router).has_errors?.should be_false
    end

    it "takes one-of values as words, so a one-of route behind those words is shadowed" do
      router = Router.new
      router.add(route_audit_route(0, "/pets/new"))
      router.add(route_audit_route(1, "/pets/edit"))
      router.add(route_audit_route(2, "/pets/:act", {"act" => ParamConstraints::OneOf.new("new", "edit")}))

      finding_for(audit(router), "/pets/:act").try(&.category).should eq RouteAudit::Finding::Category::Shadowed
    end

    it "keeps looking for a sample past the table's words" do
      router = Router.new
      router.add(route_audit_route(0, "/k/ab"))
      router.add(route_audit_route(1, "/k/ba"))
      router.add(route_audit_route(2, "/k/:v", {"v" => ParamConstraints::CharacterRun.new("ab", 'a', 'b').with_length(2)}))

      router.match("GET", "/k/aa").payload.try(&.controller).should eq "R2"
      audit(router).has_errors?.should be_false
    end

    it "finds a longer sample when every short one is a table word" do
      router = Router.new
      router.add(route_audit_route(0, "/x/y"))
      router.add(route_audit_route(1, "/x/n"))
      router.add(route_audit_route(2, "/x/:flag", {"flag" => ParamConstraints::CharacterRun.new("yn", 'y', 'n')}))
      router.add(route_audit_route(3, "/p/:a", {"a" => ParamConstraints::CharacterRun.new("only_a", 'a')}))
      router.add(route_audit_route(4, "/p/:b", {"b" => ParamConstraints::CharacterRun.new("only_b", 'b')}))
      router.add(route_audit_route(5, "/p/ab"))
      router.add(route_audit_route(6, "/p/:c", {"c" => ParamConstraints::CharacterRun.new("a_or_b", 'a', 'b')}))

      router.match("GET", "/x/yy").payload.try(&.controller).should eq "R2"
      router.match("GET", "/p/ba").payload.try(&.controller).should eq "R6"
      audit(router).has_errors?.should be_false
    end

    it "stays silent about the first route with a custom rule" do
      even = ParamConstraints::Custom.new("even") { |segment| segment.to_i?.try(&.even?) || false }
      router = Router.new
      router.add(route_audit_route(0, "/pages/:number", {"number" => even}))

      audit(router).list_of_findings.should be_empty
    end

    it "writes file paths relative to a given root" do
      router = Router.new
      router.draw :web do
        get "/pets/:id", HelloController, :show
        get "/pets/new", HelloController, :new
      end
      text = String.build { |io| audit(router).print_text(io, relative_to: Dir.current) }

      text.should contain "spec/amber/router/route_audit_spec.cr:"
      text.should_not contain Dir.current
    end

    it "prints a summary and serializes to JSON" do
      router = Router.new
      router.draw :web do
        get "/pets/:id", HelloController, :show
        get "/pets/new", HelloController, :new
      end
      report = audit(router)

      text = String.build { |io| report.print_text(io) }
      text.should contain "shadowed"
      text.should contain "1 error, 0 warnings."
      report.node_count.should be > 0
      report.table_bytes.should be > 0

      parsed = RouteAudit::Report.from_json(report.to_json)
      parsed.list_of_findings.first.category.should eq RouteAudit::Finding::Category::Shadowed
    end

    # Property: over random route tables, every route the audit calls
    # unreachable (an error) answers none of 10,000 requests, and every route
    # it leaves without an error or a may-be-shadowed warning answers at
    # least one. The rules drawn are the four character-run presets, length
    # variants, a run with `@`, the slug preset, a one-of and a custom rule.
    # The requests are every path of up to three segments over twenty-one
    # words chosen to tell those rules apart, random longer ones, and every
    # request shaped like one of the table's routes: each parameter filled
    # with each word, each glob with one word or two. Some routes end in an
    # optional part, which the tree stores as two paths.
    it "agrees with the router on 300 random route tables" do
      list_of_request_words = %w(a b c 7 77 777 zz zzz ZZZ ef z9 q- Z ab @x @ab-c ab-c 7777 efef e9 A9)
      list_of_rules = [
        ParamConstraints::NUMERIC, ParamConstraints::ALPHA, ParamConstraints::ALNUM, ParamConstraints::HEX,
        ParamConstraints::NUMERIC.with_length(2), ParamConstraints::ALNUM.with_length(2, 3),
        ParamConstraints::ALPHA.with_length(3, nil), ParamConstraints::CharacterRun.new("handle", 'a'..'z', '@'),
        ParamConstraints::SLUG, ParamConstraints::OneOf.new("a", "zz", "7"),
        ParamConstraints::Custom.new("short") { |segment| segment.size < 3 },
      ] of ParamConstraint
      list_of_requests = [""]
      frontier = [""]
      3.times do
        frontier = frontier.flat_map { |prefix| list_of_request_words.map { |word| "#{prefix}/#{word}" } }
        list_of_requests.concat(frontier)
      end
      random = Random.new(20261203)
      while list_of_requests.size < 10_000
        list_of_requests << "/" + Array.new(random.rand(4..7)) { list_of_request_words.sample(random) }.join('/')
      end
      list_of_requests[0] = "/"

      300.times do
        router = Router.new
        route_count = random.rand(2..7)
        route_count.times do |index|
          list_of_parts = Array.new(random.rand(0..3)) do
            roll = random.rand(100)
            if roll < 50
              %w(a b c).sample(random)
            elsif roll < 85
              ":#{%w(x y).sample(random)}"
            else
              "*#{%w(g h).sample(random)}"
            end
          end
          constraints = {} of String => ParamConstraint
          list_of_parts.each do |part|
            constraints[part.lchop] = list_of_rules.sample(random) if part.starts_with?(':') && random.rand(100) < 50
          end
          path = "/" + list_of_parts.join('/')
          if list_of_parts.size >= 2 && random.rand(100) < 20
            path = "/" + list_of_parts[0..-2].join('/') + "(/" + list_of_parts.last + ")"
          end
          router.add(route_audit_route(index, path, constraints))
        end

        report = audit(router)
        list_of_unreachable = report.list_of_findings.select(&.error?).map(&.controller_action).to_set
        list_of_unproven = report.list_of_findings.select(&.category.may_be_shadowed?).map(&.controller_action).to_set

        list_of_glob_fillers = list_of_request_words + %w(a 7 zz ZZZ).flat_map { |first| %w(b 77 @x).map { |second| "#{first}/#{second}" } }
        list_of_route_shaped = router.list_of_drawn_routes.flat_map { |route| route_shaped_requests(route.resource, list_of_request_words, list_of_glob_fillers) }
        reached = Set(String).new
        (list_of_requests + list_of_route_shaped).each do |request_path|
          result = router.match("GET", request_path)
          if route = result.payload
            reached << "#{route.controller}#show"
          end
        end

        route_count.times do |index|
          name = "R#{index}#show"
          table = router.list_of_drawn_routes.map { |route| "#{route.controller} #{route.resource} #{route.constraints.transform_values(&.to_s)}" }.join("\n")
          next if list_of_unproven.includes?(name)
          if list_of_unreachable.includes?(name)
            fail "#{name} called unreachable but a request reached it:\n#{table}" if reached.includes?(name)
          else
            fail "#{name} called reachable but no request reached it:\n#{table}" unless reached.includes?(name)
          end
        end
      end
    end
  end
end

module Amber::Router
  describe Router do
    it "keeps the declared verb above the path root" do
      router = Router.new
      router.add(route_audit_route(0, "/../post/items"))
      router.add(route_audit_route(1, "/%2e%2e/post/encoded"))
      router.add(route_audit_route(2, "/.."))
      router.match("GET", "/post/items").payload.try(&.controller).should eq "R0"
      router.match("GET", "/post/encoded").payload.try(&.controller).should eq "R1"
      router.match("GET", "/").payload.try(&.controller).should eq "R2"
      router.match("POST", "/items").found?.should be_false
      router.match("POST", "/encoded").found?.should be_false
    end

    it "compares unreserved escapes before stripping a response extension" do
      router = Router.new
      router.add(route_audit_route(0, "/users/:id"))
      router.add(route_audit_route(1, "/overview"))
      router.add(route_audit_route(2, "/overview%2Emd"))
      {"/users/1.json", "/users/1%2Ejson", "/users/1.%6Ason", "/users/1%2E%6A%73%6F%6E"}.each do |resource|
        router.match("GET", resource)["id"]?.should eq "1"
      end
      {"/overview.md", "/overview%2Emd", "/overview.%6Dd"}.each do |resource|
        router.match("GET", resource).payload.try(&.controller).should eq "R2"
      end
      router.match("GET", "/overview").payload.try(&.controller).should eq "R1"
      router.match("GET", "/users/1%2Fjson")["id"]?.should eq "1%2Fjson"
      router.match("GET", "/users/1%252Ejson")["id"]?.should eq "1%252Ejson"
      router.match("GET", "/users/1%2Ejs%2").found?.should be_false
    end

    it "audits routes drawn with dot segments or unreserved escapes as present in the tree" do
      router = Router.new
      router.add(route_audit_route(0, "/../post/items"))
      router.add(route_audit_route(1, "/users/%7Ejoe(/%61)"))
      router.match("GET", "/post/items").payload.try(&.controller).should eq "R0"
      router.match("GET", "/users/~joe/a").payload.try(&.controller).should eq "R1"
      audit(router).list_of_findings.should be_empty
    end

    it "keeps rejected optional routes out of the drawn route list and priority index" do
      router = Router.new
      router.add(route_audit_route(0, "/kept"))
      kept_priority = router.match("GET", "/kept").priority
      before = router.list_of_drawn_routes.size
      before_insert_count = router.routes.insert_count
      router.drawn_order_of(kept_priority).should eq 0

      expect_raises(ArgumentError, "Invalid percent escape in route path") do
        router.add(route_audit_route(1, "/items(/%)"))
      end
      router.list_of_drawn_routes.size.should eq before
      router.routes.insert_count.should eq before_insert_count
      router.drawn_order_of(kept_priority).should eq 0
      router.match("GET", "/items").found?.should be_false
      router.match("GET", "/kept").payload.try(&.controller).should eq "R0"

      router.add(route_audit_route(2, "/items(/%61)"))
      router.list_of_drawn_routes.size.should eq before + 1
      router.routes.insert_count.should eq before_insert_count + 2
      base_match = router.match("GET", "/items")
      expanded_match = router.match("GET", "/items/a")
      base_match.payload.try(&.controller).should eq "R2"
      expanded_match.payload.try(&.controller).should eq "R2"

      router.add(route_audit_route(3, "/after"))
      after_match = router.match("GET", "/after")
      router.drawn_order_of(kept_priority).should eq 0
      router.drawn_order_of(base_match.priority).should eq 1
      router.drawn_order_of(expanded_match.priority).should eq 1
      router.drawn_order_of(after_match.priority).should eq 2
    end
  end
end
