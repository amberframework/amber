require "../../../spec_helper"

module Amber::Router::Constraints
  describe Host do
    describe "#matches?" do
      it "matches when host header matches exactly" do
        constraint = Host.new("example.com")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com"})
        constraint.matches?(request).should be_true
      end

      it "matches when host header includes port" do
        constraint = Host.new("example.com")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:3000"})
        constraint.matches?(request).should be_true
      end

      context "at the boundary: an IPv6 address with an omitted port, zero or the maximum" do
        {"[::1]", "[::1]:0", "[::1]:65535"}.each do |field|
          it "matches the complete IPv6 hostname in #{field}" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            Host.new("::1").matches?(request).should be_true
            Host.new("::2").matches?(request).should be_false
            Host.new("[").matches?(request).should be_false
          end
        end
      end

      # RFC 9110 §7.2 includes the URI port grammar, which allows zero digits.
      {"example.test", "[::1]"}.each do |wire_host|
        {"", ":", ":0", ":65535"}.each do |suffix|
          it "matches a direct request for #{wire_host}#{suffix} without changing its fields" do
            field = "#{wire_host}#{suffix}"
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            hostname = wire_host == "[::1]" ? "::1" : wire_host
            Host.new(hostname).matches?(request).should be_true
            Host.new("elsewhere.test").matches?(request).should be_false
            request.headers["Host"].should eq field
          end
        end

        {"::", ":80:", ":65536", ":-1", ":nondecimal"}.each do |suffix|
          it "refuses invalid direct authority #{wire_host}#{suffix}" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "#{wire_host}#{suffix}"})
            hostname = wire_host == "[::1]" ? "::1" : wire_host
            Host.new(hostname).matches?(request).should be_false
          end
        end
      end

      context "just past the boundary: a second Host line" do
        it "refuses repeated Host fields even when the first matches" do
          headers = HTTP::Headers{"Host" => "example.test:"}
          headers.add("Host", "example.test:")
          request = HTTP::Request.new("GET", "/", headers)
          Host.new("example.test").matches?(request).should be_false
        end
      end

      # RFC 3986 §3.2.2: a host is case-insensitive (#2005).
      context "at the boundary: letter case of the host" do
        {"Example.com", "EXAMPLE.COM", "example.com:8080", " \texample.com\t ", "eXample.com:"}.each do |field|
          it "matches #{field.inspect} against a lowercase hostname" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            Host.new("example.com").matches?(request).should be_true
            request.headers["Host"].should eq field
          end
        end

        it "lowercases a hostname configured in mixed case" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com"})
          Host.new("Example.COM").matches?(request).should be_true
        end

        it "matches an IPv6 literal written in uppercase" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "[FE80::1]:443"})
          Host.new("fe80::1").matches?(request).should be_true
          Host.new("FE80::1").matches?(request).should be_true
          Host.new("fe80::2").matches?(request).should be_false
        end

        it "refuses another IPv6 literal in any case" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "[fe80::2]"})
          Host.new("fe80::1").matches?(request).should be_false
          Host.new("FE80::1").matches?(request).should be_false
        end

        it "folds only ASCII letters of a configured hostname" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "k.example.com"})
          Host.new("\u212A.example.com").matches?(request).should be_false
          Host.new("K.example.com").matches?(request).should be_true
        end
      end

      context "just past the boundary: a different host in any case" do
        {"example.org", "EXAMPLE.ORG", "example.com.evil", "xexample.com"}.each do |field|
          it "refuses #{field.inspect}" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            Host.new("Example.com").matches?(request).should be_false
          end
        end
      end

      it "does not match when host differs" do
        constraint = Host.new("example.com")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "other.com"})
        constraint.matches?(request).should be_false
      end

      it "does not match when no host header" do
        constraint = Host.new("example.com")
        request = HTTP::Request.new("GET", "/")
        constraint.matches?(request).should be_false
      end

      # RFC 9112 §5.1. Direct constraints see the original field, before request-loop trimming.
      context "at the boundary: optional whitespace around a direct Host field" do
        { {" \texample.test:443\t ", "example.test"}, {"\t [::1]:65535 \t", "::1"} }.each do |field, hostname|
          it "matches the padded authority for #{hostname} and preserves its field" do
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
            request.headers["Host"].should eq field
            Host.new(hostname).matches?(request).should be_true
            Host.new("elsewhere.test").matches?(request).should be_false
            request.headers["Host"].should eq field
          end
        end
      end

      context "just past the boundary: whitespace within or instead of an authority" do
        it "refuses a whitespace-only field even for an empty hostname" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => " \t "})
          Host.new("").matches?(request).should be_false
        end

        it "refuses internal whitespace before the port" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.test\t:443"})
          Host.new("example.test").matches?(request).should be_false
        end
      end
    end
  end
end
