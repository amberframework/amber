require "http"
# HTTP::WebSocket.new(String), which TestWebSocket opens its client with,
# lives in http/web_socket on agent-crystal 1.22.3 and later.
require "http/web_socket"
require "json"

module Amber::Testing
  # Provides helpers for testing WebSocket channels.
  #
  # ```
  # include Amber::Testing::WebSocketHelpers
  #
  # describe "ChatChannel" do
  #   it "handles messages" do
  #     test_socket = create_test_socket("/chat")
  #     test_socket.send({"event" => "join", "topic" => "chat:lobby"}.to_json)
  #     test_socket.close
  #   end
  # end
  # ```
  module WebSocketHelpers
    # Create a test WebSocket connection to the given path.
    # When *path* matches a socket route on `Amber::Server.router`, the test
    # server serves `Amber::Server.handler` so route constraints and the
    # handshake checks run as in production; otherwise it serves an isolated
    # `TestClientSocket` without mutating global router state.
    def create_test_socket(path : String) : TestWebSocket
      TestWebSocket.new(path)
    end

    # Create a test WebSocket connection to *path* backed directly by *socket_class*
    # without mutating `Amber::Server.router`.
    def create_test_socket(path : String, socket_class : Amber::WebSockets::ClientSocket.class) : TestWebSocket
      TestWebSocket.new(path, socket_class)
    end
  end

  # Wraps a WebSocket connection for use in tests.
  # Tracks sent and received messages and provides a simple
  # interface for interacting with WebSocket channels.
  class TestWebSocket
    # Messages sent by the test.
    getter list_of_sent_messages : Array(String) = [] of String

    getter? is_closed : Bool = false

    @list_of_received_messages : Array(String) = [] of String
    @messages_mutex : Mutex = Mutex.new
    @server : HTTP::Server?
    @client_socket : HTTP::WebSocket?
    @port : Int32 = 0

    def initialize(@path : String)
      start_and_connect(server_handler)
    end

    def initialize(@path : String, socket_class : Amber::WebSockets::ClientSocket.class)
      start_and_connect(build_temporary_handler(request_path_without_query, socket_class))
    end

    # Returns a copy of the messages received from the server.
    def list_of_received_messages : Array(String)
      @messages_mutex.synchronize { @list_of_received_messages.dup }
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
      @messages_mutex.synchronize { @list_of_received_messages.last? }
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

    private def request_path_without_query : String
      raw_path = @path.split('?', 2).first
      raw_path.starts_with?('/') ? raw_path : "/#{raw_path}"
    end

    # The app's pipeline when the router has a socket route at the path, so
    # route constraints and the handshake checks run as in production;
    # otherwise an isolated `TestClientSocket` handler.
    private def server_handler : HTTP::Handler
      request_path = request_path_without_query
      if Amber::Server.router.socket_route_defined?(HTTP::Request.new("GET", request_path))
        pipeline = Amber::Server.handler
        pipeline.prepare_pipelines
        pipeline
      else
        build_temporary_handler(request_path, TestClientSocket)
      end
    end

    private def build_temporary_handler(request_path : String, socket_class : Amber::WebSockets::ClientSocket.class) : Amber::WebSockets::Server::Handler
      handler = Amber::WebSockets::Server.create_endpoint(request_path, socket_class)
      Amber::Server.router.socket_routes.reject! { |socket_route| socket_route[:handler].same?(handler) }
      handler
    end

    private def start_and_connect(handler : HTTP::Handler) : Nil
      connected = false
      start_server(handler)
      begin
        connect_client
        connected = true
      ensure
        @server.try &.close unless connected
      end
    end

    private def start_server(handler : HTTP::Handler) : Nil
      server = HTTP::Server.new(handler)
      @server = server
      @port = server.bind_unused_port.port
      spawn { server.listen }
    end

    private def connect_client : Nil
      connect_path = @path.starts_with?('/') ? @path : "/#{@path}"
      ws = HTTP::WebSocket.new("ws://127.0.0.1:#{@port}#{connect_path}")
      @client_socket = ws

      ws.on_message do |message|
        @messages_mutex.synchronize { @list_of_received_messages << message }
      end

      spawn { ws.run }
      # Allow the connection to establish
      sleep 50.milliseconds
    end
  end

  # A minimal client socket used internally by TestWebSocket.
  # Users testing their own socket types should use WebSocketHelpers
  # with their actual socket structs.
  struct TestClientSocket < Amber::WebSockets::ClientSocket
    def on_connect : Bool
      true
    end
  end
end
