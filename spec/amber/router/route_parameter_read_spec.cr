require "../../spec_helper"

private alias ParameterMatch = Amber::Router::RoutedResult(Amber::Route)

private def match_of_one_capture : ParameterMatch
  candidate = ParameterMatch.new(nil)
  candidate.capture("id", "/user/00000042", 6, 8)
  candidate
end

# The bytes that the first read of each of 2,048 matches takes. The block gets
# the parameters of the current match and tells whether it found the capture.
private def bytes_of_first_reads(& : Amber::Router::Params -> Bool) : UInt64
  request = HTTP::Request.new("GET", "/user/00000042")
  params = request.params
  request.matching_candidate(match_of_one_capture) { (yield params).should be_true }
  list_of_matches = Array.new(2_048) { match_of_one_capture }
  found = 0_u16
  allocated = bytes_allocated_by do
    list_of_matches.each do |candidate|
      request.matching_candidate(candidate) { found += 1_u16 if yield params }
    end
  end
  found.should eq 2_048_u16
  allocated
end

describe Amber::Router::Params do
  describe "#[]? and #fetch_all" do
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
          params.fetch_all(:id).should eq [""]
          inner["second"] = "next"
          params["id"].should eq ""
          params.fetch_all(:id).should eq [""]
          inner.params["id"] = "changed"
          params[:id].should eq "changed"
          params.fetch_all(:id).should eq ["changed"]
          inner.params.delete("id")
          params[:id].should eq "query"
          params.fetch_all(:id).should eq ["query", "last"]
        end
        params[:id].should eq "a%2Fb"
        params.fetch_all(:id).should eq ["a%2Fb"]
      end
    end

    context "at the boundary: from no key to four keys, and one capture" do
      it "reads one capture with #[]? without building a parameter table" do
        bytes_of_first_reads { |params| params[:id]? == "00000042" }.should be < 2_048_u64 * 96_u64
      end

      # The budget holds the returned array beside the decoded value.
      it "reads one capture with #fetch_all without building a parameter table" do
        bytes_of_first_reads { |params| params.fetch_all(:id).first? == "00000042" }.should be < 2_048_u64 * 144_u64
      end

      it "agrees with the table of the match for every ordered subset of four keys" do
        request = HTTP::Request.new("GET", "/")
        params = request.params
        list_of_keys = %w[id group region tag]
        5_u8.times do |size|
          # `each_permutation` takes a signed size, because it counts down past zero itself.
          list_of_keys.each_permutation(size.to_i32) do |ordered_keys|
            candidate = ParameterMatch.new(nil)
            ordered_keys.each { |key| candidate[key] = "value-#{key}" }
            request.matching_candidate(candidate) do
              rule = "Rule: a single read agrees with the table. The match holds #{ordered_keys}"
              list_of_keys.each do |key|
                expected = ordered_keys.includes?(key) ? "value-#{key}" : nil
                single, all = params[key]?, params.fetch_all(key)
                single.should eq(expected), "#{rule}; #[]?(#{key.inspect}) gave #{single.inspect}"
                all.should eq(expected ? [expected] : [] of String), "#{rule}; #fetch_all(#{key.inspect}) gave #{all}"
              end
              list_of_keys.each do |key|
                single, from_table = params[key]?, candidate.params[key]?
                single.should eq(from_table), "#{rule}; #[]?(#{key.inspect}) gave #{single.inspect}, the table #{from_table.inspect}"
              end
            end
          end
        end
      end
    end

    context "just past the boundary: no source has the key" do
      it "gives nil and an empty list, and #[] raises" do
        request = HTTP::Request.new("GET", "/")
        request.matching_candidate(ParameterMatch.new(nil)) do
          request.params[:id]?.should be_nil
          request.params.fetch_all(:id).should eq [] of String
          error = expect_raises(Amber::Exceptions::Validator::InvalidParam) { request.params[:id] }
          error.message.should eq "The id param was not found, make sure is typed correctly."
        end
      end
    end
  end
end
