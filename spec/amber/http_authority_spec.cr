require "../spec_helper"

# A request whose Host field holds *value* as given, unchecked, as the HTTP/2
# core stores a field it validated (`HTTP::Headers#[]=` refuses control bytes
# and characters above U+00FF before any constraint could see them).
private def request_with_raw_host(value : String) : HTTP::Request
  headers = HTTP::Headers.new
  headers.add_field_checked_by_http2_core("Host", value)
  HTTP::Request.new("GET", "/", headers)
end

describe Amber::HTTPAuthority do
  describe ".normalized" do
    it "preserves a DNS authority with an explicit port" do
      Amber::HTTPAuthority.normalized("Example.com:443").should eq("Example.com:443")
    end

    context "at the boundary: the port is omitted, empty, or within 0 through 65535" do
      it "preserves an omitted port and removes an empty port delimiter" do
        Amber::HTTPAuthority.normalized("example.com").should eq("example.com")
        Amber::HTTPAuthority.normalized("example.com:").should eq("example.com")
        Amber::HTTPAuthority.normalized("[2001:DB8::1]").should eq("[2001:DB8::1]")
        Amber::HTTPAuthority.normalized("[2001:DB8::1]:").should eq("[2001:DB8::1]")
      end

      it "preserves ports 0, 1, and 65535" do
        Amber::HTTPAuthority.normalized("example.com:0").should eq("example.com:0")
        Amber::HTTPAuthority.normalized("example.com:1").should eq("example.com:1")
        Amber::HTTPAuthority.normalized("[2001:DB8::1]:65535").should eq("[2001:DB8::1]:65535")
      end
    end

    context "just past the boundary: the port is too large, the delimiter is doubled, or the host is absent" do
      it "refuses normalization above port 65535" do
        Amber::HTTPAuthority.normalized("example.com:65536").should be_nil
        Amber::HTTPAuthority.normalized("[2001:DB8::1]:65536").should be_nil
      end

      it "refuses normalization for extra delimiters and missing hosts" do
        Amber::HTTPAuthority.normalized("example.com::1").should be_nil
        Amber::HTTPAuthority.normalized("example.com:80:").should be_nil
        Amber::HTTPAuthority.normalized("[2001:DB8::1]::1").should be_nil
        Amber::HTTPAuthority.normalized(":1").should be_nil
        Amber::HTTPAuthority.normalized("").should be_nil
      end
    end
  end

  describe ".hostname" do
    it "extracts the exact DNS hostname from an authority with a port" do
      Amber::HTTPAuthority.hostname("Example.com:443").should eq("Example.com")
    end

    context "at the boundary: the port is omitted, empty, or within 0 through 65535" do
      it "extracts DNS names and unbracketed IPv6 literals with omitted or empty ports" do
        Amber::HTTPAuthority.hostname("Example.com").should eq("Example.com")
        Amber::HTTPAuthority.hostname("Example.com:").should eq("Example.com")
        Amber::HTTPAuthority.hostname("[2001:DB8::1]").should eq("2001:DB8::1")
        Amber::HTTPAuthority.hostname("[2001:DB8::1]:").should eq("2001:DB8::1")
      end

      it "extracts the hostname with ports 0, 1, and 65535" do
        Amber::HTTPAuthority.hostname("Example.com:0").should eq("Example.com")
        Amber::HTTPAuthority.hostname("Example.com:1").should eq("Example.com")
        Amber::HTTPAuthority.hostname("[2001:DB8::1]:65535").should eq("2001:DB8::1")
      end
    end

    context "just past the boundary: the port is too large, the delimiter is doubled, or the host is absent" do
      it "returns no hostname above port 65535" do
        Amber::HTTPAuthority.hostname("example.com:65536").should be_nil
        Amber::HTTPAuthority.hostname("[2001:DB8::1]:65536").should be_nil
      end

      it "returns no hostname for extra delimiters and missing hosts" do
        Amber::HTTPAuthority.hostname("example.com::1").should be_nil
        Amber::HTTPAuthority.hostname("[::1]:80:").should be_nil
        Amber::HTTPAuthority.hostname("[2001:DB8::1]::1").should be_nil
        Amber::HTTPAuthority.hostname(":1").should be_nil
        Amber::HTTPAuthority.hostname("").should be_nil
      end
    end
  end

  describe ".valid_connect_target?" do
    it "accepts a DNS authority with an explicit destination port" do
      Amber::HTTPAuthority.valid_connect_target?("example.com:443").should be_true
    end

    context "at the boundary: the explicit destination port is 1 or 65535" do
      it "accepts both endpoints for DNS names and bracketed IPv6 literals" do
        Amber::HTTPAuthority.valid_connect_target?("example.com:1").should be_true
        Amber::HTTPAuthority.valid_connect_target?("example.com:65535").should be_true
        Amber::HTTPAuthority.valid_connect_target?("[2001:DB8::1]:1").should be_true
        Amber::HTTPAuthority.valid_connect_target?("[2001:DB8::1]:65535").should be_true
      end
    end

    context "just past the boundary: the target lacks a host or an explicit service port" do
      it "requires explicit CONNECT port digits" do
        Amber::HTTPAuthority.valid_connect_target?("example.com").should be_false
        Amber::HTTPAuthority.valid_connect_target?("example.com:").should be_false
        Amber::HTTPAuthority.valid_connect_target?("[2001:DB8::1]").should be_false
        Amber::HTTPAuthority.valid_connect_target?("[2001:DB8::1]:").should be_false
      end

      it "refuses CONNECT service ports 0 and 65536" do
        Amber::HTTPAuthority.valid_connect_target?("example.com:0").should be_false
        Amber::HTTPAuthority.valid_connect_target?("example.com:65536").should be_false
        Amber::HTTPAuthority.valid_connect_target?("[2001:DB8::1]:0").should be_false
        Amber::HTTPAuthority.valid_connect_target?("[2001:DB8::1]:65536").should be_false
      end

      it "refuses CONNECT extra delimiters and missing hosts" do
        Amber::HTTPAuthority.valid_connect_target?("example.com::1").should be_false
        Amber::HTTPAuthority.valid_connect_target?("example.com:80:").should be_false
        Amber::HTTPAuthority.valid_connect_target?("[2001:DB8::1]::1").should be_false
        Amber::HTTPAuthority.valid_connect_target?(":1").should be_false
        Amber::HTTPAuthority.valid_connect_target?("").should be_false
      end
    end
  end

  # The one host route constraints compare (#2005).
  describe ".comparable_hostname" do
    it "gives the hostname of a plain Host field" do
      request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com"})
      Amber::HTTPAuthority.comparable_hostname(request).should eq "example.com"
    end

    context "at the boundary: one valid Host field in any case, padded, with a port" do
      { {"Example.COM", "example.com"}, {" \tAPI.example.com:65535\t ", "api.example.com"}, {"[FE80::1]:0", "fe80::1"},
       {"example.com:", "example.com"}, {"V1.ab:443", "v1.ab"}, {"AZ.example.com", "az.example.com"},
       {"~.example.com", "~.example.com"} }.each do |field, hostname|
        it "gives #{hostname.inspect} for #{field.inspect}" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
          Amber::HTTPAuthority.comparable_hostname(request).should eq hostname
          request.headers["Host"].should eq field
        end
      end
    end

    context "just past the boundary: no Host, two, or an invalid one" do
      {"", " \t ", "example.com:65536", "exa mple.com", "example.com\t:443", "[::1", "[fe80::1%eth0]"}.each do |field|
        it "gives nil for #{field.inspect}" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
          Amber::HTTPAuthority.comparable_hostname(request).should be_nil
        end
      end

      # RFC 3986 §3.2.2 and the character-class edges: a byte outside the
      # registered-name set is refused before any lowercasing, and only A-Z
      # fold (the Kelvin sign U+212A never becomes "k").
      {"\u0000x.test", "\u0001x.test", "x\u001F.test", "x\u007F.test", "\u0080x.test", "\u00E9.example.com",
       "\u212A.example.com", String.new(Bytes[0x61, 0xFF, 0x2E, 0x74])}.each do |field|
        it "gives nil for the character-class edge #{field.inspect}" do
          Amber::HTTPAuthority.comparable_hostname(request_with_raw_host(field)).should be_nil
        end
      end

      it "gives nil without a Host field" do
        Amber::HTTPAuthority.comparable_hostname(HTTP::Request.new("GET", "/")).should be_nil
      end

      it "gives nil for two Host fields that agree" do
        headers = HTTP::Headers{"Host" => "example.com"}
        headers.add("Host", "example.com")
        Amber::HTTPAuthority.comparable_hostname(HTTP::Request.new("GET", "/", headers)).should be_nil
      end
    end
  end

  # The host `Constraints::Subdomain` reads (#2005).
  describe ".comparable_registered_name" do
    it "gives the lowercase registered name of a padded, ported field" do
      request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => " API.Example.com:443\t"})
      Amber::HTTPAuthority.comparable_registered_name(request).should eq "api.example.com"
    end

    context "at the boundary: a registered name in any ASCII case" do
      { {"a", "a"}, {"Z.example.com:0", "z.example.com"}, {"~.example.com:65535", "~.example.com"},
       {"256.0.0.1", "256.0.0.1"}, {"127.0.0.1.example", "127.0.0.1.example"},
       {"0.0.0", "0.0.0"}, {"01.2.3.4", "01.2.3.4"} }.each do |field, name|
        it "gives #{name.inspect} for #{field.inspect}" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
          Amber::HTTPAuthority.comparable_registered_name(request).should eq name
        end
      end
    end

    context "just past the boundary: an IP literal, an IPv4 address or an invalid field" do
      {"[::1]", "[FE80::1]:443", "[v1.api]", "[V1.api]:443", "127.0.0.1", "127.0.0.1:80", "0.0.0.0", "255.255.255.255",
       "example.com:65536", ""}.each do |field|
        it "gives nil for #{field.inspect}" do
          request = HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => field})
          Amber::HTTPAuthority.comparable_registered_name(request).should be_nil
        end
      end
    end
  end
end
