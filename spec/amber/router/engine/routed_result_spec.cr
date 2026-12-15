require "./spec_helper"

describe Amber::Router::RoutedResult do
  describe "#capture" do
    it "decodes a captured space on first read" do
      result = Amber::Router::RoutedResult(Symbol).new(nil)
      result.capture("id", "%20", 0, 3)
      result["id"].should eq " "
    end

    context "at the boundary: the second key materializes the first span" do
      it "retains the reserved first value before and after materialization" do
        result = Amber::Router::RoutedResult(Symbol).new(nil)
        result.capture("id", "%2F", 0, 3)
        result["id"]?.should eq "%2F"
        result.capture("other", "x", 0, 1)
        result["id"]?.should eq "%2F"
        result["other"]?.should eq "x"
      end
    end

    context "just past the boundary: a missing key" do
      it "does not invent an uncaptured field" do
        result = Amber::Router::RoutedResult(Symbol).new(nil)
        expect_raises(KeyError, %(Missing hash key: "absent")) { result["absent"] }
      end
    end
  end

  describe "#params" do
    it "returns captured data after lookup" do
      router = build { add "/get/:id", :item }
      router.find_span("/get/a").params.should eq({"id" => "a"})
    end

    context "at the boundary: a reserved byte" do
      it "returns the encoded delimiter in the hash" do
        router = build { add "/get/:id", :item }
        router.find_span("/get/%3F").params.should eq({"id" => "%3F"})
      end
    end

    context "just past the boundary: a missing capture" do
      it "keeps the parameter map empty" do
        expect_raises(KeyError, %(Missing hash key: "id")) { build.find_span("/get").params["id"] }
      end
    end
  end

  describe "#[]?" do
    it "returns the captured value" do
      router = build { add "/get/:id", :item }
      router.find_span("/get/a")["id"]?.should eq "a"
    end

    context "at the boundary: the last escape in a span" do
      it "keeps the slash escaped" do
        router = build { add "/get/:id", :item }
        router.find_span("/get/a%2F")["id"]?.should eq "a%2F"
      end
    end

    context "just past the boundary: a missing segment" do
      it "reports the missing key before and after materialization" do
        result = build.find_span("/get")
        result["id"]?.should be_nil
        expect_raises(KeyError, %(Missing hash key: "id")) { result["id"] }
        result["id"]?.should be_nil
      end
    end
  end
end
