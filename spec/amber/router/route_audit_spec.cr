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

    it "chooses a constrained route before its constraint is checked, with no fallback" do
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

    it "says a route behind a constraint block still shadows a later one" do
      router = Router.new
      rejects_all = RouteAuditRejectsAllConstraint.new
      router.draw :web do
        constraint rejects_all do
          get "/dashboard", HelloController, :index
        end
        get "/dashboard", HelloController, :show
      end

      finding = finding_for(audit(router), "/dashboard").should_not be_nil
      finding.category.should eq RouteAudit::Finding::Category::Duplicate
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

      router.match("GET", "/x/abcd").payload.try(&.controller).should eq "R1"
      finding = finding_for(report, "/x/:b").should_not be_nil
      finding.category.should eq RouteAudit::Finding::Category::MayBeShadowed
      report.has_errors?.should be_false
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
      dropped.relation_to_other.should eq "replaced by"
    end

    it "warns when a route gets a parameter rule it did not declare" do
      router = Router.new
      router.add(route_audit_route(0, "/items/:id", {"id" => :numeric}))
      router.add(route_audit_route(1, "/items/:id/raw"))

      report = audit(router)

      router.match("GET", "/items/abc/raw").found?.should be_false
      finding_for(report, "/items/:id/raw").try(&.category).should eq RouteAudit::Finding::Category::InheritedConstraint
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
    # least one. The requests are every path of up to four segments over
    # eight words, plus random longer ones. The words cover each class of
    # segment the four character-run presets tell apart: the table's words
    # (a, b, c), 7 (numeric, hex, alnum), zz (alpha, alnum), ef (alpha, hex,
    # alnum), z9 (alnum only) and q- (none). Some routes end in an optional
    # part, which the tree stores as two paths.
    it "agrees with the router on 300 random route tables" do
      list_of_request_words = %w(a b c 7 zz ef z9 q-)
      list_of_rules = [ParamConstraints::NUMERIC, ParamConstraints::ALPHA, ParamConstraints::ALNUM, ParamConstraints::HEX] of ParamConstraint
      list_of_requests = [""]
      frontier = [""]
      4.times do
        frontier = frontier.flat_map { |prefix| list_of_request_words.map { |word| "#{prefix}/#{word}" } }
        list_of_requests.concat(frontier)
      end
      random = Random.new(20261203)
      while list_of_requests.size < 10_000
        list_of_requests << "/" + Array.new(random.rand(5..8)) { list_of_request_words.sample(random) }.join('/')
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
        list_of_unproven = report.list_of_findings.select(&.category.may_be_shadowed?).map(&.controller_action)
        fail "the audit could not decide a table of preset rules: #{list_of_unproven}\n#{router.list_of_drawn_routes.map { |route| "#{route.controller} #{route.resource} #{route.constraints.transform_values(&.to_s)}" }.join("\n")}" unless list_of_unproven.empty?

        reached = Set(String).new
        list_of_requests.each do |request_path|
          result = router.match("GET", request_path)
          if route = result.payload
            reached << "#{route.controller}#show"
          end
        end

        route_count.times do |index|
          name = "R#{index}#show"
          table = router.list_of_drawn_routes.map { |route| "#{route.controller} #{route.resource} #{route.constraints.transform_values(&.to_s)}" }.join("\n")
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
