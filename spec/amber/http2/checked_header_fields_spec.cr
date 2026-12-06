require "../../spec_helper"

describe HTTP::Headers do
  describe "#add_field_checked_by_http2_core" do
    it "gives the headers #add gives: a new key, a repeat of one value, a repeat of several, a key differing in case" do
      list_of_fields = [{"accept", "text/html"}, {"x-trace", "a"}, {"accept", "*/*"},
                        {"accept", "text/plain"}, {"X-Trace", "b"}, {"via", "1.1 proxy"}]
      checked = HTTP::Headers.new
      added = HTTP::Headers.new
      list_of_fields.each do |(name, value)|
        checked.add_field_checked_by_http2_core(name, value)
        added.add(name, value)
      end
      checked.should eq added
      checked.to_a.should eq added.to_a
      checked.get("Accept").should eq ["text/html", "*/*", "text/plain"]
      checked.get("x-trace").should eq ["a", "b"]
      checked["Via"].should eq "1.1 proxy"
    end

    it "hands a pseudo-header name to #add, which refuses it" do
      expect_raises(ArgumentError) do
        HTTP::Headers.new.add_field_checked_by_http2_core(":path", "/")
      end
    end
  end
end
