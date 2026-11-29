module WebsocketsHelper
  # Each socket writes its frames to its own in-memory IO. A socket that
  # closes, or a heartbeat that pings, then never touches the spec
  # runner's STDOUT, which the formatter still needs.
  def create_user_socket
    request = HTTP::Request.new("GET", "/")
    ws = HTTP::WebSocket.new(IO::Memory.new)
    client_socket = UserSocket.new(ws, create_context(request))
    return ws, client_socket
  end

  def create_user_socket_with_connection_id(connection_id : String)
    request = HTTP::Request.new("GET", "/")
    ws = HTTP::WebSocket.new(IO::Memory.new)
    client_socket = UserSocket.new(ws, create_context(request), connection_id)
    return ws, client_socket
  end

  def create_text_decoder_socket
    request = HTTP::Request.new("GET", "/")
    ws = HTTP::WebSocket.new(IO::Memory.new)
    client_socket = TextDecoderSocket.new(ws, create_context(request))
    return ws, client_socket
  end

  def create_socket_server
    start_socket_server(UserSocket)
  end

  # Serves *socket_class* at "/" and connects a client to it. With
  # *run_client* false the client never reads, so it keeps sending after the
  # server has sent its close frame.
  def start_socket_server(socket_class, run_client = true)
    channel = Channel(Int32).new
    http_server = nil

    spawn do
      handler = Amber::WebSockets::Server.create_endpoint("/", socket_class)
      http_server = server = HTTP::Server.new(handler)
      address = server.bind_unused_port
      channel.send(address.port)
      server.listen
    end

    listen_port = channel.receive
    ws = HTTP::WebSocket.new("ws://127.0.0.1:#{listen_port}")
    spawn { ws.run } if run_client
    return http_server.not_nil!, ws
  end

  # Waits for the server side of the connection to register, and returns it.
  def registered_server_socket(socket_class : T.class) : T forall T
    100.times do
      Amber::WebSockets::ClientSockets.client_sockets.each_value do |client_socket|
        return client_socket if client_socket.is_a?(T)
      end
      sleep 10.milliseconds
    end
    raise "no #{socket_class} registered"
  end

  # Waits up to a second for the block to return true.
  def wait_until(&) : Nil
    100.times do
      return if yield
      sleep 10.milliseconds
    end
  end
end
