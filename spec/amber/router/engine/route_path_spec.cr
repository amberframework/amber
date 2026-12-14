require "./spec_helper"

describe Amber::Router::RoutePath do
  describe ".for_match" do
    it "removes only dot segments and the component each parent consumes" do
      Amber::Router::RoutePath.for_match("/a/b/c/./../../g").should eq "/a/g"
      Amber::Router::RoutePath.for_match("mid/content=5/../6").should eq "mid/6"
      Amber::Router::RoutePath.for_match("/a/./b").should eq "/a/b"
      Amber::Router::RoutePath.for_match("/a//./b").should eq "/a//b"
      Amber::Router::RoutePath.for_match("/a//../b").should eq "/a/b"
      Amber::Router::RoutePath.for_match("/.well-known/x").should eq "/.well-known/x"
      Amber::Router::RoutePath.for_match("/.").should eq "/"
      Amber::Router::RoutePath.for_match("/..").should eq "/"
      Amber::Router::RoutePath.for_match("/a/b/.").should eq "/a/b/"
      Amber::Router::RoutePath.for_match("/a/b/..").should eq "/a/"
      Amber::Router::RoutePath.for_match("/../../a/b").should eq "/a/b"
      Amber::Router::RoutePath.for_match(".").should eq ""
      Amber::Router::RoutePath.for_match("..").should eq ""
      Amber::Router::RoutePath.for_match("./a").should eq "a"
      Amber::Router::RoutePath.for_match("../a").should eq "a"
      Amber::Router::RoutePath.for_match("/%2e/a/%2e%2e/b").should eq "/b"
    end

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

    context "just past the boundary: incomplete or non-hexadecimal escapes" do
      it "returns malformed input unchanged without decoding it" do
        {"%", "%2", "%3G", "a%20%3G"}.each do |malformed|
          Amber::Router::RoutePath.for_capture(malformed).should eq malformed
        end
      end

      it "prevents malformed escapes from reaching captures through routing" do
        router = build { add "/get/:id", :item }
        router.find_span("/get/%3G").found?.should be_false
        router.find_span("/get/%3G")["id"]?.should be_nil
      end
    end
  end
end
