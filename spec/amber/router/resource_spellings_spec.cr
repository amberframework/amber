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

    it "applies to the seven standard routes and not block routes in DSL::SchemaRouter too" do
      router = Router.new
      draw_with_schema_router(router, :web) do
        resources "/users/", HelloController, constraints: {"id" => :numeric} do
          get "/reports/:id", HelloController, :say_hello
        end
      end

      router.match("GET", "/users/reports/abc").found?.should be_true
      {"/users/abc", "/users/abc/edit"}.each { |path| router.match("GET", path).found?.should be_false }
      {"PUT", "PATCH", "DELETE"}.each { |verb| router.match(verb, "/users/abc").found?.should be_false }
      router.match("GET", "/users/5").found?.should be_true
    end
  end

  # Literal expected routes for one standard action (independent of ResourceNameRule).
  private def self.list_of_routes_for_action(action : Symbol, index : String, base : String) : Array(String)
    member = "#{base}/:id"
    case action
    when :index
      ["GET #{index}", "HEAD #{index}", "OPTIONS #{index}"]
    when :new
      ["GET #{base}/new", "HEAD #{base}/new", "OPTIONS #{base}/new"]
    when :create
      ["POST #{index}", "OPTIONS #{index}"]
    when :show
      ["GET #{member}", "HEAD #{member}", "OPTIONS #{member}"]
    when :edit
      ["GET #{member}/edit", "HEAD #{member}/edit", "OPTIONS #{member}/edit"]
    when :update
      ["PUT #{member}", "OPTIONS #{member}", "PATCH #{member}"]
    when :destroy
      ["DELETE #{member}", "OPTIONS #{member}"]
    else
      raise ArgumentError.new("Unexpected test action: #{action}")
    end
  end

  # Literal expected path for one ResourceAction (independent of ResourceNameRule).
  private def self.literal_expected_action_path(action : Amber::DSL::ResourceNameRule::ResourceAction, index : String, base : String) : String
    case action
    in Amber::DSL::ResourceNameRule::ResourceAction::Index,
       Amber::DSL::ResourceNameRule::ResourceAction::Create
      index
    in Amber::DSL::ResourceNameRule::ResourceAction::New
      "#{base}/new"
    in Amber::DSL::ResourceNameRule::ResourceAction::Show,
       Amber::DSL::ResourceNameRule::ResourceAction::Update,
       Amber::DSL::ResourceNameRule::ResourceAction::Destroy
      "#{base}/:id"
    in Amber::DSL::ResourceNameRule::ResourceAction::Edit
      "#{base}/:id/edit"
    end
  end

  # Helper that fails with the plain-word rule name when a proof step breaks.
  private def self.assert_proof_rule(condition : Bool, rule : String, detail : String) : Nil
    return if condition

    fail("Rule failed: #{rule} (#{detail})")
  end

  # Draws one spelling in both DSL::Router and DSL::SchemaRouter, with and
  # without a block, in both "" and "/admin" namespaces, and checks all rules.
  private macro verify_spelling_parity(spelling, expected_index, expected_base, counter)
    {% for namespace in ["", "/admin"] %}
      begin
        prefix = {{namespace}}
        expected_standard = list_of_standard_routes(prefix + {{expected_index}}, prefix + {{expected_base}})
        expected_with_block = list_of_block_routes(prefix + {{expected_base}}) + expected_standard

        router_plain = list_of_routes_drawn do
          router = Router.new
          router.draw :web, prefix do
            resources {{spelling}}, HelloController
          end
        end
        schema_plain = list_of_routes_drawn do
          router = Router.new
          router.scope.push(prefix)
          draw_with_schema_router(router, :web) do
            resources {{spelling}}, HelloController
          end
        end

        assert_proof_rule(
          router_plain == expected_standard,
          "DSL::Router draws the exact expected standard routes for every spelling",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}, got=#{router_plain.inspect}, expected=#{expected_standard.inspect}"
        )
        assert_proof_rule(
          schema_plain == expected_standard,
          "DSL::SchemaRouter draws the exact expected standard routes for every spelling",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}, got=#{schema_plain.inspect}, expected=#{expected_standard.inspect}"
        )
        assert_proof_rule(
          router_plain == schema_plain,
          "DSL::Router and DSL::SchemaRouter draw identical standard routes for every spelling",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}"
        )
        assert_proof_rule(
          router_plain.none?(&.includes?("//")) && schema_plain.none?(&.includes?("//")),
          "no drawn standard route path contains a doubled slash",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}"
        )
        {{counter}} += 2_u32

        router_block = list_of_routes_drawn do
          router = Router.new
          router.draw :web, prefix do
            resources {{spelling}}, HelloController do
              post "/login", HelloController, :world
              get "/profile", HelloController, :say_hello
            end
          end
        end
        schema_block = list_of_routes_drawn do
          router = Router.new
          router.scope.push(prefix)
          draw_with_schema_router(router, :web) do
            resources {{spelling}}, HelloController do
              post "/login", HelloController, :world
              get "/profile", HelloController, :say_hello
            end
          end
        end

        assert_proof_rule(
          router_block == expected_with_block,
          "DSL::Router draws block routes before standard routes under the normalized resource path",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}, got=#{router_block.inspect}, expected=#{expected_with_block.inspect}"
        )
        assert_proof_rule(
          schema_block == expected_with_block,
          "DSL::SchemaRouter draws block routes before standard routes under the normalized resource path",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}, got=#{schema_block.inspect}, expected=#{expected_with_block.inspect}"
        )
        assert_proof_rule(
          router_block == schema_block,
          "DSL::Router and DSL::SchemaRouter draw identical block and standard routes for every spelling",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}"
        )
        assert_proof_rule(
          router_block.none?(&.includes?("//")) && schema_block.none?(&.includes?("//")),
          "no drawn block or standard route path contains a doubled slash",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}"
        )
        {{counter}} += 2_u32
      end
    {% end %}
  end

  # Walks every individual action (only:, except:, and empty only:) for one
  # spelling across both routers, both namespaces, with and without a block.
  private macro verify_action_filters(spelling, expected_index, expected_base, counter)
    {% all_actions = [:index, :new, :create, :show, :edit, :update, :destroy] %}
    {% for namespace in ["", "/admin"] %}
      {% for action in all_actions %}
        begin
          prefix = {{namespace}}
          expected_only = list_of_routes_for_action({{action}}, prefix + {{expected_index}}, prefix + {{expected_base}})
          expected_only_block = list_of_block_routes(prefix + {{expected_base}}) + expected_only

          router_only = list_of_routes_drawn do
            router = Router.new
            router.draw :web, prefix do
              resources {{spelling}}, HelloController, only: [{{action}}]
            end
          end
          schema_only = list_of_routes_drawn do
            router = Router.new
            router.scope.push(prefix)
            draw_with_schema_router(router, :web) do
              resources {{spelling}}, HelloController, only: [{{action}}]
            end
          end

          assert_proof_rule(
            router_only == expected_only && schema_only == expected_only,
            "only: draws the exact normalized routes for one action in both routers",
            "spelling=#{{{spelling.stringify}}.inspect}, action=#{{{action.stringify}}}, namespace=#{prefix.inspect}, router=#{router_only.inspect}, schema=#{schema_only.inspect}, expected=#{expected_only.inspect}"
          )
          {{counter}} += 2_u32

          router_only_block = list_of_routes_drawn do
            router = Router.new
            router.draw :web, prefix do
              resources {{spelling}}, HelloController, only: [{{action}}] do
                post "/login", HelloController, :world
                get "/profile", HelloController, :say_hello
              end
            end
          end
          schema_only_block = list_of_routes_drawn do
            router = Router.new
            router.scope.push(prefix)
            draw_with_schema_router(router, :web) do
              resources {{spelling}}, HelloController, only: [{{action}}] do
                post "/login", HelloController, :world
                get "/profile", HelloController, :say_hello
              end
            end
          end

          assert_proof_rule(
            router_only_block == expected_only_block && schema_only_block == expected_only_block,
            "only: with a block draws block routes before the single action under the normalized path in both routers",
            "spelling=#{{{spelling.stringify}}.inspect}, action=#{{{action.stringify}}}, namespace=#{prefix.inspect}"
          )
          {{counter}} += 2_u32

          expected_except = [] of String
          {% for kept in all_actions %}
            {% if kept != action %}
              expected_except.concat(list_of_routes_for_action({{kept}}, prefix + {{expected_index}}, prefix + {{expected_base}}))
            {% end %}
          {% end %}

          router_except = list_of_routes_drawn do
            router = Router.new
            router.draw :web, prefix do
              resources {{spelling}}, HelloController, except: [{{action}}]
            end
          end
          schema_except = list_of_routes_drawn do
            router = Router.new
            router.scope.push(prefix)
            draw_with_schema_router(router, :web) do
              resources {{spelling}}, HelloController, except: [{{action}}]
            end
          end

          assert_proof_rule(
            router_except == expected_except && schema_except == expected_except,
            "except: omits only the named action and keeps normalized paths for the other six in both routers",
            "spelling=#{{{spelling.stringify}}.inspect}, except=#{{{action.stringify}}}, namespace=#{prefix.inspect}"
          )
          {{counter}} += 2_u32
        end
      {% end %}

      begin
        prefix = {{namespace}}
        expected_block_only = list_of_block_routes(prefix + {{expected_base}})

        router_none = list_of_routes_drawn do
          router = Router.new
          router.draw :web, prefix do
            resources {{spelling}}, HelloController, only: [] of Symbol
          end
        end
        schema_none = list_of_routes_drawn do
          router = Router.new
          router.scope.push(prefix)
          draw_with_schema_router(router, :web) do
            resources {{spelling}}, HelloController, only: [] of Symbol
          end
        end

        assert_proof_rule(
          router_none.empty? && schema_none.empty?,
          "only: [] draws no standard routes in either router",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}"
        )
        {{counter}} += 2_u32

        router_none_block = list_of_routes_drawn do
          router = Router.new
          router.draw :web, prefix do
            resources {{spelling}}, HelloController, only: [] of Symbol do
              post "/login", HelloController, :world
              get "/profile", HelloController, :say_hello
            end
          end
        end
        schema_none_block = list_of_routes_drawn do
          router = Router.new
          router.scope.push(prefix)
          draw_with_schema_router(router, :web) do
            resources {{spelling}}, HelloController, only: [] of Symbol do
              post "/login", HelloController, :world
              get "/profile", HelloController, :say_hello
            end
          end
        end

        assert_proof_rule(
          router_none_block == expected_block_only && schema_none_block == expected_block_only,
          "only: [] with a block still draws block routes under the normalized path in both routers",
          "spelling=#{{{spelling.stringify}}.inspect}, namespace=#{prefix.inspect}"
        )
        {{counter}} += 2_u32
      end
    {% end %}
  end

  describe Amber::DSL::ResourceNameRule::ResourceAction do
    describe "#to_symbol" do
      it "maps all seven ResourceAction enum members to the standard action symbols in drawn order" do
        expected = {:index, :new, :create, :show, :edit, :update, :destroy}
        Amber::DSL::ResourceNameRule::STANDARD_ACTION_SYMBOLS.should eq expected

        actual = Amber::DSL::ResourceNameRule::STANDARD_ACTIONS.map(&.to_symbol)
        assert_proof_rule(
          actual == expected,
          "the seven ResourceAction members map in drawn order to :index, :new, :create, :show, :edit, :update, :destroy",
          "got=#{actual.inspect}, expected=#{expected.inspect}"
        )
      end

      context "at the boundary: first and last enum values (0 and 6)" do
        it "maps Index (0) to :index and Destroy (6) to :destroy" do
          Amber::DSL::ResourceNameRule::ResourceAction.from_value(0_u8).to_symbol.should eq :index
          Amber::DSL::ResourceNameRule::ResourceAction.from_value(6_u8).to_symbol.should eq :destroy
        end
      end

      context "just past the boundary: an enum value outside 0..6" do
        it "raises ArgumentError when decoding value 7" do
          expect_raises(ArgumentError, "Unknown enum Amber::DSL::ResourceNameRule::ResourceAction value: 7") do
            Amber::DSL::ResourceNameRule::ResourceAction.from_value(7_u8)
          end
        end
      end
    end
  end

  describe Amber::DSL::ResourceNameRule do
    describe ".base_path" do
      it "normalizes plain and multi-segment spellings" do
        Amber::DSL::ResourceNameRule.base_path("users").should eq "/users"
        Amber::DSL::ResourceNameRule.base_path("accounts/users").should eq "/accounts/users"
      end

      context "at the boundary: empty, single slash, and 1-byte segment" do
        it "returns empty for empty or single slash and prefixes a 1-byte segment" do
          Amber::DSL::ResourceNameRule.base_path("").should eq ""
          Amber::DSL::ResourceNameRule.base_path("/").should eq ""
          Amber::DSL::ResourceNameRule.base_path("a").should eq "/a"
          Amber::DSL::ResourceNameRule.base_path("/a/").should eq "/a"
        end
      end

      context "just past the boundary: repeated slashes and operation-breaking raw bytes" do
        it "collapses repeated slashes and stays byte-safe on invalid UTF-8 and NUL" do
          Amber::DSL::ResourceNameRule.base_path("///").should be_empty
          normalized = Amber::DSL::ResourceNameRule.base_path("//accounts///users//")
          normalized.should eq "/accounts/users"
          normalized.includes?("//").should be_false

          raw_invalid_utf8 = String.new(Bytes[0x2F_u8, 0xFF_u8, 0x2F_u8])
          Amber::DSL::ResourceNameRule.base_path(raw_invalid_utf8).to_slice.should eq Bytes[0x2F_u8, 0xFF_u8]
          Amber::DSL::ResourceNameRule.base_path("/\0/").should eq "/\0"
        end
      end
    end

    describe ".index_path" do
      it "preserves a non-empty normalized base path" do
        Amber::DSL::ResourceNameRule.index_path("/users").should eq "/users"
        Amber::DSL::ResourceNameRule.index_path("/accounts/users").should eq "/accounts/users"
      end

      context "at the boundary: empty base and 1-byte segment base" do
        it "returns '/' for an empty base and '/a' for the shortest non-empty base" do
          Amber::DSL::ResourceNameRule.index_path("").should eq "/"
          Amber::DSL::ResourceNameRule.index_path("/a").should eq "/a"
        end
      end

      context "just past the boundary: no upper bound on path length" do
        it "never returns empty and preserves a long multi-segment base path verbatim" do
          Amber::DSL::ResourceNameRule.index_path("").empty?.should be_false
          long_base = "/#{"segment/" * 16}leaf"
          Amber::DSL::ResourceNameRule.index_path(long_base).should eq long_base
        end
      end
    end

    describe ".paths_for" do
      it "returns the literal normalized base and index pair for canonical spellings" do
        Amber::DSL::ResourceNameRule.paths_for("users").should eq Amber::DSL::ResourceNameRule::ResourcePaths.new(base: "/users", index: "/users")
        Amber::DSL::ResourceNameRule.paths_for("/accounts//users/").should eq Amber::DSL::ResourceNameRule::ResourcePaths.new(base: "/accounts/users", index: "/accounts/users")
      end

      context "at the boundary: empty name, single slash, and 1-byte name" do
        it "returns empty base with '/' index for empty or single slash and '/a' for 'a'" do
          Amber::DSL::ResourceNameRule.paths_for("").should eq Amber::DSL::ResourceNameRule::ResourcePaths.new(base: "", index: "/")
          Amber::DSL::ResourceNameRule.paths_for("/").should eq Amber::DSL::ResourceNameRule::ResourcePaths.new(base: "", index: "/")
          Amber::DSL::ResourceNameRule.paths_for("a").should eq Amber::DSL::ResourceNameRule::ResourcePaths.new(base: "/a", index: "/a")
        end
      end

      context "just past the boundary: repeated slashes only and doubled end slashes" do
        it "collapses slashes-only to root and drops doubled end slashes" do
          slashes_only = Amber::DSL::ResourceNameRule.paths_for("///")
          slashes_only.base.should be_empty
          slashes_only.index.should eq "/"

          doubled = Amber::DSL::ResourceNameRule.paths_for("//users//")
          doubled.should eq Amber::DSL::ResourceNameRule::ResourcePaths.new(base: "/users", index: "/users")
          doubled.base.includes?("//").should be_false
        end
      end
    end

    describe ".action_path" do
      it "walks the entire in-memory spelling space across all seven actions and checks plain-word rules at every step" do
        # Build the full small space with literal expected facts from #2252.
        list_of_cases = Array(NamedTuple(raw: String, expected_base: String, expected_index: String)).new

        # 0 segments: empty and 1..6 slashes only
        (0_u8..6_u8).each do |slash_count|
          list_of_cases << {raw: "/" * slash_count, expected_base: "", expected_index: "/"}
        end

        # 1-byte smallest non-empty segment "a" and canonical "users" across 0..3 leading x 0..3 trailing slashes
        [{"a", "/a"}, {"users", "/users"}].each do |segment, expected|
          (0_u8..3_u8).each do |leading|
            (0_u8..3_u8).each do |trailing|
              raw = ("/" * leading) + segment + ("/" * trailing)
              list_of_cases << {raw: raw, expected_base: expected, expected_index: expected}
            end
          end
        end

        # Two segments "accounts" and "users" across 0..3 leading x 1..3 internal x 0..3 trailing slashes
        (0_u8..3_u8).each do |leading|
          (1_u8..3_u8).each do |internal|
            (0_u8..3_u8).each do |trailing|
              raw = ("/" * leading) + "accounts" + ("/" * internal) + "users" + ("/" * trailing)
              list_of_cases << {raw: raw, expected_base: "/accounts/users", expected_index: "/accounts/users"}
            end
          end
        end

        # Three segments "v1", "accounts", "users" across leading, internal, and trailing slash patterns
        [{1_u8, 1_u8}, {2_u8, 1_u8}, {1_u8, 2_u8}, {2_u8, 2_u8}].each do |first_sep, second_sep|
          (0_u8..2_u8).each do |leading|
            (0_u8..2_u8).each do |trailing|
              raw = ("/" * leading) + "v1" + ("/" * first_sep) + "accounts" + ("/" * second_sep) + "users" + ("/" * trailing)
              list_of_cases << {raw: raw, expected_base: "/v1/accounts/users", expected_index: "/v1/accounts/users"}
            end
          end
        end

        # Segment characters (hyphens, underscores, UTF-8) with slash variants
        ["user-profiles", "v1_api", "café"].each do |segment|
          expected = "/#{segment}"
          [segment, "/#{segment}", "#{segment}/", "//#{segment}//"].each do |raw|
            list_of_cases << {raw: raw, expected_base: expected, expected_index: expected}
          end
        end

        list_of_cases.size.should eq 135

        step_count = 0_u32
        list_of_cases.each do |entry|
          paths = Amber::DSL::ResourceNameRule.paths_for(entry[:raw])

          assert_proof_rule(
            paths.base == entry[:expected_base],
            "a resource name's normalized base path drops leading, trailing and repeated slashes, and is empty when only slashes are given",
            "raw=#{entry[:raw].inspect}, got=#{paths.base.inspect}, expected=#{entry[:expected_base].inspect}"
          )
          assert_proof_rule(
            paths.index == entry[:expected_index],
            "a resource's index path is '/' when its base path is empty and equals its base path otherwise",
            "raw=#{entry[:raw].inspect}, got=#{paths.index.inspect}, expected=#{entry[:expected_index].inspect}"
          )
          assert_proof_rule(
            !paths.base.includes?("//") && !paths.base.ends_with?("/") && (paths.base.empty? || paths.base.starts_with?("/")),
            "a normalized base path is empty or starts with one slash, never ends with a slash, and never contains a doubled slash",
            "raw=#{entry[:raw].inspect}, base=#{paths.base.inspect}"
          )
          assert_proof_rule(
            Amber::DSL::ResourceNameRule.base_path(paths.base) == paths.base,
            "normalizing a resource name is idempotent",
            "raw=#{entry[:raw].inspect}, base=#{paths.base.inspect}"
          )

          Amber::DSL::ResourceNameRule::STANDARD_ACTIONS.each do |action|
            actual_path = Amber::DSL::ResourceNameRule.action_path(paths, action)
            expected_path = literal_expected_action_path(action, entry[:expected_index], entry[:expected_base])

            assert_proof_rule(
              actual_path == expected_path,
              "every action path under a resource name matches the RESTful path for that action",
              "raw=#{entry[:raw].inspect}, action=#{action}, got=#{actual_path.inspect}, expected=#{expected_path.inspect}"
            )
            assert_proof_rule(
              actual_path.starts_with?("/") && !actual_path.includes?("//"),
              "every action path starts with one slash and never contains a doubled slash",
              "raw=#{entry[:raw].inspect}, action=#{action}, path=#{actual_path.inspect}"
            )
            step_count += 1_u32
          end
        end

        step_count.should eq 945_u32
      end

      context "at the boundary: root base and first/last actions" do
        it "draws '/' for Index and '/:id' for Destroy when base is empty" do
          root_paths = Amber::DSL::ResourceNameRule.paths_for("")
          Amber::DSL::ResourceNameRule.action_path(root_paths, Amber::DSL::ResourceNameRule::ResourceAction::Index).should eq "/"
          Amber::DSL::ResourceNameRule.action_path(root_paths, Amber::DSL::ResourceNameRule::ResourceAction::Destroy).should eq "/:id"
        end
      end

      context "just past the boundary: no invalid ResourceAction enum value can be built" do
        it "refuses an out-of-range enum value before calling action_path" do
          expect_raises(ArgumentError, "Unknown enum Amber::DSL::ResourceNameRule::ResourceAction value: 7") do
            Amber::DSL::ResourceNameRule.action_path(
              Amber::DSL::ResourceNameRule.paths_for("users"),
              Amber::DSL::ResourceNameRule::ResourceAction.from_value(7_u8)
            )
          end
        end
      end
    end
  end

  describe "compile-time proof: both routers share ResourceNameRule across every spelling, action, block, and namespace" do
    it "draws identical routes for all 24 string and symbol spellings with and without blocks and namespaces" do
      drawings = 0_u32
      verify_spelling_parity "users", "/users", "/users", drawings
      verify_spelling_parity :users, "/users", "/users", drawings
      verify_spelling_parity "a", "/a", "/a", drawings
      verify_spelling_parity :a, "/a", "/a", drawings
      verify_spelling_parity "/users", "/users", "/users", drawings
      verify_spelling_parity :"/users", "/users", "/users", drawings
      verify_spelling_parity "users/", "/users", "/users", drawings
      verify_spelling_parity :"users/", "/users", "/users", drawings
      verify_spelling_parity "/users/", "/users", "/users", drawings
      verify_spelling_parity :"/users/", "/users", "/users", drawings
      verify_spelling_parity "//users//", "/users", "/users", drawings
      verify_spelling_parity :"//users//", "/users", "/users", drawings
      verify_spelling_parity "accounts/users", "/accounts/users", "/accounts/users", drawings
      verify_spelling_parity :"accounts/users", "/accounts/users", "/accounts/users", drawings
      verify_spelling_parity "accounts//users", "/accounts/users", "/accounts/users", drawings
      verify_spelling_parity :"accounts//users", "/accounts/users", "/accounts/users", drawings
      verify_spelling_parity "/accounts//users/", "/accounts/users", "/accounts/users", drawings
      verify_spelling_parity :"/accounts//users/", "/accounts/users", "/accounts/users", drawings
      verify_spelling_parity "", "/", "", drawings
      verify_spelling_parity :"", "/", "", drawings
      verify_spelling_parity "/", "/", "", drawings
      verify_spelling_parity :"/", "/", "", drawings
      verify_spelling_parity "///", "/", "", drawings
      verify_spelling_parity :"///", "/", "", drawings
      drawings.should eq 192_u32
    end

    it "draws identical routes for every individual action (only:, except:, and empty only:) across both routers" do
      drawings = 0_u32
      verify_action_filters "users", "/users", "/users", drawings
      verify_action_filters :"/users/", "/users", "/users", drawings
      verify_action_filters "//users//", "/users", "/users", drawings
      verify_action_filters :"accounts//users", "/accounts/users", "/accounts/users", drawings
      verify_action_filters "", "/", "", drawings
      verify_action_filters :"///", "/", "", drawings
      drawings.should eq 552_u32
    end

    it "draws nested resources with slashes identically in DSL::Router and DSL::SchemaRouter without an outer id" do
      expected = [
        "GET /users/posts/:id", "HEAD /users/posts/:id", "OPTIONS /users/posts/:id",
        "GET /users/:id", "HEAD /users/:id", "OPTIONS /users/:id",
      ]

      dsl_router = Router.new
      router_drawn = list_of_routes_drawn do
        dsl_router.draw :web do
          resources "/users/", HelloController, only: [:show] do
            resources :"/posts//", HelloController, only: [:show]
          end
        end
      end

      schema_router = Router.new
      schema_drawn = list_of_routes_drawn do
        draw_with_schema_router(schema_router, :web) do
          resources "/users/", HelloController, only: [:show] do
            resources :"/posts//", HelloController, only: [:show]
          end
        end
      end

      router_drawn.should eq expected
      schema_drawn.should eq expected
      dsl_router.match("GET", "/users/posts/7").path.should eq "get/users/posts/:id"
      schema_router.match("GET", "/users/posts/7").path.should eq "get/users/posts/:id"
      dsl_router.match("GET", "/users/5/posts/7").found?.should be_false
      schema_router.match("GET", "/users/5/posts/7").found?.should be_false
    end

    context "just past the boundary: an unknown action symbol in only:" do
      it "refuses the unknown action at compile time with the exact error text in both routers" do
        stdin_filename = ::File.expand_path("_invalid_action_2252.cr", __DIR__)
        {
          "DSL::Router"       => %(require "../../../src/amber"\nclass Dummy2252Controller < Amber::Controller::Base; end\ndsl_router = Amber::Router::Router.new\ndsl_router.draw(:web) { resources "users", Dummy2252Controller, only: [:bogus] }\n),
          "DSL::SchemaRouter" => %(require "../../../src/amber"\nclass Dummy2252Controller < Amber::Controller::Base; end\ndef draw_schema(target_router, &)\n  with Amber::DSL::SchemaRouter.new(target_router, :web, target_router.scope) yield\nend\nschema_router = Amber::Router::Router.new\ndraw_schema(schema_router) { resources "users", Dummy2252Controller, only: [:bogus] }\n),
        }.each do |drawer_name, source|
          output = IO::Memory.new
          status = Process.run(
            FixtureCompiler.executable,
            ["build", "--no-codegen", "--no-color", "--stdin-filename", stdin_filename],
            input: IO::Memory.new(source),
            output: output,
            error: output,
          )
          status.success?.should be_false, failure_message: "#{drawer_name} compiled unexpectedly"
          output.to_s.should contain("Invalid route action ':bogus'")
        end
      end
    end
  end
end
