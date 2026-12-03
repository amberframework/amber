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
  end
end
