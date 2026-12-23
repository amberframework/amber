require "../../spec_helper"

private class RouteIntrospection1556Controller < Amber::Controller::Base
  def index
    "ok"
  end

  def create
    "ok"
  end

  def health
    "ok"
  end

  def preflight
    "ok"
  end
end

module Amber
  module Router
    describe Router do
      describe "#add" do
        it "preserves the primary route in routes_hash when companion routes are added" do
          router = Router.new
          handler = ->(_context : HTTP::Server::Context) { }
          primary = Route.new("GET", "/users", handler, :index, :web, Scope.new, "RouteIntrospection1556Controller", {} of String => Amber::Router::ParamConstraint, :users_index)
          companion_head = Route.new("HEAD", "/users", handler, :index, :web, Scope.new, "RouteIntrospection1556Controller")
          companion_options = Route.new("OPTIONS", "/users", handler, :index, :web, Scope.new, "RouteIntrospection1556Controller")

          router.add(primary)
          router.add(companion_head, drawn_as_companion: true)
          router.add(companion_options, drawn_as_companion: true)

          matched = router.match_by_controller_action("routeintrospection1556controller", "index")
          matched.verb.should eq("GET")
          matched.name.should eq(:users_index)
        end

        context "at the boundary: explicit head and options routes drawn as primary routes" do
          it "stores explicit head and options routes while preserving post without companion overwrite" do
            saved_registry = Amber::Schema::RouteRegistry.routes.dup
            begin
              router = Router.new
              router.draw :web do
                post "/items", RouteIntrospection1556Controller, :create, route_name: :items_create
                head "/health", RouteIntrospection1556Controller, :health, route_name: :health_check
                options "/preflight", RouteIntrospection1556Controller, :preflight, route_name: :cors_preflight
              end

              by_path = router.all_routes.index_by(&.path)
              by_path["/items"].verb.should eq("POST")
              by_path["/items"].name.should eq("items_create")
              by_path["/health"].verb.should eq("HEAD")
              by_path["/health"].name.should eq("health_check")
              by_path["/preflight"].verb.should eq("OPTIONS")
              by_path["/preflight"].name.should eq("cors_preflight")
            ensure
              Amber::Schema::RouteRegistry.routes = saved_registry
            end
          end
        end

        context "just past the boundary: companion route added without a primary entry" do
          it "excludes companion-only routes from all_routes and match_by_controller_action" do
            router = Router.new
            handler = ->(_context : HTTP::Server::Context) { }
            companion = Route.new("OPTIONS", "/only-companion", handler, :index, :web, Scope.new, "RouteIntrospection1556Controller")

            router.add(companion, drawn_as_companion: true)

            router.all_routes.should be_empty
            expect_raises(KeyError, %(Missing hash key: "routeintrospection1556controller#index")) do
              router.match_by_controller_action("routeintrospection1556controller", "index")
            end
          end
        end
      end

      describe "#all_routes" do
        it "preserves primary GET verb and route_name when drawn via the DSL" do
          saved_registry = Amber::Schema::RouteRegistry.routes.dup
          begin
            router = Router.new
            router.draw :web do
              get "/users", RouteIntrospection1556Controller, :index, route_name: :users_index
            end

            routes = router.all_routes
            routes.size.should eq(1)
            routes.first.verb.should eq("GET")
            routes.first.name.should eq("users_index")
          ensure
            Amber::Schema::RouteRegistry.routes = saved_registry
          end
        end

        it "returns an empty array when no routes are registered" do
          router = Router.new
          router.all_routes.should be_empty
        end

        it "returns RouteInfo structs for registered routes" do
          router = Router.new
          handler = ->(_context : HTTP::Server::Context) { }

          route = Route.new("GET", "/users", handler, :index, :web, Scope.new, "UserController")
          router.add(route)

          routes = router.all_routes
          routes.size.should eq 1
          routes.first.verb.should eq "GET"
          routes.first.path.should eq "/users"
          routes.first.controller.should eq "UserController"
          routes.first.action.should eq "index"
          routes.first.valve.should eq "web"
        end

        it "includes named routes with their names" do
          router = Router.new
          handler = ->(_context : HTTP::Server::Context) { }

          route = Route.new("GET", "/users", handler, :index, :web, Scope.new, "UserController", {} of String => Amber::Router::ParamConstraint, :users)
          router.add(route)

          routes = router.all_routes
          routes.first.name.should eq "users"
        end

        it "returns routes sorted by path" do
          router = Router.new
          handler = ->(_context : HTTP::Server::Context) { }

          router.add(Route.new("GET", "/zebra", handler, :index, :web, Scope.new, "ZebraController"))
          router.add(Route.new("GET", "/alpha", handler, :index, :web, Scope.new, "AlphaController"))

          routes = router.all_routes
          routes.first.path.should eq "/alpha"
          routes.last.path.should eq "/zebra"
        end

        it "includes constraint information" do
          router = Router.new
          handler = ->(_context : HTTP::Server::Context) { }

          route = Route.new("GET", "/posts/:slug", handler, :show, :web, Scope.new, "PostController", {"slug" => :slug})
          router.add(route)

          routes = router.all_routes
          routes.first.constraints["slug"].should eq "slug"
        end
      end

      describe "#route_table" do
        it "returns a formatted string with headers" do
          router = Router.new
          handler = ->(_context : HTTP::Server::Context) { }

          route = Route.new("GET", "/users", handler, :index, :web, Scope.new, "UserController")
          router.add(route)

          table = router.route_table
          table.should contain("Verb")
          table.should contain("Path")
          table.should contain("Controller#Action")
          table.should contain("Pipe")
          table.should contain("Name")
          table.should contain("/users")
          table.should contain("UserController#index")
        end
      end

      describe "#match_by_name" do
        it "returns nil for unknown route names" do
          router = Router.new
          router.match_by_name(:nonexistent).should be_nil
        end

        it "returns the route for a known name" do
          router = Router.new
          handler = ->(_context : HTTP::Server::Context) { }

          route = Route.new("GET", "/users", handler, :index, :web, Scope.new, "UserController", {} of String => Amber::Router::ParamConstraint, :users)
          router.add(route)

          found = router.match_by_name(:users)
          found.should_not be_nil
          found.not_nil!.action.should eq :index
          found.not_nil!.controller.should eq "UserController"
        end
      end
    end
  end
end

module Amber
  describe Route do
    describe "#name" do
      it "defaults to nil" do
        handler = ->(_context : HTTP::Server::Context) { }
        route = Route.new("GET", "/users", handler)
        route.name.should be_nil
      end

      it "stores a named symbol" do
        handler = ->(_context : HTTP::Server::Context) { }
        route = Route.new("GET", "/users", handler, :index, :web, Router::Scope.new, "UserController", {} of String => Amber::Router::ParamConstraint, :users)
        route.name.should eq :users
      end
    end

    describe "#to_json with name" do
      it "includes name when present" do
        handler = ->(_context : HTTP::Server::Context) { }
        route = Route.new("GET", "/users", handler, :index, :web, Router::Scope.new, "UserController", {} of String => Amber::Router::ParamConstraint, :users)
        json = route.to_json
        parsed = JSON.parse(json)
        parsed["name"].should eq "users"
      end

      it "omits name when nil" do
        handler = ->(_context : HTTP::Server::Context) { }
        route = Route.new("GET", "/users", handler)
        json = route.to_json
        parsed = JSON.parse(json)
        parsed["name"]?.should be_nil
      end
    end
  end
end

module Amber
  describe Server do
    describe ".all_routes" do
      it "delegates to router.all_routes" do
        routes = Amber::Server.all_routes
        routes.should be_a(Array(Router::RouteInfo))
      end
    end
  end
end
