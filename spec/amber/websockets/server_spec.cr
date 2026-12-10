require "../../spec_helper"

# A valid HTTP/1.1 WebSocket opening handshake: a GET with the required
# upgrade headers, carrying whatever extra *headers* an example adds. An
# example that tests the method guard passes another *method* to send the
# same otherwise-valid handshake with the wrong verb.
private def websocket_handshake_request(resource : String, headers : HTTP::Headers = HTTP::Headers.new, method : String = "GET") : HTTP::Request
  headers["Upgrade"] = "websocket"
  headers["Connection"] = "Upgrade"
  headers["Sec-WebSocket-Version"] = HTTP::WebSocket::Protocol::VERSION
  headers["Sec-WebSocket-Key"] = "dGhlIHNhbXBsZSBub25jZQ=="
  HTTP::Request.new(method, resource, headers)
end

# Runs *request* through *handler* and returns the response it wrote,
# without executing the deferred upgrade handler.
private def response_for_handshake(handler : HTTP::Handler, request : HTTP::Request) : HTTP::Server::Response
  context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
  handler.call(context)
  context.response
end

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

  # RFC 6455's opening handshake is a GET with no body. On the HTTP/1.1
  # upgrade path a declared body would be left on the connection after the
  # headers and read as WebSocket frames once protocols switch, so the
  # handshake is refused with 400 before any upgrade.
  describe "a handshake that declares a request body" do
    it "is answered 400 and not upgraded when it carries a Content-Length body" do
      handler = Amber::WebSockets::Server.create_endpoint("/ws/reject_content_length", UserSocket)
      request = websocket_handshake_request("/ws/reject_content_length", HTTP::Headers{"Content-Length" => "5"})

      response = response_for_handshake(handler, request)

      response.status_code.should eq 400
      response.upgrade_handler.should be_nil
    end

    it "is answered 400 and not upgraded when it declares Transfer-Encoding: chunked" do
      handler = Amber::WebSockets::Server.create_endpoint("/ws/reject_chunked", UserSocket)
      request = websocket_handshake_request("/ws/reject_chunked", HTTP::Headers{"Transfer-Encoding" => "chunked"})

      response = response_for_handshake(handler, request)

      response.status_code.should eq 400
      response.upgrade_handler.should be_nil
    end

    it "still upgrades a normal bodyless handshake with 101 switching protocols" do
      handler = Amber::WebSockets::Server.create_endpoint("/ws/bodyless", UserSocket)
      request = websocket_handshake_request("/ws/bodyless")

      response = response_for_handshake(handler, request)

      response.status_code.should eq 101
      response.upgrade_handler.should_not be_nil
    end

    it "still upgrades a handshake that declares an empty body with Content-Length: 0" do
      handler = Amber::WebSockets::Server.create_endpoint("/ws/empty_body", UserSocket)
      request = websocket_handshake_request("/ws/empty_body", HTTP::Headers{"Content-Length" => "0"})

      response = response_for_handshake(handler, request)

      response.status_code.should eq 101
      response.upgrade_handler.should_not be_nil
    end

    it "is answered 400 and not upgraded when it declares a one-byte body with Content-Length: 1" do
      handler = Amber::WebSockets::Server.create_endpoint("/ws/one_byte_body", UserSocket)
      request = websocket_handshake_request("/ws/one_byte_body", HTTP::Headers{"Content-Length" => "1"})

      response = response_for_handshake(handler, request)

      response.status_code.should eq 400
      response.upgrade_handler.should be_nil
    end
  end

  # RFC 6455 section 4.2.1: the opening handshake is a GET. A handshake sent
  # over HTTP/1.1 with any other method is not an opening handshake, so it is
  # refused with 400 before any upgrade, even when it carries otherwise-valid
  # WebSocket headers.
  describe "a handshake that is not a GET" do
    it "is answered 400 and not upgraded when a POST carries otherwise-valid WebSocket headers" do
      handler = Amber::WebSockets::Server.create_endpoint("/ws/reject_post", UserSocket)
      request = websocket_handshake_request("/ws/reject_post", method: "POST")

      response = response_for_handshake(handler, request)

      response.status_code.should eq 400
      response.upgrade_handler.should be_nil
    end
  end
end
