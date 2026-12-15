require "../../spec_helper"

# The one rule both protocols' responses and outputs use for a response
# `Content-Length` (RFC 9110 section 8.6, #2038; decision 0036). The
# end-to-end cases are in response_content_length_spec.cr (HTTP/1.1) and
# http2/response_body_limits_spec.cr (HTTP/2).
private def length_of(value : String) : UInt64?
  Amber::Server::InvalidContentLength.declared_length(HTTP::Headers{"Content-Length" => value})
end

private def expect_refused(value : String) : Nil
  error = expect_raises(Amber::Server::InvalidContentLength) { length_of(value) }
  error.should be_a ArgumentError
  error.field_value.should eq value
  error.message.should eq "Response Content-Length #{value.inspect} is not 1*DIGIT within UInt64 " \
                          "(RFC 9110 section 8.6); the response was not sent"
end

describe Amber::Server::InvalidContentLength do
  describe ".declared_length" do
    it "returns nil for headers without the field" do
      Amber::Server::InvalidContentLength.declared_length(HTTP::Headers.new).should be_nil
    end

    context "golden: the digits content_length= writes" do
      it "returns 5 for \"5\"" do
        length_of("5").should eq 5_u64
      end
    end

    context "at the boundary: 1*DIGIT within UInt64" do
      it "returns 0 for \"0\"" do
        length_of("0").should eq 0_u64
      end

      it "returns UInt64::MAX for \"18446744073709551615\"" do
        length_of("18446744073709551615").should eq UInt64::MAX
      end

      it "returns 7 for \"007\" (leading zeros are digits)" do
        length_of("007").should eq 7_u64
      end
    end

    context "just past the boundary: not 1*DIGIT within UInt64" do
      it "refuses \"5x\" with a message that quotes it" do
        error = expect_raises(Amber::Server::InvalidContentLength) { length_of("5x") }
        error.message.should eq "Response Content-Length \"5x\" is not 1*DIGIT within UInt64 " \
                                "(RFC 9110 section 8.6); the response was not sent"
      end

      it "refuses \" 5\", \"+5\", \"0x5\", \"5_0\", \"-1\" and \"\"" do
        {" 5", "+5", "0x5", "5_0", "-1", ""}.each { |value| expect_refused(value) }
      end

      it "refuses \"18446744073709551616\", one past UInt64::MAX" do
        expect_refused("18446744073709551616")
      end

      it "refuses \"5, 5\", two values in one field" do
        expect_refused("5, 5")
      end

      it "refuses two repeated fields, which HTTP::Headers joins as \"5,5\"" do
        headers = HTTP::Headers.new
        headers.add("Content-Length", "5")
        headers.add("Content-Length", "5")
        error = expect_raises(Amber::Server::InvalidContentLength) do
          Amber::Server::InvalidContentLength.declared_length(headers)
        end
        error.field_value.should eq "5,5"
        error.message.should eq "Response Content-Length \"5,5\" is not 1*DIGIT within UInt64 " \
                                "(RFC 9110 section 8.6); the response was not sent"
      end
    end
  end
end
