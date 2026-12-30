require "../../spec_helper"
require "../../support/http_server_that_records_listener"
require "../../support/listen_backlog_reader"

# Models the width of the reported value independently of either reader.
# XNU stores the effective queue in a signed short after applying its cap.
private def expected_observation(effective_limit : UInt16, *, signed : Bool) : UInt16?
  return if signed && effective_limit > Int16::MAX
  effective_limit
end

describe Amber::Server do
  describe ".port_for_binding" do
    it "preserves a configured port" do
      Amber::Server.port_for_binding(443).should eq 443_u16
    end

    context "at the boundary: the UInt16 range" do
      it "keeps both endpoints" do
        Amber::Server.port_for_binding(0).should eq 0_u16
        Amber::Server.port_for_binding(65_535).should eq UInt16::MAX
      end
    end

    context "just past the boundary: one below and one above" do
      it "names the port that cannot bind" do
        {-1, 65_536}.each do |port|
          error = expect_raises(ArgumentError) { Amber::Server.port_for_binding(port) }
          error.message.should eq "server.port must be between 0 and 65535 to bind, got #{port}"
        end
      end
    end
  end
end

describe "server.listen_backlog" do
  it "is the backlog of the plain-HTTP listener" do
    server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
    server.listener.should be_nil
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true, listen_backlog: 77)
    begin
      listener = server.listener
      fail "Expected the bound HTTP listener" unless listener.is_a?(Amber::Server::TCPListener)
      listener.local_address.port.should eq(address.port)
      backlog = ListenBacklogReader.backlog_of(listener)
      backlog.should_not be_nil, "the kernel's listen backlog for port #{address.port} could not be read"
      backlog.should eq(77_u16)
    ensure
      server.close
    end
  end

  it "defaults to 4,096 for bind_tcp_listener, which the kernel keeps up to somaxconn" do
    server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    begin
      listener = server.listener
      fail "Expected the bound HTTP listener" unless listener.is_a?(Amber::Server::TCPListener)
      listener.local_address.port.should eq(address.port)
      listener.listen_backlog.should eq(4_096)

      somaxconn = ListenBacklogReader.somaxconn
      fail "somaxconn could not be read" unless somaxconn
      backlog = ListenBacklogReader.backlog_of(listener)
      backlog.should_not be_nil, "the kernel's listen backlog for port #{address.port} could not be read"
      backlog.should eq({4_096, somaxconn}.min)
    ensure
      server.close
    end
  end

  it "binds the largest plain TCP port with the smallest configured backlog" do
    server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
    begin
      address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 65_535, true, true, listen_backlog: 1_u16)
      address.port.should eq 65_535
      listener = server.listener
      fail "Expected the bound HTTP listener" unless listener.is_a?(Amber::Server::TCPListener)
      listener.listen_backlog.should eq 1_u16
      ListenBacklogReader.backlog_of(listener).should eq 1_u16
    ensure
      server.close
    end
  end

  context "at the boundary: 65535 (UInt16::MAX)" do
    it "binds the listener with that backlog, which the kernel keeps up to somaxconn" do
      server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
      address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true, listen_backlog: UInt16::MAX)
      begin
        listener = server.listener
        fail "Expected the bound HTTP listener" unless listener.is_a?(Amber::Server::TCPListener)
        listener.listen_backlog.should eq(65_535_u16)
        somaxconn = ListenBacklogReader.somaxconn
        fail "somaxconn could not be read" unless somaxconn && somaxconn >= 0
        expected = expected_observation({65_535, somaxconn}.min.to_u16, signed: {{ flag?(:darwin) }})
        ListenBacklogReader.backlog_of(listener).should eq(expected), "port #{address.port}"
      ensure
        server.close
      end
    end
  end
end

describe ListenBacklogReader do
  describe ".darwin_backlog" do
    it "keeps the observed value below the kernel cap" do
      ListenBacklogReader.darwin_backlog(73_i16).should eq(73_u16)
    end

    context "at the boundary: the nonnegative part of a signed short" do
      it "reports zero and 32767 without relying on the host cap" do
        expected_observation(0_u16, signed: true).should eq(0_u16)
        expected_observation(32_767_u16, signed: true).should eq(32_767_u16)
        ListenBacklogReader.darwin_backlog(0_i16).should eq(0_u16)
        ListenBacklogReader.darwin_backlog(Int16::MAX).should eq(32_767_u16)
      end
    end

    context "just past the boundary: a negative kernel limit" do
      it "refuses minus one and the signed representation of 32768" do
        expected_observation(32_768_u16, signed: true).should be_nil
        expected_observation(UInt16::MAX, signed: true).should be_nil
        overflow = Int16::MAX &+ 1_i16
        overflow.should eq(Int16::MIN)
        ListenBacklogReader.darwin_backlog(overflow).should be_nil
        ListenBacklogReader.darwin_backlog(-1_i16).should be_nil
      end
    end
  end

  describe ".command_output" do
    it "passes a successful observation through unchanged" do
      row = "LISTEN 0 77 127.0.0.1:42123 0.0.0.0:*\n"
      result = ListenBacklogReader.command_output("/bin/sh", ["-c", %q(printf '%s' "$1"), "probe", row])
      result.should eq row
    end

    context "at the boundary: a successful command has empty output" do
      it "reports no observation" do
        result = ListenBacklogReader.command_output("/bin/sh", ["-c", "exit 0"])
        result.should eq ""
      end
    end

    context "just past the boundary: the command fails" do
      it "discards an apparently complete row on exit one" do
        row = "LISTEN 0 77 127.0.0.1:42123 0.0.0.0:*\n"
        result = ListenBacklogReader.command_output("/bin/sh", ["-c", %q(printf '%s' "$1"; exit 1), "probe", row])
        result.should eq ""
        ListenBacklogReader.linux_backlog(result, Socket::IPAddress.new("127.0.0.1", 42123)).should be_nil
      end

      it "reports an unavailable command as empty" do
        ListenBacklogReader.command_output("/nonexistent/amber-listen-observation", ["-H"]).should eq ""
      end
    end
  end

  describe ".linux_backlog" do
    it "matches the full local endpoint in either order, ignoring the peer column" do
      address = Socket::IPAddress.new("127.0.0.1", 42123)
      other = "LISTEN 0 73 127.0.0.2:42123 127.0.0.1:42123\n"
      target = "LISTEN  1  77   127.0.0.1:42123  0.0.0.0:*\n"
      ListenBacklogReader.linux_backlog(other, address).should be_nil
      ListenBacklogReader.linux_backlog(other + target, address).should eq(77_u16)
      ListenBacklogReader.linux_backlog(target + other, address).should eq(77_u16)
    end

    context "at the boundary: the full unsigned Send-Q range" do
      it "reads zero and 65535 directly from the matching row" do
        expected_observation(0_u16, signed: false).should eq(0_u16)
        expected_observation(32_768_u16, signed: false).should eq(32_768_u16)
        expected_observation(UInt16::MAX, signed: false).should eq(65_535_u16)
        first = Socket::IPAddress.new("127.0.0.1", 1)
        last = Socket::IPAddress.new("127.0.0.1", 65_535)
        rows = "LISTEN 0 0 127.0.0.1:1 0.0.0.0:*\nLISTEN 0 65535 127.0.0.1:65535 0.0.0.0:*"
        ListenBacklogReader.linux_backlog(rows, first).should eq(0_u16)
        ListenBacklogReader.linux_backlog(rows, last).should eq(65_535_u16)
      end
    end

    context "just past the boundary: the observation is unavailable" do
      it "refuses negative, excessive and malformed queue values" do
        address = Socket::IPAddress.new("127.0.0.1", 42123)
        {"-1", "65536", "18446744073709551616", "+77", "7_7", "77x"}.each do |queue|
          row = "LISTEN 0 #{queue} 127.0.0.1:42123 0.0.0.0:*"
          ListenBacklogReader.linux_backlog(row, address).should be_nil
        end
      end

      it "requires a complete listening row at the requested port" do
        address = Socket::IPAddress.new("127.0.0.1", 42123)
        {"", "LISTEN 0 127.0.0.1:42123 0.0.0.0:*", "LISTEN 0 77 127.0.0.1:42123",
         "ESTAB 0 77 127.0.0.1:42123 0.0.0.0:*", "LISTEN 0 77 127.0.0.1:42124 0.0.0.0:*"}.each do |row|
          ListenBacklogReader.linux_backlog(row, address).should be_nil
        end
      end

      it "refuses a truncated duplicate before or after a complete match" do
        address = Socket::IPAddress.new("127.0.0.1", 42123)
        row = "LISTEN 0 73 127.0.0.1:42123 0.0.0.0:*\n"
        truncated = "LISTEN 0 77 127.0.0.1:42123\n"
        ListenBacklogReader.linux_backlog(row, address).should eq(73_u16)
        ListenBacklogReader.linux_backlog(row + truncated, address).should be_nil
        ListenBacklogReader.linux_backlog(truncated + row, address).should be_nil
        ListenBacklogReader.linux_backlog(row + "LISTEN 0 77", address).should be_nil
        ListenBacklogReader.linux_backlog(row, address).should eq(73_u16)
      end

      it "discards the first observation as soon as the endpoint becomes ambiguous" do
        address = Socket::IPAddress.new("127.0.0.1", 42123)
        first = "LISTEN 0 0 127.0.0.1:42123 0.0.0.0:*\n"
        second = "LISTEN 0 77 127.0.0.1:42123 0.0.0.0:*\n"
        ListenBacklogReader.linux_backlog(first, address).should eq(0_u16)
        ListenBacklogReader.linux_backlog(first + second, address).should be_nil
        ListenBacklogReader.linux_backlog(second + second, address).should be_nil
        ListenBacklogReader.linux_backlog(first + second + first, address).should be_nil
        ListenBacklogReader.linux_backlog(second, address).should eq(77_u16)
      end
    end
  end

  describe ".backlog_of" do
    it "observes the actual limit on a listening socket" do
      TCPServer.open("127.0.0.1", 0, backlog: 73) do |listener|
        ListenBacklogReader.backlog_of(listener).should eq(73_u16)
      end
    end

    {% if flag?(:linux) %}
      it "rejects a bound-only descriptor and ambiguous listeners on one shared endpoint" do
        listener = TCPServer.new
        begin
          listener.reuse_address = true
          listener.reuse_port = true
          listener.bind(Socket::IPAddress.new("127.0.0.1", 0))
          descriptor = listener.fd
          TCPServer.open("127.0.0.1", listener.local_address.port, backlog: 73, reuse_port: true) do |other|
            other.local_address.should eq listener.local_address
            ListenBacklogReader.backlog_of(other).should eq(73_u16)
            ListenBacklogReader.backlog_of(listener).should be_nil
            listener.listen(77)
            listener.fd.should eq descriptor
            ListenBacklogReader.backlog_of(other).should be_nil
            ListenBacklogReader.backlog_of(listener).should be_nil
          end
          listener.fd.should eq descriptor
          ListenBacklogReader.backlog_of(listener).should eq(77_u16)
        ensure
          listener.close
        end
        ListenBacklogReader.backlog_of(listener).should be_nil
      end

      it "distinguishes two real loopback addresses sharing one port before and after listen" do
        listener = TCPServer.new
        begin
          listener.bind(Socket::IPAddress.new("127.0.0.1", 0))
          TCPServer.open("127.0.0.2", listener.local_address.port, backlog: 73) do |other|
            other.local_address.port.should eq(listener.local_address.port)
            ListenBacklogReader.backlog_of(listener).should be_nil
            ListenBacklogReader.backlog_of(other).should eq(73_u16)
            listener.listen(77)
            ListenBacklogReader.backlog_of(listener).should eq(77_u16)
            ListenBacklogReader.backlog_of(other).should eq(73_u16)
          end
          ListenBacklogReader.backlog_of(listener).should eq(77_u16)
        ensure
          listener.close
        end
      end
    {% end %}

    context "at the boundary: the smallest positive queue" do
      it "reports no queue until listen, then follows changes on the same descriptor" do
        listener = TCPServer.new
        begin
          listener.bind(Socket::IPAddress.new("127.0.0.1", 0))
          descriptor = listener.fd
          ListenBacklogReader.backlog_of(listener).should be_nil
          listener.listen(1)
          listener.fd.should eq(descriptor)
          ListenBacklogReader.backlog_of(listener).should eq(1_u16)
          listener.listen(73)
          listener.fd.should eq(descriptor)
          ListenBacklogReader.backlog_of(listener).should eq(73_u16)
          listener.listen(1)
          listener.fd.should eq(descriptor)
          ListenBacklogReader.backlog_of(listener).should eq(1_u16)
        ensure
          listener.close
        end
      end
    end

    context "at the boundary: the largest configured backlog" do
      it "reports the kernel limit when the maximum request exceeds it" do
        somaxconn = ListenBacklogReader.somaxconn
        fail "somaxconn could not be read" unless somaxconn && somaxconn >= 0
        effective = {65_535, somaxconn}.min.to_u16
        expected = expected_observation(effective, signed: {{ flag?(:darwin) }})
        TCPServer.open("127.0.0.1", 0, backlog: 65_535) do |listener|
          ListenBacklogReader.backlog_of(listener).should eq(expected)
          # A larger cap is outside the range Amber accepts for this setting.
          if 0 < somaxconn < 65_535
            listener.listen(somaxconn)
            ListenBacklogReader.backlog_of(listener).should eq(expected)
            listener.listen(somaxconn + 1)
            ListenBacklogReader.backlog_of(listener).should eq(expected)
          end
          if somaxconn > 0
            listener.listen(1)
            ListenBacklogReader.backlog_of(listener).should eq(1_u16)
          end
        end
      end
    end

    context "just past the boundary: the listener has closed" do
      it "returns nil after close even while another listener is open" do
        listener = TCPServer.new("127.0.0.1", 0, backlog: 73)
        begin
          ListenBacklogReader.backlog_of(listener).should eq(73_u16)
        ensure
          listener.close
        end
        ListenBacklogReader.backlog_of(listener).should be_nil
        TCPServer.open("127.0.0.1", 0, backlog: 77) do |replacement|
          ListenBacklogReader.backlog_of(replacement).should eq(77_u16)
          ListenBacklogReader.backlog_of(listener).should be_nil
        end
      end
    end
  end
end

describe HTTPServerThatRecordsListener do
  describe "#bind" do
    it "records the first successful binding" do
      server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
      begin
        listener = TCPServer.new("127.0.0.1", 0, backlog: 1)
        server.bind(listener)
        server.listener.should be(listener)
      ensure
        server.close
      end
    end

    context "at the boundary: the first socket has yet to bind" do
      it "starts with no observed socket" do
        server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
        begin
          server.listener.should be_nil
        ensure
          server.close
        end
      end
    end

    context "just past the boundary: the server has closed" do
      it "retains the last successful bind when a closed server refuses another socket" do
        server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
        server.listener.should be_nil
        begin
          first = TCPServer.new("127.0.0.1", 0, backlog: 1)
          server.bind(first)
          server.listener.should be(first)
          second = TCPServer.new("127.0.0.1", 0, backlog: 73)
          server.bind(second)
          server.listener.should be(second)
        ensure
          server.close
        end
        ListenBacklogReader.backlog_of(second).should be_nil
        TCPServer.open("127.0.0.1", 0, backlog: 77) do |refused|
          error = expect_raises(Exception, "Can't add socket to closed server") { server.bind(refused) }
          error.message.should eq("Can't add socket to closed server")
          server.listener.should be(second)
          ListenBacklogReader.backlog_of(refused).should eq(77_u16)
        end
      end
    end
  end
end
