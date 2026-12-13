require "./spec_helper"

describe Amber::Router::RoutePath do
  describe ".for_match" do
    it "decodes letters once before comparison" do
      Amber::Router::RoutePath.for_match("/%41/%2541").should eq "/A/%2541"
    end

    context "at the boundary: one complete escaped octet" do
      it "keeps the escape of a reserved delimiter" do
        Amber::Router::RoutePath.for_match("%2f").should eq "%2F"
      end
    end

    context "just past the boundary: a missing digit" do
      it "rejects the incomplete escape" do
        Amber::Router::RoutePath.for_match("%2").should be_nil
      end
    end
  end

  describe ".for_capture" do
    it "returns spaces as field data" do
      Amber::Router::RoutePath.for_capture("a%20b").should eq "a b"
    end

    context "at the boundary: a reserved question mark" do
      it "keeps the delimiter encoded" do
        Amber::Router::RoutePath.for_capture("%3F").should eq "%3F"
      end
    end

    context "just past the boundary: a bad hex digit" do
      it "leaves untrusted text out of captures" do
        router = build { add "/get/:id", :item }
        router.find_span("/get/%3G")["id"]?.should be_nil
      end
    end
  end
end
