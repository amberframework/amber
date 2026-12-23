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

    it "hands a pseudo-header name to #add, so it is refused exactly when #add refuses it" do
      # Crystal 1.20's #add takes any name; later versions refuse a non-token.
      added = HTTP::Headers.new
      add_error = begin
        added.add(":path", "/")
        nil
      rescue error : ArgumentError
        error
      end
      checked = HTTP::Headers.new
      if add_error
        expect_raises(ArgumentError, "Invalid header name") { checked.add_field_checked_by_http2_core(":path", "/") }
      else
        checked.add_field_checked_by_http2_core(":path", "/").should eq added
      end
    end
  end
end
