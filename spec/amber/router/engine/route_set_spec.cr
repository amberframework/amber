require "./spec_helper"

describe Amber::Router::RouteSet do
  describe "#add" do
    it "recognizes an escaped unreserved letter in a declaration" do
      router = build { add "/get/%61", :item }
      router.find("/get/a").payload?.should eq :item
    end

    context "at the boundary: an encoded delimiter" do
      it "matches only its encoded spelling" do
        router = build { add "/get/%2f", :item }
        router.find("/get/%2F").payload?.should eq :item
      end
    end

    context "just past the boundary: a malformed declaration" do
      it "rejects the route and leaves the tree usable" do
        router = build
        expect_raises(ArgumentError, "Invalid percent escape in route path") { router.add("/get/%", :invalid) }
        router.find("/get").payload?.should eq :root
      end
    end
  end

  describe "#find" do
    it "matches a normalized literal in the reference lookup" do
      router = build { add "/get/a", :item }
      router.find("/get/%61").payload?.should eq :item
    end

    context "at the boundary: one segment before a glob tail" do
      it "retains one encoded delimiter in the glob" do
        router = build { add "/get/*rest/end", :item }
        router.find("/get/%2F/end")["rest"].should eq "%2F"
      end
    end

    context "just past the boundary: an empty glob" do
      it "refuses to consume the parent segment" do
        router = build { add "/get/*rest/end", :item }
        router.find("/get/end").found?.should be_false
      end
    end
  end

  describe "#find_best" do
    it "matches a normalized literal in the priority lookup" do
      router = build { add "/get/a", :item }
      router.find_best("/get/%61").payload?.should eq :item
    end

    context "at the boundary: one segment before a glob tail" do
      it "retains one encoded delimiter in the glob" do
        router = build { add "/get/*rest/end", :item }
        router.find_best("/get/%2F/end")["rest"].should eq "%2F"
      end
    end

    context "just past the boundary: an empty glob" do
      it "refuses to consume the parent segment" do
        router = build { add "/get/*rest/end", :item }
        router.find_best("/get/end").found?.should be_false
      end
    end
  end

  describe "#find_span" do
    it "matches a normalized literal in the span lookup" do
      router = build { add "/get/a", :item }
      router.find_span("/get/%61").payload?.should eq :item
    end

    context "at the boundary: one segment before a glob tail" do
      it "retains one encoded delimiter in the glob" do
        router = build { add "/get/*rest/end", :item }
        router.find_span("/get/%2F/end")["rest"].should eq "%2F"
      end
    end

    context "just past the boundary: an empty glob" do
      it "refuses to consume the parent segment" do
        router = build { add "/get/*rest/end", :item }
        router.find_span("/get/end").found?.should be_false
      end
    end
  end

  describe "#find_routes" do
    it "matches a normalized literal in the all routes lookup" do
      router = build { add "/get/a", :item }
      router.find_routes("/get/%61").first.payload?.should eq :item
    end

    context "at the boundary: one segment before a glob tail" do
      it "retains one encoded delimiter in the glob" do
        router = build { add "/get/*rest/end", :item }
        router.find_routes("/get/%2F/end").first["rest"].should eq "%2F"
      end
    end

    context "just past the boundary: an empty glob" do
      it "refuses to consume the parent segment" do
        router = build { add "/get/*rest/end", :item }
        router.find_routes("/get/end").should be_empty
      end
    end
  end

  describe "#reverse_select_routes" do
    it "decodes the trailing variable in #find" do
      router = build { add "/get/*path/end/:id", :item }
      router.find("/get/a/end/x%20y")["id"].should eq "x y"
    end

    context "at the boundary: a one-element glob with a two-element tail" do
      it "keeps both captures distinct" do
        router = build { add "/get/*path/end/:id", :item }
        router.find("/get/a/end/%2F").params.should eq({"path" => "a", "id" => "%2F"})
      end
    end

    context "just past the boundary: the tail would use the glob's only segment" do
      it "discards the longer candidate before selecting the winner" do
        router = build do
          add "/get/*path/end/:id", :long
          add "/get/*path/:id", :short
        end
        result = router.find("/get/end/a")
        result.payload?.should eq :short
        result["path"].should eq "end"
        router.find("/get/a").found?.should be_false
      end
    end
  end

  describe "#reverse_select_best_route" do
    it "decodes the trailing variable in #find_best" do
      router = build { add "/get/*path/end/:id", :item }
      router.find_best("/get/a/end/x%20y")["id"].should eq "x y"
    end

    context "at the boundary: a one-element glob with a two-element tail" do
      it "keeps both captures distinct" do
        router = build { add "/get/*path/end/:id", :item }
        router.find_best("/get/a/end/%2F").params.should eq({"path" => "a", "id" => "%2F"})
      end
    end

    context "just past the boundary: the tail would use the glob's only segment" do
      it "discards the longer candidate before selecting the winner" do
        router = build do
          add "/get/*path/end/:id", :long
          add "/get/*path/:id", :short
        end
        result = router.find_best("/get/end/a")
        result.payload?.should eq :short
        result["path"].should eq "end"
        router.find_best("/get/a").found?.should be_false
      end
    end
  end
end

describe Amber::Router::RouteSet do
  # RFC 3986 sections 3.3 and 6.2.2.2.
  it "chooses a complete glob tail after unreserved normalization" do
    router = build do
      add "/get/*path/%62", :short
      add "/get/*path/b/a", :long
    end
    {"/get/x/b", "/get/x/b/a"}.each do |path|
      expected = path.ends_with?("/a") ? :long : :short
      results = {router.find(path), router.find_best(path), router.find_span(path)}
      results.each do |result|
        result.payload?.should eq expected
        result["path"].should eq "x"
      end
      # Measured with crystal-alpha 1.22.3 on m4-mini-02 (2026-12-15): 1,175 to
      # 2,031 bytes per call over six runs of 64 calls. The collector counts
      # small objects by the block it carves them from, so one refill can move
      # a run by a few hundred bytes; 256 calls dilute that, and the bound sits
      # about 25% above the highest reading.
      expect_allocation_under(2_560_u64, "find, find_best and find_span for #{path}", calls: 256) do
        {router.find(path), router.find_best(path), router.find_span(path)}
      end
    end
  end

  # RFC 3986 section 5.2.4.
  it "removes the immediately preceding empty segment before collapsing slashes" do
    router = build do
      add "/get/a/b", :preserved
      add "/get/b", :removed
    end
    {"/get/a//../b", "/get/a//%2e%2E/b"}.each do |path|
      {router.find(path), router.find_best(path), router.find_span(path)}.each do |result|
        result.payload?.should eq :preserved
      end
    end
    router.find_best("/get/a/../b").payload?.should eq :removed
  end

  context "just past the boundary: a malformed optional escape" do
    it "rejects every expansion together and preserves insertion order" do
      router = build
      before = router.insert_count
      router.find("/get/items").found?.should be_false
      expect_raises(ArgumentError, "Invalid percent escape in route path") do
        router.add("/get/items(/%)", :invalid)
      end
      router.insert_count.should eq before
      router.find("/get/items").found?.should be_false
      router.find("/get").payload?.should eq :root
      router.add("/get/items(/%61)", :valid)
      router.insert_count.should eq before + 2
      router.find("/get/items").payload?.should eq :valid
      router.find("/get/items/a").payload?.should eq :valid
    end
  end
end
