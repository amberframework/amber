require "http"
# HTTP::WebSocket.new(String), which TestWebSocket opens its client with,
# lives in http/web_socket on agent-crystal 1.22.3 and later.
require "http/web_socket"
require "json"

module Amber::Testing
  # Provides helpers for testing WebSocket channels.
  #
  # ```
  # describe "ChatChannel" do
  #   include Amber::Testing::WebSocketHelpers
  #
  #   it "handles messages" do
  #     test_socket = create_test_socket("/chat")
  #     test_socket.send({"event" => "join", "topic" => "chat:lobby"}.to_json)
  #     test_socket.close
  #   end
  # end
  # ```
  module WebSocketHelpers
    # Create a test WebSocket connection to the given path.
    # This starts an HTTP server on an unused port, connects a WebSocket
    # client, and returns a TestWebSocket for interaction. A path with a
    # socket route in the app's router reaches that route's socket and
    # channels; any other path gets a channel-less test socket.
    def create_test_socket(path : String) : TestWebSocket
      TestWebSocket.new(path)
    end
  end

  # Wraps a WebSocket connection for use in tests.
  # Tracks sent and received messages and provides a simple
  # interface for interacting with WebSocket channels.
  class TestWebSocket
    # Messages received from the server.
    getter list_of_received_messages : Array(String) = [] of String

    # Messages sent by the test.
    getter list_of_sent_messages : Array(String) = [] of String

    getter? is_closed : Bool = false

    @server : HTTP::Server?
    @client_socket : HTTP::WebSocket?
    @port : Int32 = 0

    def initialize(@path : String)
      start_server
      connect_client
    end

    # Send a message string through the WebSocket.
    def send(message : String)
      raise "Cannot send on a closed socket" if is_closed?
      @list_of_sent_messages << message
      @client_socket.try &.send(message)
      # Allow the server fiber to process the message
      sleep 50.milliseconds
    end

    # Send a JSON-structured message through the WebSocket.
    def send_json(event : String, topic : String, payload = {} of String => String)
      message = {
        "event"   => event,
        "topic"   => topic,
        "payload" => payload,
      }.to_json
      send(message)
    end

    # Return the most recently received message, or nil if none.
    def receive : String?
      list_of_received_messages.last?
    end

    # Close the WebSocket connection and shut down the test server.
    def close
      return if is_closed?
      @is_closed = true
      @client_socket.try do |socket|
        socket.close unless socket.closed?
      end
      @server.try &.close
    end

    private def start_server
      server = HTTP::Server.new(server_handler)
      @server = server
      @port = server.bind_unused_port.port
      spawn { server.listen }
    end

    # The app's pipeline when the router has a socket route at the path, so
    # the handshake reaches that route's socket as it would in the app;
    # otherwise a handler for a channel-less `TestClientSocket`.
    private def server_handler : HTTP::Handler
      if Amber::Server.router.socket_route_defined?(HTTP::Request.new("GET", @path))
        pipeline = Amber::Server.handler
        pipeline.prepare_pipelines
        pipeline
      else
        test_client_socket_handler
      end
    end

    # `create_endpoint` adds its handler to the app's router; this one serves
    # only this test's server, so its route comes back out.
    private def test_client_socket_handler : HTTP::Handler
      handler = Amber::WebSockets::Server.create_endpoint(@path, TestClientSocket)
      Amber::Server.router.socket_routes.reject! { |socket_route| socket_route[:handler].same?(handler) }
      handler
    end

    private def connect_client
      ws = HTTP::WebSocket.new("ws://127.0.0.1:#{@port}#{@path}")
      @client_socket = ws

      ws.on_message do |message|
        @list_of_received_messages << message
      end

      spawn { ws.run }
      # Allow the connection to establish
      sleep 50.milliseconds
    end
  end

  # A minimal client socket used internally by TestWebSocket on a path
  # with no socket route. To test your own socket and channels, declare
  # the socket route in your app's routes and open a TestWebSocket on
  # its path.
  struct TestClientSocket < Amber::WebSockets::ClientSocket
    def on_connect : Bool
      true
    end
  end
end
