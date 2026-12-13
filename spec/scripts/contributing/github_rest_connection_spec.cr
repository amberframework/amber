require "spec"
require "../../../scripts/contributing/github_rest_connection"

describe Contributing::GithubRestConnection do
  describe "#record_allowance" do
    it "replaces the allowance after each response including a header with different capitalization" do
      connection = Contributing::GithubRestConnection.new("example/caller", "fixture")
      connection.remaining_requests.should eq 0_u32
      connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "35"})
      connection.remaining_requests.should eq 35_u32
      connection.record_allowance(HTTP::Headers{"x-ratelimit-remaining" => "34"})
      connection.remaining_requests.should eq 34_u32
    end

    context "at the boundary: an unsigned remaining count" do
      it "accepts zero and the UInt32 maximum" do
        connection = Contributing::GithubRestConnection.new("example/caller", "fixture")
        connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "4294967295"})
        connection.remaining_requests.should eq 4_294_967_295_u32
        connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "0"})
        connection.remaining_requests.should eq 0_u32
      end
    end

    context "just past the boundary: an invalid count" do
      it "resets the previous allowance for an absent, empty, malformed, negative or oversized header" do
        connection = Contributing::GithubRestConnection.new("example/caller", "fixture")
        ["", "many", "-1", "4294967296"].each do |invalid|
          connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "35"})
          connection.remaining_requests.should eq 35_u32
          connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => invalid})
          connection.remaining_requests.should eq 0_u32
          (connection.remaining_requests >= 35_u32).should be_false
        end
        connection.record_allowance(HTTP::Headers{"X-RateLimit-Remaining" => "35"})
        connection.record_allowance(HTTP::Headers.new)
        connection.remaining_requests.should eq 0_u32
      end
    end
  end
end

describe Contributing::Github::AssigneeRequest do
  it "encodes the GitHub assignees array for assignment and removal" do
    request = Contributing::Github::AssigneeRequest.new("caller-lead")
    request.to_json.should eq %({"assignees":["caller-lead"]})
  end
end
