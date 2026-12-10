require "../../spec_helper"

# Allocation per request on the paths every request takes. Each spec loads
# its code path once, then measures 64 requests in one block, so a collector
# refilling its free lists mid-block cannot decide the result.
describe "Request path allocation" do
  describe "HTTP::Request#query_params" do
    it "scans no buffer for a request without a query string" do
      HTTP::Request.new("GET", "/notes/1").query_params
      list_of_requests = Array.new(64) { HTTP::Request.new("GET", "/notes/1") }

      allocated = bytes_allocated_by do
        list_of_requests.each(&.query_params)
      end
      # A 4 KiB scan buffer per request would cost over 256 KiB here.
      allocated.should be < 64_u64 * 1_024
    end

    it "keeps its scan buffer off the heap for a short query string" do
      HTTP::Request.new("GET", "/notes?page=2&sort=title").query_params
      list_of_requests = Array.new(64) { HTTP::Request.new("GET", "/notes?page=2&sort=title") }

      allocated = bytes_allocated_by do
        list_of_requests.each(&.query_params)
      end
      allocated.should be < 64_u64 * 2_048
    end

    it "checks the query string after the URI has been parsed" do
      config = Amber::Configuration::ParamsConfig.new
      config.max_params = 1
      request = HTTP::Request.new("GET", "/notes?a=1&b=2")
      request.uri
      request.param_budget = Amber::Router::Parsers::ParamBudget.new(config)

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) { request.query_params }
    end

    it "leaves the fragment out of the limit scan, before and after the URI is parsed" do
      config = Amber::Configuration::ParamsConfig.new
      config.max_params = 1
      {"/notes?a=1#b=2&c=3", "/notes?#a=1&b=2", "/notes?", "/notes#a=1&b=2"}.each do |target|
        {false, true}.each do |parse_uri_first|
          request = HTTP::Request.new("GET", target)
          request.uri if parse_uri_first
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(config)
          request.query_params.size.should be <= 1
        end
      end
    end

    # `;` no longer separates pairs (WHATWG URL Standard, section 5.1), so
    # `a` keeps `;b=A`; the fragment is still left out.
    it "reads the pairs split on & only, fragment excluded" do
      request = HTTP::Request.new("GET", "/notes?a=1+2;b=%41&flag#frag=x")
      request.query_params.to_a.should eq [{"a", "1 2;b=A"}, {"flag", ""}]
    end
  end

  describe "Amber::Router::Router#match_by_request" do
    # "GETs" is checked to its last letter and then matches no route, so the
    # call costs the empty result it returns and whatever the check costs.
    # The collector counts small objects by the block, so two equal runs can
    # read a few KiB apart; an iterator per call would add 80,000 bytes.
    it "checks the request method's letters without allocating" do
      router = Amber::Router::Router.new
      request = HTTP::Request.new("GETs", "/notes/1")
      router.match_by_request(request)
      empty_results = bytes_allocated_by do
        1_000.times { Amber::Router::RoutedResult(Amber::Route).new(nil) }
      end
      found = 0
      allocated = bytes_allocated_by do
        1_000.times { found += 1 if router.match_by_request(request).found? }
      end
      found.should eq 0
      allocated.should be < empty_results + 1_000_u64 * 40
    end
  end

  describe "Amber::Router::Parsers::ParamBudget#read_document" do
    it "returns a small body straight from its scratch buffer" do
      budget = Amber::Router::Parsers::ParamBudget.new(Amber::Configuration::ParamsConfig.new)
      body = %({"request_id":"01J8Z3M5N70000000000421987","quantity":7,"tags":["mobile","priority"]})
      budget.read_document(IO::Memory.new(body))
      list_of_bodies = Array.new(64) { IO::Memory.new(body) }

      allocated = bytes_allocated_by do
        list_of_bodies.each { |io| budget.read_document(io).should eq body }
      end
      # The result string alone is about 112 bytes; a growing IO::Memory
      # added about 660 more per body.
      allocated.should be < 64_u64 * 256
    end

    it "reads a body of exactly the scratch size, and one byte more, intact" do
      budget = Amber::Router::Parsers::ParamBudget.new(Amber::Configuration::ParamsConfig.new)
      {8_191, 8_192, 8_193, 16_384, 16_385}.each do |size|
        body = String.build { |io| size.times { |index| io << ('a' + index % 26) } }
        budget.read_document(IO::Memory.new(body)).should eq body
      end
    end
  end

  describe "Amber::Schema::Parser::ParserRegistry.get" do
    it "reads the media type the way split, strip and downcase did" do
      registry = Amber::Schema::Parser::ParserRegistry
      registry.get("Application/JSON; charset=utf-8").should eq "json"
      registry.get(" application/cbor ").should eq "cbor"
      registry.get(" text/json ;q=1").should eq "json"
      registry.get("application/x-unknown").should be_nil
    end

    it "lowercases a media type whose capital letters are not ASCII" do
      registry = Amber::Schema::Parser::ParserRegistry
      registry.register("application/x-ölist", "json")
      registry.get("application/x-Ölist").should eq "json"
      registry.get("APPLICATION/X-ÖLIST; charset=utf-8").should eq "json"
    end

    it "looks up a bare lowercase media type without allocating" do
      registry = Amber::Schema::Parser::ParserRegistry
      registry.get("application/json")
      found = 0
      allocated = bytes_allocated_by do
        64.times { found += 1 if registry.get("application/json") }
      end
      found.should eq 64
      allocated.should eq 0
    end
  end

  describe "Amber::Router::File.retry_leftover_deletions" do
    it "allocates nothing when no deletion is waiting" do
      Amber::Router::File.retry_leftover_deletions
      allocated = bytes_allocated_by do
        64.times { Amber::Router::File.retry_leftover_deletions }
      end
      allocated.should eq 0
    end
  end

  describe "Amber::Support::TextFormats.loose_email?" do
    it "checks an address without allocating" do
      Amber::Support::TextFormats.loose_email?("performance@example.com")
      matches = 0
      allocated = bytes_allocated_by do
        64.times { matches += 1 if Amber::Support::TextFormats.loose_email?("performance@example.com") }
      end
      matches.should eq 64
      allocated.should eq 0
    end
  end
end
