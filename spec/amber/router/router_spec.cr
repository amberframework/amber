require "../../spec_helper"

module Amber
  module Router
    # Accepts only project 7, read through request.params, which resolves the
    # route parameters of the request matched route.
    class ProjectSevenConstraint
      include Constraint

      def matches?(request : HTTP::Request) : Bool
        request.params["project_id"]? == "7"
      end
    end

    # Rejects the first request it is asked about and accepts every later
    # call.
    class RejectsOnceConstraint
      include Constraint

      getter calls = 0

      def matches?(request : HTTP::Request) : Bool
        @calls += 1
        @calls > 1
      end
    end

    describe Router do
      describe "#recognizes_method?" do
        it "knows built-in methods before routes are drawn" do
          Router.new.recognizes_method?("GET").should be_true
        end

        context "at the boundary: one uppercase letter" do
          it "recognizes a registered method only after its route is added" do
            router = Router.new
            router.recognizes_method?("Z").should be_false
            router.add(Amber::Route.new("z", "/extension", ->(_context : HTTP::Server::Context) { }))
            router.recognizes_method?("Z").should be_true
            Router.new.recognizes_method?("Z").should be_false
          end
        end

        context "just past the boundary: absent or unknown methods" do
          it "rejects empty, unregistered and differently cased verbs" do
            router = Router.new
            ["", "Z", "get", "["].each do |method|
              router.recognizes_method?(method).should be_false
            end
          end
        end
      end

      describe "#resources" do
        it "defines all resources" do
          router = Router.new

          router.draw :web do
            resources "hello", HelloController
          end

          router.match("GET", "/hello").path.should eq "get/hello"
          router.match("HEAD", "/hello").path.should eq "head/hello"
          router.match("OPTIONS", "/hello").path.should eq "options/hello"
          router.match("GET", "/hello/2").path.should eq "get/hello/:id"
          router.match("HEAD", "/hello/2").path.should eq "head/hello/:id"
          router.match("OPTIONS", "/hello/2").path.should eq "options/hello/:id"
          router.match("GET", "/hello/new").path.should eq "get/hello/new"
          router.match("HEAD", "/hello/new").path.should eq "head/hello/new"
          router.match("OPTIONS", "/hello/new").path.should eq "options/hello/new"
          router.match("GET", "/hello/2/edit").path.should eq "get/hello/:id/edit"
          router.match("HEAD", "/hello/2/edit").path.should eq "head/hello/:id/edit"
          router.match("OPTIONS", "/hello/2/edit").path.should eq "options/hello/:id/edit"
          router.match("OPTIONS", "/hello/1").path.should eq "options/hello/:id"
          router.match("PUT", "/hello/1").path.should eq "put/hello/:id"
          router.match("PATCH", "/hello/1").path.should eq "patch/hello/:id"
          router.match("DELETE", "/hello/1").path.should eq "delete/hello/:id"
          router.match("POST", "/hello").path.should eq "post/hello"
          router.match(:GET, "/hello").path.should eq "get/hello"
          router.match(:get, "/hello").path.should eq "get/hello"
        end

        context "with a block of routes (#1321)" do
          it "draws the block's routes under the resource's path inside a scoped routes block" do
            router = Router.new
            router.draw :web, "/admin" do
              resources "/users", HelloController, except: [:index, :new, :create, :edit, :destroy] do
                post "/login", HelloController, :world
                post "/sign-up", HelloController, :create
              end
            end

            router.match("POST", "/admin/users/login").found?.should be_true
            router.match("POST", "/admin/users/login").path.should eq "post/admin/users/login"
            router.match("POST", "/admin/users/sign-up").path.should eq "post/admin/users/sign-up"
            router.match("GET", "/admin/users/5").found?.should be_true
            router.match("POST", "/admin/login").found?.should be_false
            router.match("POST", "/admin/sign-up").found?.should be_false
          end

          context "at the boundary: a GET in the block on a path :show would take" do
            it "answers the block's route, drawn before the resource's own routes" do
              router = Router.new
              router.draw :web do
                resources "users", HelloController do
                  get "/profile", HelloController, :say_hello
                end
              end

              router.match("GET", "/users/profile").path.should eq "get/users/profile"
              router.match("HEAD", "/users/profile").path.should eq "head/users/profile"
              router.match("GET", "/users/7").path.should eq "get/users/:id"
              router.match("GET", "/users/new").path.should eq "get/users/new"
              router.match("GET", "/users").path.should eq "get/users"
            end
          end

          context "just past the boundary: an empty block, and routes after the block" do
            it "draws only the resource's routes and leaves later routes unscoped" do
              router = Router.new
              router.draw :web, "/admin" do
                resources "users", HelloController, only: [:index, :show] do
                end
                get "/after", HelloController, :world
              end

              router.match("GET", "/admin/users").path.should eq "get/admin/users"
              router.match("GET", "/admin/users/3").path.should eq "get/admin/users/:id"
              router.match("GET", "/admin/after").path.should eq "get/admin/after"
              router.match("GET", "/admin/users/after").path.should eq "get/admin/users/:id"
              router.match("POST", "/admin/users").found?.should be_false
            end
          end

          it "reaches a namespace's POST routes on the resource's path whichever is drawn first" do
            [true, false].each do |namespace_first|
              router = Router.new
              router.draw :web, "/admin" do
                if namespace_first
                  namespace "/users" do
                    post "/logout", HelloController, :world
                  end
                end
                resources "/users", HelloController
                unless namespace_first
                  namespace "/users" do
                    post "/logout", HelloController, :world
                  end
                end
              end

              router.match("POST", "/admin/users/logout").path.should eq("post/admin/users/logout"), "namespace first: #{namespace_first}"
              router.match("POST", "/admin/users").found?.should be_true
            end
          end
        end

        context "when specifying constraints" do
          it "uses constraints for defining crud routes" do
            router = Router.new
            router.draw :web do
              resources "/orders", HelloController, constraints: {"id" => Amber::Router::ParamConstraints::NUMERIC.with_length(3)}
            end

            # unchanged
            router.match("POST", "/orders").found?.should be_true
            router.match("GET", "/orders").found?.should be_true

            # would have matched without the parameter rule
            router.match("GET", "/orders/abc").found?.should be_false
            router.match("GET", "/orders/def/edit").found?.should be_false
            router.match("PUT", "/orders/3ghifds").found?.should be_false
            router.match("PATCH", "/orders/3ghifds").found?.should be_false
            router.match("DELETE", "/orders/abb").found?.should be_false

            # will match due to constraints
            router.match("GET", "/orders/554").found?.should be_true
            router.match("GET", "/orders/511/edit").found?.should be_true
            router.match("PUT", "/orders/511").found?.should be_true
            router.match("PATCH", "/orders/511").found?.should be_true
            router.match("DELETE", "/orders/511").found?.should be_true
          end
        end

        context "when specifying actions" do
          it "defines only specified resources" do
            router = Router.new

            router.draw :web do
              resources "hello", HelloController, only: [:index, :update]
            end

            router.match("GET", "/hello").path.should eq "get/hello"
            router.match("GET", "/hello/2").found?.should be_false
            router.match("GET", "/hello/new").found?.should be_false
            router.match("GET", "/hello/2/edit").found?.should be_false
            router.match("PUT", "/hello/1").path.should eq "put/hello/:id"
            router.match("PATCH", "/hello/1").path.should eq "patch/hello/:id"
            router.match("DELETE", "/hello/1").found?.should be_false
          end

          it "defines resources excluding from list" do
            router = Router.new

            router.draw :web do
              resources "hello", HelloController, except: [:index, :update]
            end

            router.match("GET", "/hello").found?.should be_false
            router.match("GET", "/hello/2").path.should eq "get/hello/:id"
            router.match("GET", "/hello/new").path.should eq "get/hello/new"
            router.match("GET", "/hello/2/edit").path.should eq "get/hello/:id/edit"
            router.match("PUT", "/hello/1").found?.should be_false
            router.match("PATCH", "/hello/1").found?.should be_false
            router.match("DELETE", "/hello/1").path.should eq "delete/hello/:id"
          end
        end
      end

      describe "#route_defined?" do
        it "returns false when route is not drawn" do
          router = Router.new
          request = HTTP::Request.new("GET", "/products/world")

          router.route_defined?(request).should be_false
        end

        it "returns true when route exists" do
          router = Router.new
          request = HTTP::Request.new("GET", "/hello/world")

          handler = ->(context : HTTP::Server::Context) {
            context.content = "hey world"
          }

          route = Route.new("GET", "/hello/world", handler)
          router.add(route)

          router.route_defined?(request).should be_true
        end
      end

      describe "#draw" do
        it "registers a route" do
          router = Router.new
          request = HTTP::Request.new("GET", "/checkout/elias")

          router.draw :web do
            get "/checkout/:name", HelloController, :world
          end

          route = router.match_by_request(request)
          route.found?.should be_true
          route.path.should eq "get/checkout/:name"
        end

        it "registers routes with constraints as Hash" do
          router = Router.new
          router.draw :web do
            get "/checkout/:cart", HelloController, :world, {"cart" => Amber::Router::ParamConstraints::NUMERIC.with_length(3)}
          end

          request = HTTP::Request.new("GET", "/checkout/hello")
          route = router.match_by_request(request)
          route.found?.should be_false

          # A rule judges the whole segment: three digits inside it are not enough.
          request = HTTP::Request.new("GET", "/checkout/he110")
          route = router.match_by_request(request)
          route.found?.should be_false

          request = HTTP::Request.new("GET", "/checkout/110")
          route = router.match_by_request(request)
          route.found?.should be_true
        end
      end

      describe "#match with a response extension in the path" do
        handler = ->(_context : HTTP::Server::Context) { }

        it "routes a path to the route that declares its extension, ahead of a catch-all" do
          router = Router.new
          router.add Route.new("GET", "/projects/:project_id/insights/overview.md", handler, :overview, :web, Scope.new, "InsightsController")
          router.add Route.new("GET", "/*", handler, :static, :web, Scope.new, "StaticController")

          route = router.match_by_request(HTTP::Request.new("GET", "/projects/7/insights/overview.md"))
          route.found?.should be_true
          route.payload.not_nil!.action.should eq :overview
          route.params["project_id"].should eq "7"
        end

        it "routes a declared extension route ahead of the same path without the extension" do
          router = Router.new
          router.add Route.new("GET", "/overview", handler, :overview_html, :web, Scope.new, "InsightsController")
          router.add Route.new("GET", "/overview.md", handler, :overview_md, :web, Scope.new, "InsightsController")

          router.match_by_request(HTTP::Request.new("GET", "/overview.md")).payload.not_nil!.action.should eq :overview_md
          router.match_by_request(HTTP::Request.new("GET", "/overview")).payload.not_nil!.action.should eq :overview_html
        end

        it "still strips the extension to match a parameterized route" do
          router = Router.new
          router.add Route.new("GET", "/users/:id", handler, :show, :web, Scope.new, "UsersController")

          route = router.match_by_request(HTTP::Request.new("GET", "/users/1.json"))
          route.found?.should be_true
          route.params["id"].should eq "1"
        end

        it "still strips the extension before a catch-all when no route declares it" do
          router = Router.new
          router.add Route.new("GET", "/report", handler, :report, :web, Scope.new, "ReportsController")
          router.add Route.new("GET", "/*", handler, :static, :web, Scope.new, "StaticController")

          router.match_by_request(HTTP::Request.new("GET", "/report.md")).payload.not_nil!.action.should eq :report
        end

        it "falls back to the full path when the stripped path matches nothing" do
          router = Router.new
          router.add Route.new("GET", "/files/:name", handler, :download, :web, Scope.new, "FilesController", {"name" => Amber::Router::ParamConstraints::Custom.new("json_file", &.ends_with?(".json"))})

          router.match_by_request(HTTP::Request.new("GET", "/files/report")).found?.should be_false
          route = router.match_by_request(HTTP::Request.new("GET", "/files/report.json"))
          route.found?.should be_true
          route.params["name"].should eq "report.json"
        end

        it "routes a path to a route whose optional part spells the extension" do
          router = Router.new
          router.add Route.new("GET", "/guides/setup(.md)", handler, :setup, :web, Scope.new, "GuidesController")
          router.add Route.new("GET", "/*", handler, :static, :web, Scope.new, "StaticController")

          router.match_by_request(HTTP::Request.new("GET", "/guides/setup.md")).payload.not_nil!.action.should eq :setup
          router.match_by_request(HTTP::Request.new("GET", "/guides/setup")).payload.not_nil!.action.should eq :setup
        end

        it "treats a variable segment that ends in the extension as a parameter" do
          router = Router.new
          router.add Route.new("GET", "/pages/:slug.md", handler, :page, :web, Scope.new, "PagesController")
          router.add Route.new("GET", "/pages/:id", handler, :show, :web, Scope.new, "PagesController")

          route = router.match_by_request(HTTP::Request.new("GET", "/pages/intro.md"))
          route.payload.not_nil!.action.should eq :page
          route.params["slug.md"].should eq "intro"
        end

        it "routes to a declared extension that only an optional part leaves at the end" do
          router = Router.new
          router.add Route.new("GET", "/overview", handler, :overview_html, :web, Scope.new, "InsightsController")
          router.add Route.new("GET", "/overview.md(/:version)", handler, :overview_md, :web, Scope.new, "InsightsController")

          router.match_by_request(HTTP::Request.new("GET", "/overview.md")).payload.not_nil!.action.should eq :overview_md
          router.match_by_request(HTTP::Request.new("GET", "/overview.md/v2")).payload.not_nil!.action.should eq :overview_md
        end

        it "lets a request constraint read the candidate route parameters" do
          router = Router.new
          router.add Route.new("GET", "/projects/:project_id/overview", handler, :overview_html, :web, Scope.new, "InsightsController")
          project_seven = Route.new("GET", "/projects/:project_id/overview.md", handler, :overview_md, :web, Scope.new, "InsightsController")
          project_seven.request_constraint = ProjectSevenConstraint.new
          router.add project_seven

          seven = HTTP::Request.new("GET", "/projects/7/overview.md")
          router.match_by_request(seven).payload.not_nil!.action.should eq :overview_md
          eight = HTTP::Request.new("GET", "/projects/8/overview.md")
          router.match_by_request(eight).payload.not_nil!.action.should eq :overview_html
        end

        it "answers not found when a declared extension route rejects and nothing else matches" do
          router = Router.new
          rejects_once = RejectsOnceConstraint.new
          notes = Route.new("GET", "/notes.md", handler, :notes, :web, Scope.new, "NotesController")
          notes.request_constraint = rejects_once
          router.add notes

          router.match_by_request(HTTP::Request.new("GET", "/notes.md")).found?.should be_false
          rejects_once.calls.should eq 1
        end

        it "answers not found when an optional extension route rejects, rather than matching its other expansion" do
          router = Router.new
          rejects_once = RejectsOnceConstraint.new
          notes = Route.new("GET", "/notes(.md)", handler, :notes, :web, Scope.new, "NotesController")
          notes.request_constraint = rejects_once
          router.add notes

          router.match_by_request(HTTP::Request.new("GET", "/notes.md")).found?.should be_false
          rejects_once.calls.should eq 1
        end

        it "skips a declared extension route whose request constraint rejects the request" do
          router = Router.new
          router.add Route.new("GET", "/overview", handler, :overview_html, :web, Scope.new, "InsightsController")
          docs_only = Route.new("GET", "/overview.md", handler, :overview_md, :web, Scope.new, "InsightsController")
          docs_only.request_constraint = Constraints::Host.new("docs.example.com")
          router.add docs_only

          app_request = HTTP::Request.new("GET", "/overview.md", HTTP::Headers{"Host" => "app.example.com"})
          router.match_by_request(app_request).payload.not_nil!.action.should eq :overview_html

          docs_request = HTTP::Request.new("GET", "/overview.md", HTTP::Headers{"Host" => "docs.example.com"})
          router.match_by_request(docs_request).payload.not_nil!.action.should eq :overview_md
        end
      end

      describe "#add" do
        it "register a GET route" do
          router = Router.new
          handler = ->(context : HTTP::Server::Context) {
            context.content = "hey world"
          }

          route = Route.new("GET", "/some/joe", handler)
          router.add(route)
        end

        it "correctly passes constraints from Route as Hash" do
          router = Router.new
          handler = ->(context : HTTP::Server::Context) {
            context.content = "hey world"
          }

          route = Route.new("GET", "/posts/:slug", handler, :index, :web, Scope.new, "PostsController", {"slug" => Amber::Router::ParamConstraints::Custom.new("numbered_slug") { |segment| segment.size > 3 && segment[0, 2].each_char.all?(&.ascii_number?) && segment[2] == '-' }})
          router.add(route)

          request = HTTP::Request.new("GET", "/posts/hello")
          route = router.match_by_request(request)
          route.found?.should be_false

          request = HTTP::Request.new("GET", "/posts/55-hello")
          route = router.match_by_request(request)
          route.found?.should be_true
          route.path.should eq "get/posts/:slug"
        end
      end

      describe "#match_by_controller_action" do
        handler = ->(_context : HTTP::Server::Context) { }
        router = Router.new
        route_a = Route.new("GET", "/fake", handler, :index, :web, Scope.new, "FakeController")
        route_b = Route.new("GET", "/fake/new", handler, :new, :web, Scope.new, "FakeController")
        route_c = Route.new("GET", "/fake/:id", handler, :show, :web, Scope.new, "FakeController")
        route_d = Route.new("GET", "/another/:id", handler, :another, :web, Scope.new, "FakeController")

        router.add route_a
        router.add route_b
        router.add route_c
        router.add route_d

        it "matches route by controller and action" do
          router.match_by_controller_action(:fakecontroller, :index).should eq route_a
        end

        it "matches controller new action" do
          router.match_by_controller_action(:fakecontroller, :new).should eq route_b
        end

        it "matches controller show action" do
          router.match_by_controller_action(:fakecontroller, :show).should eq route_c
        end

        it "matches controller another action" do
          router.match_by_controller_action(:fakecontroller, :another).should eq route_d
        end
      end
    end
  end
end

describe "RFC 3986 dot segments in the routing pipeline" do
  context "at the boundary: dots inside a segment" do
    it "routes embedded dots and answers 404 for every whole dot segment" do
      Amber::Server.router.draw :web do
        get "/admin", HelloController, :index
        get "/v1.2/notes", HelloController, :show
        get "/..notes", HelloController, :show
      end
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build :web { }
      pipeline.prepare_pipelines

      first = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/admin"))
      first.status_code.should eq 200_u16
      first.body.should eq "Index"
      {"/./admin", "/a/../admin", "/%2e/admin", "/%2E%2E/admin", "/.%2e/admin", "/admin/.", "/admin/.."}.each do |path|
        response = create_request_and_return_io(pipeline, HTTP::Request.new("GET", path))
        response.status_code.should eq(404_u16), path
      end
      {"/v1.2/notes", "/..notes"}.each do |path|
        response = create_request_and_return_io(pipeline, HTTP::Request.new("GET", path))
        response.status_code.should eq(200_u16), path
        response.body.should eq "Show"
      end
      last = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/admin"))
      last.status_code.should eq 200_u16
      last.body.should eq "Index"
    end
  end
end

# Sends *method* on the wire, through the processor of a server whose pipeline
# holds no route, and returns the status line.
private def status_line_for_method(method : String) : String
  server = Amber::HTTP2::DualProtocolServer.new(Amber::Pipe::Pipeline.new, Amber::Configuration::HTTP2Config.new)
  output = IO::Memory.new
  server.@processor.process(IO::Memory.new("#{method} /method-spelling HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"), output)
  output.to_s.lines.first
end

describe "Method spelling (RFC 9110 section 9.1)" do
  context "at the boundary: the first and last uppercase letters" do
    {"A", "Z", "AZ"}.each do |method|
      it "lets #{method} reach route lookup" do
        Amber::Router::Router.new.names_a_routable_method?(method).should be_true
      end
    end
  end

  context "just past the boundary: no letters, a neighboring byte or a lowercase letter" do
    {"", "@", "[", "A@", "Z[", "a", "z", "Az"}.each do |method|
      it "keeps #{method.inspect} out of route lookup" do
        Amber::Router::Router.new.names_a_routable_method?(method).should be_false
      end
    end
  end

  context "on the wire, in words that no route uses" do
    {"AZ", "ZA", "a", "z", "get"}.each do |method|
      it "answers the unsupported token #{method} with 501" do
        status_line_for_method(method).should eq "HTTP/1.1 501 Not Implemented"
      end
    end

    {"", "@", "["}.each do |method|
      it "answers #{method.inspect}, which is not a token, with 400" do
        status_line_for_method(method).should eq "HTTP/1.1 400 Bad Request"
      end
    end
  end
end
