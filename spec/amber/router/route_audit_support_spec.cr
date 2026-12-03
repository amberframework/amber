require "../../spec_helper"

module Amber::Router
  describe ParamConstraints::CharacterRun do
    describe "#includes_every_match_of?" do
      it "holds for a run whose characters and lengths cover the other's" do
        ParamConstraints::ALNUM.includes_every_match_of?(ParamConstraints::NUMERIC).should be_true
        ParamConstraints::HEX.includes_every_match_of?(ParamConstraints::NUMERIC).should be_true
        ParamConstraints::NUMERIC.includes_every_match_of?(ParamConstraints::HEX).should be_false
      end

      it "compares length bounds" do
        ParamConstraints::NUMERIC.includes_every_match_of?(ParamConstraints::NUMERIC.with_length(3)).should be_true
        ParamConstraints::NUMERIC.with_length(3).includes_every_match_of?(ParamConstraints::NUMERIC).should be_false
        ParamConstraints::NUMERIC.with_length(2, 4).includes_every_match_of?(ParamConstraints::NUMERIC.with_length(3)).should be_true
      end
    end

    describe "#shares_a_match_with?" do
      it "is false for runs with no character in common" do
        ParamConstraints::NUMERIC.shares_a_match_with?(ParamConstraints::ALPHA).should be_false
        ParamConstraints::HEX.shares_a_match_with?(ParamConstraints::ALPHA).should be_true
      end

      it "is false for runs whose lengths do not meet" do
        ParamConstraints::NUMERIC.with_length(2).shares_a_match_with?(ParamConstraints::NUMERIC.with_length(3)).should be_false
      end
    end

    describe "#accepts_character?" do
      it "reads the run's characters" do
        ParamConstraints::HEX.accepts_character?('f'.ord.to_u8).should be_true
        ParamConstraints::HEX.accepts_character?('g'.ord.to_u8).should be_false
      end
    end
  end

  describe Router do
    describe "#drawn_order_of" do
      it "maps each tree priority to the route that added it, optional parts counted" do
        router = Router.new
        handler = ->(_context : HTTP::Server::Context) { }
        router.add(Route.new("GET", "/a(/:b)", handler))
        router.add(Route.new("GET", "/c", handler))

        router.drawn_order_of(0).should eq 0
        router.drawn_order_of(1).should eq 0
        router.drawn_order_of(2).should eq 1
        router.list_of_drawn_routes.size.should eq 2
      end
    end
  end

  describe RouteSet do
    it "counts its nodes and lists each terminal with the segments leading to it" do
      route_set = RouteSet(Symbol).new
      route_set.add "get/pets/:id", :show
      route_set.add "get/pets/new", :new

      route_set.node_count.should eq 6
      route_set.list_of_terminal_paths.map { |(list_of_segments, terminal)| {list_of_segments.map(&.segment), terminal.route} }
        .sort_by(&.[1].to_s).should eq [{["get", "pets", "new"], :new}, {["get", "pets", ":id"], :show}]
    end

    it "matches routes more than sixteen segments below a glob, the first drawn winning" do
      route_set = RouteSet(Symbol).new
      route_set.add "get/*rest/" + (1..20).map { |index| ":p#{index}" }.join("/") + "/end", :twenty
      route_set.add "get/*rest/" + (1..18).map { |index| ":p#{index}" }.join("/"), :eighteen
      route_set.add "get/*rest/a", :one

      twenty_deep = "/x/" + (1..20).map { |index| "s#{index}" }.join("/") + "/end"
      result = route_set.find_span("get", twenty_deep)
      result.payload.should eq :twenty
      result.params["rest"].should eq "x"
      result.params["p20"].should eq "s20"

      eighteen_deep = "/x/y/" + (1..18).map { |index| "s#{index}" }.join("/")
      route_set.find_span("get", eighteen_deep).payload.should eq :eighteen
      route_set.find_span("get", "/x/y/a").payload.should eq :one
    end

    it "matches a glob tail when more than thirty-two words end routes of one length" do
      route_set = RouteSet(String).new
      40.times { |index| route_set.add "get/*rest/w#{index}", "word #{index}" }
      route_set.add "get/*rest/:last", "any last"

      route_set.find_span("get", "/a/b/w39").payload.should eq "word 39"
      route_set.find_span("get", "/a/b/w0").payload.should eq "word 0"
      route_set.find_span("get", "/a/b/other").payload.should eq "any last"
    end

    it "skips a glob tail length whose parameter rule refuses a segment, even a long one" do
      route_set = RouteSet(Symbol).new
      long_word = "z" * 100
      route_set.add "get/*rest/:a/:b/end", :alpha_pair, {"a" => :alpha, "b" => :alpha}
      route_set.add "get/*rest/end", :end_only

      route_set.find_span("get", "/x/#{long_word}/#{long_word}/end").payload.should eq :alpha_pair
      route_set.find_span("get", "/x/#{long_word}/1/end").payload.should eq :end_only
    end

    it "matches a single route length far below a glob, and never a route with a second glob" do
      route_set = RouteSet(Symbol).new
      route_set.add "get/*rest/" + (1..80).map { |index| "w#{index}" }.join("/"), :eighty
      route_set.find_span("get", "/x/y/" + (1..80).map { |index| "w#{index}" }.join("/")).payload.should eq :eighty
      route_set.find_span("get", "/x/y/" + (1..79).map { |index| "w#{index}" }.join("/") + "/other").found?.should be_false

      two_globs = RouteSet(Symbol).new
      two_globs.add "get/*h/c/*h", :two_globs
      two_globs.find_span("get", "/a/c/d").found?.should be_false
    end

    it "keeps answering right past sixteen rules and past the kept answers" do
      route_set = RouteSet(String).new
      list_of_rules = [] of ParamConstraint
      17.times { |index| list_of_rules << ParamConstraints::OneOf.new("v#{index}") }
      17.times do |index|
        route_set.add "get/*rest/" + (1..40).map { |position| ":p#{position}" }.join("/") + "/end#{index}", "route #{index}", {"p1" => list_of_rules[index]}
      end
      route_set.add "get/*rest/:q/tail", "short", {"q" => list_of_rules[16]}

      deep_request = "/x/v0/" + (2..40).map { |position| "s#{position}" }.join("/") + "/end0"
      route_set.find_span("get", deep_request).payload.should eq "route 0"
      route_set.find_span("get", "/x/v16/tail").payload.should eq "short"
      route_set.find_span("get", "/x/v15/tail").found?.should be_false
    end

    it "never matches a route with a second glob beside one-glob routes on the same glob" do
      route_set = RouteSet(Symbol).new
      route_set.add "get/*outer/:id/*inner/:code", :two_globs, {"id" => ParamConstraints::NUMERIC, "code" => ParamConstraints::ALPHA}
      route_set.add "get/*outer/:name", :one_glob, {"name" => ParamConstraints::ALPHA}
      route_set.add "get/*outer/:id/v2", :version_two, {"id" => ParamConstraints::NUMERIC}

      route_set.find_span("get", "/a/7/b/xyz").payload.should eq :one_glob
      route_set.find_span("get", "/a/7/b/12").found?.should be_false
      route_set.find_span("get", "/a/b/7/v2").payload.should eq :version_two
      route_set.find_span("get", "/a/b/7/show").payload.should eq :one_glob
    end

    it "lets a glob that ends its routes take the rest, after a later glob replaces it" do
      route_set = RouteSet(Symbol).new
      route_set.add "get/*first", :first
      route_set.add "get/*second", :second

      result = route_set.find_span("get", "/a/b/c")
      result.payload.should eq :second
      result.params["second"].should eq "a/b/c"
    end
  end
end
