require "../../spec_helper"

# The spec helper `ClosedPortHelper#expect_nothing_listening_on` (spec/support/helpers/closed_port_helper.cr),
# which the server specs use to prove a listener was closed.
describe ClosedPortHelper do
  describe "#expect_nothing_listening_on" do
    it "passes for a port whose listener served a connection and was closed" do
      server = TCPServer.new("127.0.0.1", 0)
      port = server.local_address.port
      client = TCPSocket.new("127.0.0.1", port)
      accepted = server.accept
      accepted.close
      client.close
      server.close
      expect_nothing_listening_on(port.to_u16)
    end

    context "at the boundary: the listener on the port is closed" do
      it "passes" do
        server = TCPServer.new("127.0.0.1", 0)
        port = server.local_address.port
        server.close
        expect_nothing_listening_on(port.to_u16)
      end
    end

    context "just past the boundary: a listener is still open on the port" do
      it "fails the example" do
        server = TCPServer.new("127.0.0.1", 0)
        port = server.local_address.port
        begin
          expected_message = {% if compare_versions(Crystal::VERSION, "1.21.1") >= 0 %}
                               "Expected Socket::ConnectError but nothing was raised"
                             {% else %}
                               "a socket still listens on 127.0.0.1:#{port}: Could not bind to '127.0.0.1:#{port}': Address already in use"
                             {% end %}
          failure = expect_raises(Spec::AssertionFailed) { expect_nothing_listening_on(port.to_u16) }
          failure.message.should eq expected_message
        ensure
          server.close
        end
      end
    end

    context "just past the boundary: port 0" do
      it "fails the example, since port 0 names no listener" do
        failure = expect_raises(Spec::AssertionFailed) { expect_nothing_listening_on(0_u16) }
        failure.message.should eq "port 0 names no listener: give the port the listener was bound to"
      end
    end
  end
end
