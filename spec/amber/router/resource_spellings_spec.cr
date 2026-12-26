require "../../spec_helper"

# Every spelling of a resource's name draws the same routes (#2252). The guide's
# two statements about `resources` are pinned here too.

module Amber::Router
  private def self.draw_with_schema_router(router : Router, valve : Symbol, &)
    with Amber::DSL::SchemaRouter.new(router, valve, router.scope) yield
  end

  # "VERB /path" of every route the block draws, in drawn order.
  private def self.list_of_routes_drawn(&) : Array(String)
    saved_routes = Amber::Schema::RouteRegistry.all.dup
    begin
      Amber::Schema::RouteRegistry.clear
      yield
      Amber::Schema::RouteRegistry.all.map { |route| "#{route[:verb]} #{route[:path]}" }
    ensure
      Amber::Schema::RouteRegistry.clear
      saved_routes.each { |route| Amber::Schema::RouteRegistry.add_route(route) }
    end
  end

  # The routes `resources` draws for the seven actions when its index is at
  # *index* and everything else is below *base*.
  private def self.list_of_standard_routes(index : String, base : String) : Array(String)
    member = "#{base}/:id"
    [
      "GET #{index}", "HEAD #{index}", "OPTIONS #{index}",
      "GET #{base}/new", "HEAD #{base}/new", "OPTIONS #{base}/new",
      "POST #{index}", "OPTIONS #{index}",
      "GET #{member}", "HEAD #{member}", "OPTIONS #{member}",
      "GET #{member}/edit", "HEAD #{member}/edit", "OPTIONS #{member}/edit",
      "PUT #{member}", "OPTIONS #{member}", "PATCH #{member}",
      "DELETE #{member}", "OPTIONS #{member}",
    ]
  end

  # The two routes of the examples' block, which are drawn first.
  private def self.list_of_block_routes(base : String) : Array(String)
    ["POST #{base}/login", "OPTIONS #{base}/login",
     "GET #{base}/profile", "HEAD #{base}/profile", "OPTIONS #{base}/profile"]
  end

  # Examples for one spelling: both route DSLs, standard and block, with and
  # without a namespace.
  private macro it_draws(spelling, index, base)
    {% for drawer in ["DSL::Router", "DSL::SchemaRouter"] %}
      {% for namespace in ["", "/admin"] %}
        it "draws #{ {{spelling.stringify}} } under {{namespace.id}}/ in {{drawer.id}}" do
          prefix = {{namespace}}
          expected = list_of_standard_routes(prefix + {{index}}, prefix + {{base}})
          router = Router.new

          drawn = list_of_routes_drawn do
            {% if drawer == "DSL::Router" %}
              router.draw :web, prefix do
                resources {{spelling}}, HelloController
              end
            {% else %}
              router.scope.push(prefix)
              draw_with_schema_router(router, :web) do
                resources {{spelling}}, HelloController
              end
            {% end %}
          end
          drawn.should eq expected

          router = Router.new
          drawn = list_of_routes_drawn do
            {% if drawer == "DSL::Router" %}
              router.draw :web, prefix do
                resources {{spelling}}, HelloController do
                  post "/login", HelloController, :world
                  get "/profile", HelloController, :say_hello
                end
              end
            {% else %}
              router.scope.push(prefix)
              draw_with_schema_router(router, :web) do
                resources {{spelling}}, HelloController do
                  post "/login", HelloController, :world
                  get "/profile", HelloController, :say_hello
                end
              end
            {% end %}
          end
          drawn.should eq list_of_block_routes(prefix + {{base}}) + expected
        end
      {% end %}
    {% end %}
  end

  describe "resources name spellings (#2252)" do
    context "with no slash" do
      it_draws "users", "/users", "/users"
      it_draws :users, "/users", "/users"
    end

    context "at the boundary: one slash at an end" do
      it_draws "/users", "/users", "/users"
      it_draws "users/", "/users", "/users"
      it_draws "/users/", "/users", "/users"
    end

    context "just past the boundary: repeated slashes, at the ends and inside" do
      it_draws "//users//", "/users", "/users"
      it_draws "accounts//users", "/accounts/users", "/accounts/users"
    end

    context "when the name is empty or only slashes" do
      it_draws "", "/", ""
      it_draws "/", "/", ""
    end

    it "answers requests on the paths drawn for a name with slashes at both ends" do
      router = Router.new
      router.draw :web do
        resources "/users/", HelloController do
          get "/profile", HelloController, :say_hello
        end
      end

      router.match("GET", "/users").path.should eq "get/users"
      router.match("GET", "/users/7").path.should eq "get/users/:id"
      router.match("GET", "/users/profile").path.should eq "get/users/profile"
    end
  end

  describe "resources nested in another resources block" do
    it "is drawn under the outer path, without an id segment for the outer resource" do
      router = Router.new
      drawn = list_of_routes_drawn do
        router.draw :web do
          resources "users", HelloController, only: [:show] do
            resources "posts", HelloController, only: [:show]
          end
        end
      end

      drawn.should eq ["GET /users/posts/:id", "HEAD /users/posts/:id", "OPTIONS /users/posts/:id",
                       "GET /users/:id", "HEAD /users/:id", "OPTIONS /users/:id"]
      router.match("GET", "/users/5/posts/7").found?.should be_false
    end
  end

  describe "resources constraints:" do
    it "applies to the seven standard routes and is not given to routes in the block" do
      router = Router.new
      router.draw :web do
        resources "users", HelloController, constraints: {"id" => :numeric} do
          get "/reports/:id", HelloController, :say_hello
        end
      end

      router.match("GET", "/users/reports/abc").found?.should be_true
      {"/users/abc", "/users/abc/edit"}.each { |path| router.match("GET", path).found?.should be_false }
      {"PUT", "PATCH", "DELETE"}.each { |verb| router.match(verb, "/users/abc").found?.should be_false }
      router.match("GET", "/users/5").found?.should be_true
    end

    it "gives way to a block route that draws :id in the same place with no rule" do
      router = Router.new
      router.draw :web do
        resources "users", HelloController, constraints: {"id" => :numeric} do
          get "/:id/photos", HelloController, :say_hello
        end
      end

      router.match("GET", "/users/abc").found?.should be_true
    end

    it "holds when the block route states the same rule" do
      router = Router.new
      router.draw :web do
        resources "users", HelloController, constraints: {"id" => :numeric} do
          get "/:id/photos", HelloController, :say_hello, {"id" => :numeric}
        end
      end

      router.match("GET", "/users/abc").found?.should be_false
      router.match("GET", "/users/abc/photos").found?.should be_false
      router.match("GET", "/users/5/photos").found?.should be_true
    end
  end
end
