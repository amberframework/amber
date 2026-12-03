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
  end
end
