require "../spec_helper"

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
end
