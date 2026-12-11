require "../../../spec_helper"

# application/x-www-form-urlencoded bodies and query strings split pairs on
# `&` only, as the WHATWG URL Standard's urlencoded parser does (section
# 5.1). Before this change `;` also split pairs.

private def scanned_pairs(body : String) : Array({String, String})
  list_of_pairs = [] of {String, String}
  scanner = Amber::Router::Parsers::FormScanner.new(IO::Memory.new(body), Amber::Configuration::ParamsConfig.new)
  scanner.each_pair { |key, value| list_of_pairs << {key, value} }
  list_of_pairs
end

private def form_request(body : String, target : String = "/item") : HTTP::Request
  headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
  HTTP::Request.new("POST", target, headers, body)
end

module Amber::Router::Parsers
  describe FormScanner do
    describe "#each_pair" do
      context "golden path" do
        it "reads a=1&b=2 as two pairs" do
          scanned_pairs("a=1&b=2").should eq [{"a", "1"}, {"b", "2"}]
        end
      end

      context "just past the boundary: `;` is not a separator" do
        it "reads a=1;b=2 as one pair whose value is 1;b=2" do
          scanned_pairs("a=1;b=2").should eq [{"a", "1;b=2"}]
          scanned_pairs("a=1;b=2").map(&.first).should_not contain("b")
        end

        it "keeps `;` in a key" do
          scanned_pairs("a;b=1").should eq [{"a;b", "1"}]
        end
      end

      context "at the boundary: `&` is the one separator" do
        it "reads a percent-encoded `&` as part of the value" do
          scanned_pairs("a=1%26b=2").should eq [{"a", "1&b=2"}]
        end
      end

      context "at the boundary: empty sequences (WHATWG 5.1 step 3.1)" do
        it "skips the empty pair in a=1&&b=2" do
          scanned_pairs("a=1&&b=2").should eq [{"a", "1"}, {"b", "2"}]
        end

        it "skips leading and trailing `&`" do
          scanned_pairs("&a=1&").should eq [{"a", "1"}]
        end

        it "reads a lone `=` as an empty name and an empty value" do
          scanned_pairs("=").should eq [{"", ""}]
        end

        it "reads a name with no `=` as an empty value" do
          scanned_pairs("a&b=").should eq [{"a", ""}, {"b", ""}]
        end
      end
    end
  end
end

describe HTTP::Request do
  describe "#query_params" do
    context "golden path" do
      it "reads a=1&b=2 as two pairs" do
        request = HTTP::Request.new("GET", "/item?a=1&b=2")
        request.query_params.to_h.should eq({"a" => "1", "b" => "2"})
      end
    end

    context "at the boundary: `&` separates, and an empty pair is skipped" do
      it "skips the empty pair in a=1&&b=2" do
        request = HTTP::Request.new("GET", "/item?a=1&&b=2")
        request.query_params.to_h.should eq({"a" => "1", "b" => "2"})
      end
    end

    context "just past the boundary: `;` is not a separator" do
      it "reads a=1;b=2 as one pair whose value is 1;b=2" do
        request = HTTP::Request.new("GET", "/item?a=1;b=2")
        request.query_params["a"].should eq "1;b=2"
        request.query_params["b"]?.should be_nil
      end

      it "reads a query set later with `query=` the same way" do
        request = HTTP::Request.new("GET", "/item?x=1")
        request.query_params["x"].should eq "1"
        request.query = "a=1;b=2"
        request.query_params["a"].should eq "1;b=2"
        request.query_params["x"]?.should be_nil
      end
    end
  end

  describe "#params" do
    context "golden path" do
      it "reads a single pair from a form body" do
        form_request("a=1").params["a"].should eq "1"
      end
    end

    context "at the boundary: a form body split on `&`" do
      it "reads a=1&b=2 as two pairs" do
        request = form_request("a=1&b=2")
        request.params["a"].should eq "1"
        request.params["b"].should eq "2"
      end
    end

    context "just past the boundary: `;` in a form body" do
      it "reads a=1;b=2 as one pair whose value is 1;b=2" do
        request = form_request("a=1;b=2")
        request.params["a"].should eq "1;b=2"
        request.params["b"]?.should be_nil
      end
    end
  end

  describe "#requested_method" do
    context "golden path" do
      it "takes _method=DELETE from a form body" do
        form_request("_method=DELETE").requested_method.should eq "DELETE"
      end
    end

    context "at the boundary: _method after `&`" do
      it "takes _method=DELETE from the query" do
        form_request("", "/item?a=1&_method=DELETE").requested_method.should eq "DELETE"
      end
    end

    context "just past the boundary: _method after `;`" do
      it "does not take it from the query" do
        form_request("", "/item?a=1;_method=DELETE").requested_method.should_not eq "DELETE"
      end

      it "does not take it from a form body" do
        form_request("a=1;_method=DELETE").requested_method.should_not eq "DELETE"
      end
    end
  end
end
