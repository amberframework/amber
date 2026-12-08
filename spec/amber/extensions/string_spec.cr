require "../../spec_helper"

module Amber::Extensions
  describe String do
    it "returns true on valid email address" do
      "info@burakdemirtas.org".email?.should eq(true)
      "info@crystal-lang.com".email?.should eq(true)
      "test@mail.co".email?.should eq(true)
    end

    it "returns true on valid domain name" do
      "amberci.io".domain?.should eq(true)
      "www.amberci.com".domain?.should eq(true)
      "www.amber-crystal.com".domain?.should eq(true)
    end

    it "returns true for valid URI" do
      "https://www.crystal-lang.com/".url?.should eq(true)
      "https://crystal-lang.com/api/".url?.should eq(true)
      "https://crystal-lang.org/docs/overview/http_server.html".url?.should eq(true)
      "https://crystal-lang.org/?page=demo&id=17".url?.should eq(true)
    end

    it "returns true for valid ALPHA characters" do
      "WeLoveCrystal".alpha?.should eq(true)
      "İzniBurakDemirtaş".alpha?("tr-TR").should eq(true)
    end

    it "returns true for valid ALPHA NUMERIC characters" do
      "Burak17".alphanum?.should eq(true)
      "İzni17Burak25Demirtaş".alphanum?("tr-TR").should eq(true)
    end

    it "returns true for NUMERIC characters" do
      "789716398719378213".numeric?.should eq(true)
      "a79837129879".numeric?.should eq(false)
    end

    it "returns true for all lowercase string" do
      "izniburak".lower?.should eq(true)
      "Crystal".lower?.should eq(false)
    end
    it "returns true for all uppercase string" do
      "BURAK".upper?.should eq(true)
      "CRySTaL".upper?.should eq(false)
    end

    it "returns true for valid HEX color" do
      "#f0f".hex_color?.should eq(true)
      "#a1b2c3".hex_color?.should eq(true)
    end

    it "returns true for valid hexa decimal number" do
      "0x17b".hex?.should eq(true)
      "0acdadecf822eeff32aca58".hex?.should eq(true)
      "8DABF30C".hex?.should eq(true)
    end

    it "returns true for locale phone number format" do
      "5066072221".phone?("tr-TR").should eq(true)
      "05066072221".phone?("tr-TR").should eq(true)
      "+905066072221".phone?("tr-TR").should eq(true)
    end

    it "returns true for valid time string" do
      "13:45:30".time_string?.should eq(true)
    end

    it "returns true for base64 string" do
      "d2UgbG92ZSBjcnlzdGFsIQ==".base64?.should eq(true)
    end

    it "returns true for valid MD5 hash string" do
      "39109a5bb10ccb7aff1313d369804b74".md5?.should eq(true)
    end

    describe "#ipv6?" do
      it "returns true for valid IPv6 addresses" do
        "::1".ipv6?.should be_true
        "2001:db8::1".ipv6?.should be_true
        "2001:0db8:85a3:0000:0000:8a2e:0370:7334".ipv6?.should be_true
      end

      context "at the boundary: compressed, link-local, and IPv4-mapped forms" do
        it "accepts the unspecified address, zone identifiers, and IPv4-mapped addresses" do
          "::".ipv6?.should be_true
          "fe80::1%eth0".ipv6?.should be_true
          "::ffff:192.0.2.1".ipv6?.should be_true
        end
      end

      context "just past the boundary: non-IPv6 inputs" do
        it "rejects credit card numbers, IPv4 addresses, and malformed IPv6 strings" do
          "4111111111111111".ipv6?.should be_false
          "127.0.0.1".ipv6?.should be_false
          "1:2:3:4:5:6:7:8:9".ipv6?.should be_false
          "1::2::3".ipv6?.should be_false
          "".ipv6?.should be_false
        end
      end
    end

    describe "#excludes?" do
      it "returns true when the substring is absent" do
        "hello".excludes?("xyz").should be_true
        "hello".excludes?('z').should be_true
      end

      context "at the boundary: exact and empty substrings" do
        it "returns false when the string matches itself or an empty substring" do
          "hello".excludes?("hello").should be_false
          "".excludes?("").should be_false
          "hello".excludes?("").should be_false
        end
      end

      context "just past the boundary: present substrings and characters" do
        it "returns false when the substring or character is present" do
          "hello".excludes?("ell").should be_false
          "hello".excludes?('e').should be_false
        end
      end
    end
  end
end
