require "../../spec_helper"

describe "glob routes" do
  it "resolves glob urls" do
    router = build do
      add "/get/products/*", :products_slug
    end

    router.find("/get/products/fancy_hairdoo").payload?.should eq :products_slug
  end

  it "resolves glob urls with a suffix" do
    router = build do
      add "/get/products/*/with_name", :products_slug_with_name
    end

    router.find("/get/products/fancy_hairdoo/with_name").payload?.should eq :products_slug_with_name
  end

  it "handles multiple variable length routes nested under a glob" do
    router = build do
      add "/get/*/two/test", :test_two
      add "/get/*/test", :test_one
    end

    router.find("/get/products/test").payload?.should eq :test_one
    router.find("/get/products/two/test").payload?.should eq :test_two
  end
end

private def compare_glob_matches(router : Amber::Router::RouteSet(Symbol), path : String) : Nil
  reference = router.find(path)
  {router.find_best(path), router.find_span(path)}.each do |result|
    result.found?.should eq reference.found?
    result.payload?.should eq reference.payload?
    result.params.should eq reference.params
  end
end

# RFC 3986 section 3.3 permits the segments. These storage thresholds are Amber's.
describe "glob tail storage" do
  it "keeps the captured prefix when tail segment 65 moves off the stack" do
    router = build { add "/get/*path/tail", :one }
    compare_glob_matches(router, "/get/tail")
    router.find("/get/tail").found?.should be_false
    router.find_span("/get/first/tail")["path"].should eq "first"
    {63_u8, 64_u8, 65_u8, 66_u8}.each do |depth|
      tail = "start#{depth}/" + "s/" * (depth - 2) + "end"
      router.add("/get/*path/#{tail}", :long)
      path = "/get/first/second/#{tail}"
      compare_glob_matches(router, path)
      router.find_span(path)["path"].should eq "first/second"
      router.find_span("/get/first/tail")["path"].should eq "first"
    end
  end

  it "preserves earlier and new fixed words as the 33rd disables filtering" do
    router = build
    34_u8.times do |index|
      router.add("/get/*path/w#{index}", :word)
      next if 0 < index < 30
      {"w0", "w#{index}", "absent"}.each do |word|
        path = "/get/keep/#{word}"
        compare_glob_matches(router, path)
        router.find_span(path).found?.should eq(word != "absent")
      end
    end
  end

  it "filters a tail by its one rule" do
    rule = Amber::Router::ParamConstraints::NUMERIC.with_length(1)
    router = build { add "/get/*path/r0/:number0", :number, {"number0" => rule} }
    {"/get/keep/r0/7", "/get/keep/r0/x", "/get/keep/r0/77"}.each do |path|
      compare_glob_matches(router, path)
    end
    router.find_span("/get/keep/r0/7")["path"].should eq "keep"
    router.find_span("/get/keep/r0/7")["number0"].should eq "7"
    router.find_span("/get/keep/r0/x").found?.should be_false
    router.find_span("/get/keep/r0/77").found?.should be_false
  end

  it "agrees across the ninth filtered rule, 512 verdict bits and seventeenth remembered rule" do
    router = build
    # Register the first rule at distance 33 and the last at 32.
    # With 16 remembered rules the two verdict indexes are 512 and 511.
    suffix = "/s" * 31
    first = Amber::Router::ParamConstraints::NUMERIC.with_length(1)
    router.add("/get/*path/long/:lead#{suffix}/end", :lead, {lead: first})
    18_u8.times do |index|
      width = index + 1
      rule = Amber::Router::ParamConstraints::NUMERIC.with_length(width.to_i)
      router.add("/get/*path/r#{index}/:number#{index}", :number, {"number#{index}" => rule})
      if width == 16
        router.add("/get/*path/edge/:edge#{suffix}", :edge, {edge: rule})
        edge = "/get/kept/edge/" + "8" * 16 + suffix
        compare_glob_matches(router, edge)
        router.find_span(edge)["edge"].should eq "8" * 16
        router.find_span("/get/kept/edge/x#{suffix}").found?.should be_false
        beyond = "/get/kept/long/1#{suffix}/end"
        compare_glob_matches(router, beyond)
        router.find_span(beyond)["lead"].should eq "1"
        router.find_span("/get/kept/long/x#{suffix}/end").found?.should be_false
      end
      # Width 1 is the smallest valid filter: one rule, shared with the lead
      # route, asked across two route lengths.
      next unless {1, 7, 8, 9, 10, 15, 16, 17, 18}.includes?(width)
      path = "/get/keep/r#{index}/" + "7" * width
      compare_glob_matches(router, path)
      router.find_span(path)["path"].should eq "keep"
      router.find_span(path)["number#{index}"].should eq "7" * width
      router.find_span(path + "x").found?.should be_false
      router.find_span("/get/first/r0/7")["path"].should eq "first"
    end
  end
end
