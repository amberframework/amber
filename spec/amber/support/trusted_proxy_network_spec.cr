require "../../spec_helper"

private def ip(address : String) : Socket::IPAddress
  Socket::IPAddress.new(address, 0)
end

private def expect_invalid_ipv4(entry : String, file : String = __FILE__, line : Int32 = __LINE__) : Nil
  Amber::Support::TrustedProxyNetwork.parse?(entry).should be_nil, file: file, line: line
  error = expect_raises(Amber::Exceptions::ConfigurationError, file: file, line: line) do
    Amber::Support::TrustedProxyNetwork.parse(entry)
  end
  error.message.should eq("server.trusted_proxies entry #{entry.inspect} is not an IP address or CIDR block"), file: file, line: line
end

module Amber::Support
  describe TrustedProxyNetwork do
    # RFC 4632 §3.1 and RFC 4291 §2.3 define the address widths.
    # Amber applies its trust policy only when the list is installed.
    describe ".parse?" do
      # RFC 4291 §2.2 represents IPv4 as four decimal octets.
      context "at the boundary: IPv4 octets" do
        it "keeps the zero network and the all-ones host distinct" do
          zero = TrustedProxyNetwork.parse("0.0.0.0/8")
          zero.includes?(ip("0.255.255.255")).should be_true
          zero.includes?(ip("1.0.0.0")).should be_false

          host = TrustedProxyNetwork.parse("255.255.255.255")
          host.includes?(ip("255.255.255.255")).should be_true
          host.includes?(ip("255.255.255.254")).should be_false
          host.includes?(ip("::ffff:255.255.255.255")).should be_true
          zero.includes?(ip("255.255.255.255")).should be_false
        end

        it "bounds allocations for a four-octet host" do
          expect_allocation_under(512_u64, "IPv4 host parse") do
            TrustedProxyNetwork.parse("255.255.255.255")
          end
        end
      end

      context "just past the boundary: IPv4 octets" do
        it "reports the exact entry for a missing, signed, padded or overflowing octet" do
          prior = TrustedProxyNetwork.parse("192.0.2.1")
          ["", "0.0.0", "0.0.0.0.0"].each do |entry|
            expect_invalid_ipv4(entry)
          end
          ["", "-1", "+1", "256", "010", "x", "999999999999999999999999"].each do |octet|
            expect_invalid_ipv4("#{octet}.0.0.1")
            expect_invalid_ipv4("1.#{octet}.0.1")
            expect_invalid_ipv4("1.0.#{octet}.1")
            expect_invalid_ipv4("1.0.0.#{octet}")
          end
          prior.includes?(ip("192.0.2.1")).should be_true
          TrustedProxyNetwork.parse("192.0.2.2").includes?(ip("192.0.2.1")).should be_false
        end
      end

      it "accepts single IPv4 and IPv6 addresses" do
        TrustedProxyNetwork.parse?("127.0.0.1").should_not be_nil
        TrustedProxyNetwork.parse?("::1").should_not be_nil
      end

      it "accepts CIDR blocks" do
        TrustedProxyNetwork.parse?("10.0.0.0/8").should_not be_nil
        TrustedProxyNetwork.parse?("fd00::/8").should_not be_nil
        TrustedProxyNetwork.parse?("0.0.0.0/0").should_not be_nil
      end

      it "rejects text that is not an address or CIDR block" do
        TrustedProxyNetwork.parse?("localhost").should be_nil
        TrustedProxyNetwork.parse?("10.0.0.0/33").should be_nil
        TrustedProxyNetwork.parse?("::1/129").should be_nil
        TrustedProxyNetwork.parse?("10.0.0.0/x").should be_nil
        TrustedProxyNetwork.parse?("").should be_nil
      end

      it "refuses a scoped IPv6 address, whose zone a peer comparison cannot check" do
        TrustedProxyNetwork.parse?("fe80::1%en0").should be_nil
        TrustedProxyNetwork.parse?("fe80::%en0/64").should be_nil
      end

      context "at the boundary: prefix lengths" do
        it "matches exactly the stated family and host at the limits" do
          TrustedProxyNetwork.parse("10.0.0.0/0").includes?(ip("255.255.255.255")).should be_true
          TrustedProxyNetwork.parse("::/0").includes?(ip("2001:db8::1")).should be_true
          v4 = TrustedProxyNetwork.parse("10.0.0.1/32")
          v4.includes?(ip("10.0.0.1")).should be_true
          v4.includes?(ip("10.0.0.0")).should be_false
          v6 = TrustedProxyNetwork.parse("2001:db8::1/128")
          v6.includes?(ip("2001:db8::1")).should be_true
          v6.includes?(ip("2001:db8::")).should be_false
        end

        it "bounds allocations at the longest prefix" do
          expect_allocation_under(1_024_u64, "IPv6 /128 parse") do
            TrustedProxyNetwork.parse("2001:db8::1/128")
          end
        end
      end

      context "just past the boundary: prefix lengths" do
        it "rejects missing, signed, spaced, malformed and out-of-range lengths" do
          ["10.0.0.0/", "10.0.0.0/-1", "10.0.0.0/-0", "10.0.0.0/+8",
           "10.0.0.0/ 8", "10.0.0.0/8x", "10.0.0.0/8/1", "10.0.0.0/1_0",
           "10.0.0.0/33", "::1/129", "::1/255", "::1/256", "::1/99999999999999999999"].each do |entry|
            TrustedProxyNetwork.parse?(entry).should be_nil
            error = expect_raises(Amber::Exceptions::ConfigurationError) do
              TrustedProxyNetwork.parse(entry)
            end
            error.message.should eq "server.trusted_proxies entry #{entry.inspect} is not an IP address or CIDR block"
          end
        end
      end
    end

    describe ".parse" do
      it "raises a ConfigurationError naming the bad entry" do
        expect_raises(Amber::Exceptions::ConfigurationError, /"proxy.internal"/) do
          TrustedProxyNetwork.parse("proxy.internal")
        end
      end
    end

    describe "#covers_every_address?" do
      context "at the boundary: the first distinguishing bit" do
        it "leaves at least one IPv4 address outside each allowed block" do
          TrustedProxyNetwork.parse("0.0.0.0/1").covers_every_address?.should be_false
          TrustedProxyNetwork.parse("::/81").covers_every_address?.should be_false
        end
      end

      context "just past the boundary: blocks covering all IPv4 peers" do
        it "preserves the active network through a refused update and replaces it on success" do
          config = Amber::Configuration::ServerConfig.new
          config.trusted_proxies = ["0.0.0.0/1"]
          previous = config.trusted_proxy_networks
          previous.first.includes?(ip("127.255.255.255")).should be_true
          previous.first.includes?(ip("128.0.0.0")).should be_false

          ["0.0.0.0/0", "::/80"].each do |entry|
            TrustedProxyNetwork.parse(entry).covers_every_address?.should be_true
            error = expect_raises(Amber::Exceptions::ConfigurationError) do
              config.trusted_proxies = ["192.0.2.1", entry]
            end
            error.message.should eq("server.trusted_proxies entry #{entry.inspect} trusts every address, so any client could " \
                                    "choose its own scheme and address; list the proxy's own addresses or network instead")
            config.trusted_proxies.should eq ["0.0.0.0/1"]
            config.trusted_proxy_networks.should eq previous
          end

          config.trusted_proxies = ["::/81"]
          config.trusted_proxies.should eq ["::/81"]
          current = config.trusted_proxy_networks.first
          current.includes?(ip("::1")).should be_true
          current.includes?(ip("::ffff:0:0")).should be_false
          current.includes?(ip("127.255.255.255")).should be_false
          previous.first.includes?(ip("127.255.255.255")).should be_true
        end
      end

      it "is true for blocks that cover every IPv4 or every IPv6 address" do
        TrustedProxyNetwork.parse("0.0.0.0/0").covers_every_address?.should be_true
        TrustedProxyNetwork.parse("::/0").covers_every_address?.should be_true
        TrustedProxyNetwork.parse("::/80").covers_every_address?.should be_true
        TrustedProxyNetwork.parse("::ffff:0:0/96").covers_every_address?.should be_true
      end

      it "is false for ordinary proxy networks" do
        TrustedProxyNetwork.parse("10.0.0.0/8").covers_every_address?.should be_false
        TrustedProxyNetwork.parse("0.0.0.0/1").covers_every_address?.should be_false
        TrustedProxyNetwork.parse("::1").covers_every_address?.should be_false
        TrustedProxyNetwork.parse("::/96").covers_every_address?.should be_false
        TrustedProxyNetwork.parse("fd00::/8").covers_every_address?.should be_false
      end
    end

    describe "#includes?" do
      it "matches addresses inside an IPv4 block" do
        network = TrustedProxyNetwork.parse("10.0.0.0/8")
        network.includes?(ip("10.244.3.7")).should be_true
        network.includes?(ip("11.0.0.1")).should be_false
      end

      it "matches a block with a prefix that is not a whole byte" do
        network = TrustedProxyNetwork.parse("172.16.0.0/12")
        network.includes?(ip("172.31.255.255")).should be_true
        network.includes?(ip("172.32.0.0")).should be_false
      end

      it "masks host bits written into the block" do
        TrustedProxyNetwork.parse("10.1.2.3/8").includes?(ip("10.200.0.1")).should be_true
      end

      it "matches a single address exactly" do
        network = TrustedProxyNetwork.parse("192.0.2.10")
        network.includes?(ip("192.0.2.10")).should be_true
        network.includes?(ip("192.0.2.11")).should be_false
      end

      it "matches an IPv4 peer seen through a dual-stack listener" do
        TrustedProxyNetwork.parse("127.0.0.0/8").includes?(ip("::ffff:127.0.0.1")).should be_true
      end

      it "matches IPv6 blocks" do
        network = TrustedProxyNetwork.parse("2001:db8::/32")
        network.includes?(ip("2001:db8:1::5")).should be_true
        network.includes?(ip("2001:db9::5")).should be_false
      end

      it "never matches a UNIX socket peer" do
        TrustedProxyNetwork.parse("0.0.0.0/0").includes?(Socket::UNIXAddress.new("/tmp/amber.sock")).should be_false
      end
    end
  end
end

describe "a link-local IPv6 address and its zone (RFC 4007 section 11)" do
  {"fe80::1" => 0, "fe80::1%1" => 1}.each do |peer_address, zone_id|
    it "compares the peer #{peer_address} by its address alone" do
      peer = ip(peer_address)
      peer.zone_id.should eq zone_id
      Amber::Support::TrustedProxyNetwork.parse("fe80::/64").includes?(peer).should be_true
      Amber::Support::TrustedProxyNetwork.parse("fe80::1").includes?(peer).should be_true
      Amber::Support::TrustedProxyNetwork.parse("fe80:0:0:1::/64").includes?(peer).should be_false
      Amber::Support::TrustedProxyNetwork.parse("fe80::2").includes?(peer).should be_false
    end
  end

  it "refuses a zone on a configured address and on a configured network" do
    ["fe80::1%1", "fe80::1%en0", "fe80::%1/64", "fe80::/64%1"].each do |entry|
      Amber::Support::TrustedProxyNetwork.parse?(entry).should be_nil
    end
  end
end
