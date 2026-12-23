require "../../spec_helper"

private class ScopeSnapshotAdminController < Amber::Controller::Base
  def show
    "scope=#{route_scope}"
  end

  def nested
    "scope=#{route_scope}"
  end

  def redirect_to_show
    redirect_to(ScopeSnapshotAdminController, :show, params: {"id" => "5"})
  end
end

private class ScopeSnapshotPetsController < Amber::Controller::Base
  def index
    "ok"
  end

  def show
    "ok"
  end
end

module Amber::Router
  private def self.draw_with_schema_router(router : Router, valve : Symbol, &)
    with Amber::DSL::SchemaRouter.new(router, valve, router.scope) yield
  end

  describe "Namespaced route Scope snapshots" do
    it "snapshots Scope inside Route.new so later pops do not mutate route.scope or route.trail" do
      scope = Scope.new
      scope.push("/admin")
      handler = ->(_context : HTTP::Server::Context) { }
      route = Route.new("GET", "/users/:id", handler, :show, :web, scope, "ScopeSnapshotAdminController")
      scope.pop

      route.scope.to_s.should eq("/admin")
      route.trail.should eq("get/admin/users/:id")
    end

    it "produces zero bogus never_matches warnings in RouteAudit for namespaced and nested routes" do
      router = Router.new
      router.draw :web do
        namespace "/admin" do
          get "/users/:id", ScopeSnapshotAdminController, :show, route_name: :scope_snap_audit_user
        end

        namespace "/api" do
          namespace "/v1" do
            get "/pets", ScopeSnapshotPetsController, :index
          end
        end

        api_version "v2", strategy: :url, prefix: "/api" do
          get "/pets", ScopeSnapshotPetsController, :show
        end
      end

      report = RouteAudit::AuditRouteTable.new(router).perform
      report.warning_count.should eq(0)
      report.error_count.should eq(0)
      report.list_of_findings.should be_empty
    end

    it "reports full prefixed paths in RouteAudit findings inside a namespace" do
      router = Router.new
      router.draw :web do
        namespace "/admin" do
          get "/pets/:id", ScopeSnapshotPetsController, :show, {"id" => :numeric}
          get "/pets/:id/raw", ScopeSnapshotPetsController, :index, {"id" => :uuid}
        end
      end

      report = RouteAudit::AuditRouteTable.new(router).perform
      report.list_of_findings.any? { |finding| finding.category == RouteAudit::Finding::Category::NeverMatches }.should be_false
      mismatch = report.list_of_findings.find { |finding| finding.category == RouteAudit::Finding::Category::IgnoredConstraint }
      mismatch.should_not be_nil
      if finding = mismatch
        finding.path.should eq("/admin/pets/:id/raw")
      end
    end

    it "preserves namespace prefixes in all_routes, draw(valve, namespace), and nested namespaces" do
      router = Router.new
      router.draw :web do
        namespace "/admin" do
          get "/users/:id", ScopeSnapshotAdminController, :show
        end
      end
      router.draw :api, "/v2" do
        get "/pets", ScopeSnapshotPetsController, :index
      end

      list_of_routes = router.all_routes
      admin_route = list_of_routes.find { |info| info.controller == "ScopeSnapshotAdminController" }
      v2_route = list_of_routes.find { |info| info.controller == "ScopeSnapshotPetsController" }

      admin_route.should_not be_nil
      if info = admin_route
        info.path.should eq("/admin/users/:id")
        info.scope.should eq("/admin")
      end

      v2_route.should_not be_nil
      if info = v2_route
        info.path.should eq("/v2/pets")
        info.scope.should eq("/v2")
      end
    end

    it "preserves namespace prefixes in NamedRoutes.path, redirect_to, and controller route_scope" do
      Amber::Server.configure do
        pipeline :scope_snap_web do
        end

        routes :scope_snap_web do
          namespace "/scope_snap_admin" do
            get "/users/:id", ScopeSnapshotAdminController, :show, route_name: :scope_snap_admin_user
            get "/go", ScopeSnapshotAdminController, :redirect_to_show
          end

          namespace "/scope_snap_api" do
            namespace "/v1" do
              get "/nested", ScopeSnapshotAdminController, :nested
            end
          end
        end
      end
      Amber::Server.handler.prepare_pipelines

      NamedRoutes.path(:scope_snap_admin_user, id: "5").should eq("/scope_snap_admin/users/5")

      io_show = IO::Memory.new
      res_show = HTTP::Server::Response.new(io_show)
      Amber::Server.handler.call(HTTP::Server::Context.new(HTTP::Request.new("GET", "/scope_snap_admin/users/5"), res_show))
      res_show.close
      io_show.rewind
      HTTP::Client::Response.from_io(io_show).body.should eq("scope=/scope_snap_admin")

      io_nested = IO::Memory.new
      res_nested = HTTP::Server::Response.new(io_nested)
      Amber::Server.handler.call(HTTP::Server::Context.new(HTTP::Request.new("GET", "/scope_snap_api/v1/nested"), res_nested))
      res_nested.close
      io_nested.rewind
      HTTP::Client::Response.from_io(io_nested).body.should eq("scope=/scope_snap_api/v1")

      io_redirect = IO::Memory.new
      res_redirect = HTTP::Server::Response.new(io_redirect)
      Amber::Server.handler.call(HTTP::Server::Context.new(HTTP::Request.new("GET", "/scope_snap_admin/go"), res_redirect))
      res_redirect.close
      io_redirect.rewind
      redirect_response = HTTP::Client::Response.from_io(io_redirect)
      redirect_response.status_code.should eq(302)
      redirect_response.headers["Location"]?.should eq("/scope_snap_admin/users/5")
    end

    it "records prefixed paths in Amber::Schema::RouteRegistry for both DSL::Router and DSL::SchemaRouter" do
      saved_routes = Amber::Schema::RouteRegistry.all.dup
      begin
        Amber::Schema::RouteRegistry.clear
        router = Router.new
        router.draw :api do
          namespace "/api/v1" do
            get "/pets", ScopeSnapshotPetsController, :index
          end
        end

        schema_router = Router.new
        draw_with_schema_router(schema_router, :api) do
          namespace "/api/v2" do
            get "/pets/:id", ScopeSnapshotPetsController, :show
          end
        end

        list_of_paths = Amber::Schema::RouteRegistry.all.map(&.[:path])
        list_of_paths.should contain("/api/v1/pets")
        list_of_paths.should contain("/api/v2/pets/:id")
      ensure
        Amber::Schema::RouteRegistry.clear
        saved_routes.each { |entry| Amber::Schema::RouteRegistry.add_route(entry) }
      end
    end

    it "draws a resources block under the resource's path in DSL::SchemaRouter too (#1321)" do
      router = Router.new
      draw_with_schema_router(router, :web) do
        resources "/users", HelloController, only: [:show] do
          get "/profile", HelloController, :say_hello
        end
      end

      router.match("GET", "/users/profile").path.should eq "get/users/profile"
      router.match("GET", "/users/9").found?.should be_true
      router.match("GET", "/profile").found?.should be_false
    end

    describe "#draw" do
      it "draws routes under a namespace and retains the prefixed scope" do
        router = Router.new
        router.draw :web, "/admin" do
          get "/users/:id", ScopeSnapshotAdminController, :show
        end

        matched = router.match("GET", "/admin/users/42")
        matched.found?.should be_true
        if route = matched.payload?
          route.scope.to_s.should eq("/admin")
        end
      end

      context "at the boundary: draw(valve, namespace) exits normally" do
        it "preserves the namespace snapshot on drawn routes and pops router.scope" do
          router = Router.new
          router.draw :api, "/v2" do
            get "/pets", ScopeSnapshotPetsController, :index
          end

          router.scope.to_s.should eq("")
          v2_route = router.all_routes.find { |info| info.controller == "ScopeSnapshotPetsController" }
          v2_route.should_not be_nil
          if info = v2_route
            info.path.should eq("/v2/pets")
            info.scope.should eq("/v2")
          end
        end
      end

      context "just past the boundary: block raises inside draw or namespace" do
        it "restores router.scope via ensure so subsequent routes stay unprefixed" do
          router = Router.new
          expect_raises(Amber::Router::ParamConstraints::UnknownPresetError, "Unknown route parameter constraint :no_such_preset. Known presets: :numeric, :uuid, :slug, :alpha, :alnum, :hex") do
            router.draw :web do
              namespace "/broken" do
                get "/items/:id", ScopeSnapshotPetsController, :show, {"id" => :no_such_preset}
              end
            end
          end

          router.scope.to_s.should eq("")

          expect_raises(Amber::Router::ParamConstraints::UnknownPresetError, "Unknown route parameter constraint :no_such_preset. Known presets: :numeric, :uuid, :slug, :alpha, :alnum, :hex") do
            router.draw :web, "/broken_draw" do
              get "/items/:id", ScopeSnapshotPetsController, :show, {"id" => :no_such_preset}
            end
          end

          router.scope.to_s.should eq("")
          router.draw :web do
            get "/clean", ScopeSnapshotPetsController, :index
          end
          clean_route = router.all_routes.find { |info| info.path == "/clean" }
          clean_route.should_not be_nil
        end
      end
    end
  end
end
