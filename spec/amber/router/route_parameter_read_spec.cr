require "../../spec_helper"

private alias ParameterMatch = Amber::Router::RoutedResult(Amber::Route)

describe Amber::Router::Params do
  it "reads a single capture without building a parameter table" do
    request = HTTP::Request.new("GET", "/user/00000042")
    params = request.params
    list_of_matches = Array.new(2_048) do
      candidate = ParameterMatch.new(nil)
      candidate.capture("id", "/user/00000042", 6, 8)
      candidate
    end
    request.matching_candidate(list_of_matches.first) { params[:id].should eq "00000042" }
    found = 0_u16
    allocated = bytes_allocated_by do
      list_of_matches.each do |candidate|
        request.matching_candidate(candidate) do
          found += 1_u16 if params[:id] == "00000042"
        end
      end
    end
    found.should eq 2_048_u16
    allocated.should be < 2_048_u64 * 96_u64
  end

  it "answers from the current match before, during and after an override" do
    request = HTTP::Request.new("GET", "/user/7?id=query&id=last")
    params = request.params
    outer = ParameterMatch.new(nil)
    outer.capture("id", "a%2fb", 0, 5)
    request.matching_candidate(outer) do
      params[:id].should eq "a%2Fb"
      params.fetch_all("id").should eq ["a%2Fb"]
      inner = ParameterMatch.new(nil)
      request.matching_candidate(inner) do
        params[:id].should eq "query"
        params.fetch_all(:id).should eq ["query", "last"]
        inner["id"] = ""
        params["id"].should eq ""
        inner["second"] = "next"
        params.fetch_all(:id).should eq [""]
        inner.params["id"] = "changed"
        params[:id].should eq "changed"
        inner.params.delete("id")
        params.fetch_all(:id).should eq ["query", "last"]
      end
      params.fetch_all(:id).should eq ["a%2Fb"]
    end
  end

  it "agrees with the materialized match for every ordered subset of four keys" do
    request = HTTP::Request.new("GET", "/")
    params = request.params
    list_of_keys = %w[id group region tag]
    5_u8.times do |size|
      # `each_permutation` takes a signed size, because it counts down past zero itself.
      list_of_keys.each_permutation(size.to_i32) do |ordered_keys|
        candidate = ParameterMatch.new(nil)
        ordered_keys.each { |key| candidate[key] = "value-#{key}" }
        request.matching_candidate(candidate) do
          list_of_keys.each do |key|
            expected = ordered_keys.includes?(key) ? "value-#{key}" : nil
            params[key]?.should eq expected
            params.fetch_all(key).should eq(expected ? [expected] : [] of String)
          end
          list_of_keys.each { |key| params[key]?.should eq candidate.params[key]? }
        end
      end
    end
    request.matching_candidate(ParameterMatch.new(nil)) do
      error = expect_raises(Amber::Exceptions::Validator::InvalidParam) { params[:id] }
      error.message.should eq "The id param was not found, make sure is typed correctly."
    end
  end
end
