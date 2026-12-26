require "../../spec_helper"

# A valid HTTP/1.1 WebSocket opening handshake: a GET with the required
# upgrade headers, carrying whatever extra *headers* an example adds. An
# example that tests the method guard passes another *method* to send the
# same otherwise-valid handshake with the wrong verb.
private def websocket_handshake_request(resource : String, headers : HTTP::Headers = HTTP::Headers.new, method : String = "GET") : HTTP::Request
  headers["Host"] = "localhost"
  headers["Upgrade"] = "websocket"
  headers["Connection"] = "Upgrade"
  headers["Sec-WebSocket-Version"] = HTTP::WebSocket::Protocol::VERSION
  headers["Sec-WebSocket-Key"] = "dGhlIHNhbXBsZSBub25jZQ=="
  HTTP::Request.new(method, resource, headers)
end

# Supplies an independently parsed version to the handler. The separate
# parser spec exercises Crystal's supported HTTP/1.x version set.
private class UpgradeVersionRequest < HTTP::Request
  property supplied_version = "HTTP/1.1"

  # Returns the version supplied by the custom request source.
  def version : String
    supplied_version
  end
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

describe HTTP::Server::Context do
  describe "#websocket?" do
    it "recognizes the opening handshake" do
      create_context(websocket_handshake_request("/ws")).websocket?.should be_true
    end

    context "at the boundary: the last Upgrade token selects the socket" do
      it "matches a complete token after a comma" do
        request = websocket_handshake_request("/ws")
        request.headers["Upgrade"] = "h2c, WebSocket"
        create_context(request).websocket?.should be_true
      end
    end

    context "just past the boundary: a partial token" do
      it "requires a whole protocol name" do
        request = websocket_handshake_request("/ws")
        request.headers["Upgrade"] = "websocket2"
        create_context(request).websocket?.should be_false
      end
    end
  end
end

describe Amber::WebSockets::Server::Handler do
  describe "#call" do
    it "selects the websocket protocol for an RFC 6455 section 4.2.1 handshake" do
      handler = Amber::WebSockets::Server.create_endpoint("/ws/golden", UserSocket)
      response = response_for_handshake(handler, websocket_handshake_request("/ws/golden"))
      response.status_code.should eq 101
      response.headers["Upgrade"]?.should eq "websocket"
    end
    context "at the boundary: HTTP/1.1, a Host, version 13 and a 16-byte nonce" do
      it "upgrades with a one-byte Host" do
        handler = Amber::WebSockets::Server.create_endpoint("/ws/authority", UserSocket)
        request = websocket_handshake_request("/ws/authority")
        request.headers["Host"] = "x"
        response = response_for_handshake(handler, request)
        response.status_code.should eq 101_u16
        response.upgrade_handler.should_not be_nil
      end

      it "accepts later HTTP/1.x versions supplied by a request source" do
        handler = Amber::WebSockets::Server.create_endpoint("/ws/later-version", UserSocket)
        {"HTTP/1.2", "HTTP/1.9"}.each do |version|
          request = UpgradeVersionRequest.new("GET", "/ws/later-version", websocket_handshake_request("/ws/later-version").headers)
          request.supplied_version = version
          response = response_for_handshake(handler, request)
          response.status_code.should eq 101
          response.upgrade_handler.should_not be_nil
        end
      end

      it "checks the stock parser's HTTP/1.x version set before upgrade handling" do
        HTTP::Request.from_io(IO::Memory.new("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")).should be_a(HTTP::Request)
        HTTP::Request.from_io(IO::Memory.new("GET / HTTP/1.2\r\nHost: localhost\r\n\r\n")).should eq HTTP::Status::BAD_REQUEST

        # Crystal 1.22 extended wire-version validation to the constructor.
        {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
          error = expect_raises(ArgumentError) { HTTP::Request.new("GET", "/", version: "HTTP/1.2") }
          error.message.should eq "Unsupported HTTP version: HTTP/1.2"
        {% else %}
          path = "/ws/constructed-version"
          handler = Amber::WebSockets::Server.create_endpoint(path, UserSocket)
          request = HTTP::Request.new("GET", path, websocket_handshake_request(path).headers, version: "HTTP/1.2")
          request.version.should eq "HTTP/1.2"
          response = response_for_handshake(handler, request)
          response.status_code.should eq 101
          response.upgrade_handler.should_not be_nil
        {% end %}
      end

      {"websocket", "WebSocket, h2c", "h2c,\tWEBSOCKET"}.each do |upgrade|
        it "routes #{upgrade} and returns the published challenge response" do
          handler = Amber::WebSockets::Server.create_endpoint("/ws/challenge", UserSocket)
          request = websocket_handshake_request("/ws/challenge")
          request.headers["Upgrade"] = upgrade
          create_context(request).websocket?.should be_true
          response = response_for_handshake(handler, request)
          response.status_code.should eq 101
          response.headers["Sec-WebSocket-Accept"]?.should eq "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
          response.upgrade_handler.should_not be_nil
        end
      end
    end

    context "just past the boundary: an invalid opening field" do
      {"", "HTTP/1.", "HTTP/1.x", "HTTP/1.10", "HTTP/2.0"}.each do |version|
        it "rejects #{version.inspect} on the HTTP/1.x upgrade path" do
          handler = Amber::WebSockets::Server.create_endpoint("/ws/version-shape", UserSocket)
          request = UpgradeVersionRequest.new("GET", "/ws/version-shape", websocket_handshake_request("/ws/version-shape").headers)
          request.supplied_version = version
          response = response_for_handshake(handler, request)
          response.status_code.should eq 400
          response.upgrade_handler.should be_nil
        end
      end

      {"websocket2", "x-websocket", "h2c", ""}.each do |value|
        it "keeps #{value.inspect} off the socket route" do
          request = websocket_handshake_request("/ws/token")
          request.headers["Upgrade"] = value
          create_context(request).websocket?.should be_false
        end
      end

      it "keeps a missing Upgrade field off the socket route" do
        request = websocket_handshake_request("/ws/token")
        request.headers.delete("Upgrade")
        create_context(request).websocket?.should be_false
      end

      it "refuses HTTP/1.0 with 400" do
        handler = Amber::WebSockets::Server.create_endpoint("/ws/protocol", UserSocket)
        request = HTTP::Request.new("GET", "/ws/protocol", websocket_handshake_request("/ws/protocol").headers, version: "HTTP/1.0")
        response = response_for_handshake(handler, request)
        response.status_code.should eq 400
        response.upgrade_handler.should be_nil
      end

      {"", " \t", nil}.each do |host|
        it "refuses Host #{host.inspect} with 400" do
          handler = Amber::WebSockets::Server.create_endpoint("/ws/authority", UserSocket)
          request = websocket_handshake_request("/ws/authority")
          if host
            request.headers["Host"] = host
          else
            request.headers.delete("Host")
          end
          response = response_for_handshake(handler, request)
          response.status_code.should eq 400
          response.upgrade_handler.should be_nil
        end
      end

      {"AAAAAAAAAAAAAAAAAAAA", "AAAAAAAAAAAAAAAAAAAAAAA=", "!!!!!!!!!!!!!!!!!!!!!!==", "", nil}.each do |key|
        it "refuses a 15-byte, 17-byte, malformed or absent nonce (#{key.inspect}) with 400" do
          handler = Amber::WebSockets::Server.create_endpoint("/ws/nonce", UserSocket)
          request = websocket_handshake_request("/ws/nonce")
          if key
            request.headers["Sec-WebSocket-Key"] = key
          else
            request.headers.delete("Sec-WebSocket-Key")
          end
          response = response_for_handshake(handler, request)
          response.status_code.should eq 400
          response.headers["Sec-WebSocket-Accept"]?.should be_nil
          response.upgrade_handler.should be_nil
        end
      end

      {"12", "14", "", nil}.each do |version|
        it "answers version #{version.inspect} with 426 and advertises 13" do
          handler = Amber::WebSockets::Server.create_endpoint("/ws/version", UserSocket)
          request = websocket_handshake_request("/ws/version")
          if version
            request.headers["Sec-WebSocket-Version"] = version
          else
            request.headers.delete("Sec-WebSocket-Version")
          end
          response = response_for_handshake(handler, request)
          response.status_code.should eq 426
          response.headers["Sec-WebSocket-Version"]?.should eq "13"
          response.upgrade_handler.should be_nil
        end
      end
    end
  end
end

# The complete header of the 101 that answers `websocket_handshake_request`
# when the server selects no subprotocol.
private def upgrade_header_without_subprotocol : HTTP::Headers
  HTTP::Headers{
    "Upgrade"              => "websocket",
    "Connection"           => "Upgrade",
    "Sec-WebSocket-Accept" => "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=",
  }
end

# Offers *offer* in `Sec-WebSocket-Protocol`, or no subprotocol when it is
# nil, and checks the upgrade and its whole response header.
private def expect_upgrade_without_subprotocol(handler : HTTP::Handler, path : String, offer : String?) : Nil
  request = websocket_handshake_request(path)
  request.headers["Sec-WebSocket-Protocol"] = offer if offer

  response = response_for_handshake(handler, request)

  response.status_code.should eq 101
  response.headers.should eq upgrade_header_without_subprotocol
  response.upgrade_handler.should_not be_nil
end

# RFC 6455 section 4.2.2: a server that accepts none of the offered
# subprotocols sends no `Sec-WebSocket-Protocol` field. An Amber endpoint has
# none configured, so it declines every offer.
describe "an endpoint without a configured subprotocol" do
  it "answers a handshake that offers no subprotocol with 101 and no Sec-WebSocket-Protocol" do
    handler = Amber::WebSockets::Server.create_endpoint("/ws/no_offer", UserSocket)

    expect_upgrade_without_subprotocol(handler, "/ws/no_offer", nil)
  end

  it "answers an offer of chat with 101 and no Sec-WebSocket-Protocol" do
    handler = Amber::WebSockets::Server.create_endpoint("/ws/one_offer", UserSocket)

    expect_upgrade_without_subprotocol(handler, "/ws/one_offer", "chat")
  end

  it "answers an offer of chat, news and then no offer with the same 101 header" do
    handler = Amber::WebSockets::Server.create_endpoint("/ws/offers_in_turn", UserSocket)

    expect_upgrade_without_subprotocol(handler, "/ws/offers_in_turn", "chat, news")
    expect_upgrade_without_subprotocol(handler, "/ws/offers_in_turn", nil)
  end
end

describe "RFC 6455 section 4.2.2, the server's opening handshake" do
  it "answers the published nonce with 101 and exactly Upgrade, Connection and the published Sec-WebSocket-Accept" do
    handler = Amber::WebSockets::Server.create_endpoint("/ws/published-nonce", UserSocket)
    response = response_for_handshake(handler, websocket_handshake_request("/ws/published-nonce"))
    response.status_code.should eq 101
    response.headers.should eq HTTP::Headers{
      "Upgrade"              => "websocket",
      "Connection"           => "Upgrade",
      "Sec-WebSocket-Accept" => "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=",
    }
    response.upgrade_handler.should_not be_nil
  end
end
