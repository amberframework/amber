require "../spec_helper"

describe Amber::Router::RouteSet do
  describe "#find_routes" do
    it "returns an array of matches" do
      route_set = build do
        add "foo/bar", :foo_bar
        add "foo", :foo_get
        add "foo", :foo_post
        add "foo", :foo_delete
      end

      matches = route_set.find_routes("foo")
      matches.size.should eq 3

      matches.map(&.payload?).should eq [:foo_get, :foo_post, :foo_delete]
    end
  end

  describe "#each_later_result_at_same_path" do
    it "yields the routes drawn later on the same path, in drawn order, with the parameters" do
      route_set = build do
        add "items/:id", :first
        add "items/:id/raw", :raw
        add "items/:id", :second
        add "items/:id", :third
      end

      match = route_set.find_span("items/7")
      route_set.has_a_later_route_at_same_path?(match).should be_true
      list_of_later = [] of {Symbol?, String}
      route_set.each_later_result_at_same_path(match) { |later| list_of_later << {later.payload?, later["id"]} }
      list_of_later.should eq [{:second, "7"}, {:third, "7"}]

      last_match = Amber::Router::RoutedResult(Symbol).new(nil)
      route_set.each_later_result_at_same_path(match) { |later| last_match = later }
      route_set.has_a_later_route_at_same_path?(last_match).should be_false
    end

    it "finds nothing for a path only one route ends at, or a miss" do
      route_set = build do
        add "items/:id", :show
        add "items", :index
      end

      route_set.has_a_later_route_at_same_path?(route_set.find_span("items/7")).should be_false
      route_set.has_a_later_route_at_same_path?(route_set.find_span("items")).should be_false
      route_set.has_a_later_route_at_same_path?(route_set.find_span("missing")).should be_false
    end
  end
end
