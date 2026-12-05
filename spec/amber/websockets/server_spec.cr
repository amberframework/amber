require "../../spec_helper"

describe Amber::WebSockets::Server do
  describe ".create_endpoint" do
    # Guards `Handler#call` building `Connection.new(protocol_reader)`: a
    # plain `HTTP::WebSocket` there still passes every other socket spec,
    # because `on_message` gets the same Strings, but loses the byte path.
    it "hands each connection to the socket as a Connection, whose text bytes reach on_text_bytes" do
      http_server, ws = start_socket_server(BytesReadingSocket)
      client_socket = registered_server_socket(BytesReadingSocket)
      client_socket.socket.is_a?(Amber::WebSockets::Connection).should be_true

      ws.send("ünïcödé ✓")
      wait_until { client_socket.list_of_text_byte_messages.size >= 1 }
      client_socket.list_of_text_byte_messages.should eq ["ünïcödé ✓"]
      ws.close
      wait_until { Amber::WebSockets::ClientSockets.client_sockets.empty? }
      http_server.close
    ensure
      Amber::WebSockets::ClientSockets.clear_disconnected_connections
    end
  end
end
