require "../../spec_helper"

describe Amber::Configuration::WebSocketsConfig do
  describe "#validate!" do
    it "defaults the RFC 6455 section 5.5.2 heartbeat to 30 seconds" do
      config = Amber::Configuration::WebSocketsConfig.new
      config.heartbeat_interval_seconds.should eq 30
      config.validate!
    end

    context "at the boundary: the shortest and longest heartbeat" do
      {1, 30}.each do |seconds|
        it "accepts #{seconds} seconds" do
          config = Amber::Configuration::WebSocketsConfig.new
          config.heartbeat_interval_seconds = seconds
          config.validate!
          config.heartbeat_interval_seconds.should eq seconds
        end
      end
    end

    context "just past the boundary: a heartbeat outside 1 to 30" do
      {0, 31}.each do |seconds|
        it "refuses #{seconds} seconds" do
          config = Amber::Configuration::WebSocketsConfig.new
          config.heartbeat_interval_seconds = seconds
          error = expect_raises(Amber::Exceptions::ConfigurationError, "Configuration errors:\n  - websockets.heartbeat_interval_seconds: #{seconds} is outside 1 to 30") { config.validate! }
          error.list_of_errors.should eq ["websockets.heartbeat_interval_seconds: #{seconds} is outside 1 to 30"]
        end
      end
    end
  end
end

describe Amber::Configuration::ParamsConfig do
  describe "#validate!" do
    it "defaults the RFC 6455 section 10.4 message cap to 2 MiB" do
      config = Amber::Configuration::ParamsConfig.new
      config.max_websocket_message_bytes.should eq 2_097_152
      config.validate!
    end

    context "at the boundary: control capacity through 1 GiB" do
      {125_u32, 1_073_741_824_u32}.each do |size|
        it "accepts #{size} bytes" do
          config = Amber::Configuration::ParamsConfig.new
          config.max_websocket_message_bytes = size
          config.validate!
          config.max_websocket_message_bytes.should eq size
        end
      end
    end

    context "just past the boundary: one byte outside either end" do
      {124_u32, 1_073_741_825_u32}.each do |size|
        it "refuses #{size} bytes" do
          config = Amber::Configuration::ParamsConfig.new
          config.max_websocket_message_bytes = size
          error = expect_raises(Amber::Exceptions::ConfigurationError, "Configuration errors:\n  - params.max_websocket_message_bytes must be between 125 and 1073741824, got #{size}") { config.validate! }
          error.list_of_errors.should eq ["params.max_websocket_message_bytes must be between 125 and 1073741824, got #{size}"]
        end
      end
    end
  end
end

describe Amber::WebSockets::Decoders::BinaryDecoder do
  describe "#decode" do
    it "uses the configured message limit and reads a complete zero-field record, which has no event" do
      decoder = Amber::WebSockets::Decoders::BinaryDecoder.new
      decoder.max_frame_bytes.should eq Amber.settings.params.max_websocket_message_bytes
      expect_raises(Amber::WebSockets::Decoders::DecoderError, %(Failed to decode binary message: missing "event")) do
        decoder.decode("AAAAAA==")
      end
    end

    context "at the boundary: the decoded payload fits the byte budget" do
      it "accepts a one-byte cap but still requires the four-byte field count" do
        decoder = Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 1)
        decoder.max_frame_bytes.should eq 1
        error = expect_raises(Amber::WebSockets::Decoders::DecoderError) do
          decoder.decode("AA==")
        end
        error.message.should eq "Failed to decode binary message: End of file reached"
      end

      it "accepts four bytes exactly and validates the structure at eight bytes" do
        decoder = Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 4)
        # The budget admits the four bytes; the record then lacks an event.
        expect_raises(Amber::WebSockets::Decoders::DecoderError, %(Failed to decode binary message: missing "event")) do
          decoder.decode("AAAAAA==")
        end
        decoder = Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 8)
        error = expect_raises(Amber::WebSockets::Decoders::DecoderError) do
          decoder.decode("AAAAAAAAAAA=")
        end
        error.message.should eq "Failed to decode binary message: 4 trailing bytes after the declared fields"
      end
    end

    context "at the boundary: the smallest complete one-field record" do
      it "reads a field count and two empty length-prefixed strings in 12 bytes, a record with no event" do
        decoder = Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 12)
        encoded = Base64.strict_encode(Bytes[0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
        expect_raises(Amber::WebSockets::Decoders::DecoderError, %(Failed to decode binary message: missing "event")) do
          decoder.decode(encoded)
        end
      end
    end

    context "at the boundary: the smallest whole message" do
      it "decodes an empty event and topic in 30 bytes" do
        decoder = Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 30)
        encoded = decoder.encode(Amber::WebSockets::Message.new("", ""))
        decoder.decode(encoded).to_json.should eq %({"event":"","topic":""})
      end
    end

    context "just past the boundary: one field exceeds the 12-byte limit" do
      it "rejects a 13-byte record with a one-byte value" do
        decoder = Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 12)
        encoded = Base64.strict_encode(Bytes[0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 97])
        error = expect_raises(Amber::WebSockets::Decoders::FrameTooLargeError) do
          decoder.decode(encoded)
        end
        error.message.should eq "Failed to decode binary message: frame exceeds 12 bytes"
      end
    end

    context "just past the boundary: an empty budget or a nine-byte payload" do
      it "rejects zero and distinguishes oversize data from invalid structure" do
        error = expect_raises(ArgumentError) do
          Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 0)
        end
        error.message.should eq "max_frame_bytes must be positive, got 0"
        decoder = Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 8)
        error = expect_raises(Amber::WebSockets::Decoders::FrameTooLargeError) do
          decoder.decode("AAAAAAAAAAAA")
        end
        error.message.should eq "Failed to decode binary message: frame exceeds 8 bytes"
      end
    end
  end
end

module Amber
  describe Amber::WebSockets::ClientSockets do
    describe "#max_message_buffer_size=" do
      context "at the boundary: the largest Array capacity" do
        it "accepts the full count without reserving unused slots" do
          WebSockets::ClientSockets.max_message_buffer_size = 2_147_483_647_u32
          _, socket = create_user_socket
          WebSockets::ClientSockets.track_disconnection(socket)
          WebSockets::ClientSockets.buffer_message(socket.connection_id, "one")
          entry = WebSockets::ClientSockets.recover_connection(socket.connection_id, socket.recovery_identity).should_not be_nil
          entry.list_of_buffered_messages.should eq ["one"]
        ensure
          WebSockets::ClientSockets.max_message_buffer_size = WebSockets::ClientSocket::DEFAULT_MESSAGE_BUFFER_SIZE
          WebSockets::ClientSockets.clear_disconnected_connections
        end
      end

      context "just past the boundary: one more than the largest capacity" do
        it "refuses the setting without losing the previous capacity" do
          WebSockets::ClientSockets.max_message_buffer_size = 1_u32
          error = expect_raises(ArgumentError) do
            WebSockets::ClientSockets.max_message_buffer_size = 2_147_483_648_u32
          end
          error.message.should eq "WebSocket message buffer size must be at most 2147483647, got 2147483648"
          _, socket = create_user_socket
          WebSockets::ClientSockets.track_disconnection(socket)
          WebSockets::ClientSockets.buffer_message(socket.connection_id, "old")
          WebSockets::ClientSockets.buffer_message(socket.connection_id, "new")
          entry = WebSockets::ClientSockets.recover_connection(socket.connection_id, socket.recovery_identity).should_not be_nil
          entry.list_of_buffered_messages.should eq ["new"]
        ensure
          WebSockets::ClientSockets.max_message_buffer_size = WebSockets::ClientSocket::DEFAULT_MESSAGE_BUFFER_SIZE
          WebSockets::ClientSockets.clear_disconnected_connections
        end
      end

      it "shrinks every live buffer immediately and re-enables an empty queue" do
        _, first = create_user_socket
        _, second = create_user_socket
        WebSockets::ClientSockets.max_message_buffer_size = 3_u32
        {first, second}.each do |socket|
          WebSockets::ClientSockets.track_disconnection(socket)
          {"one", "two", "three"}.each { |text| WebSockets::ClientSockets.buffer_message(socket.connection_id, text) }
          WebSockets::ClientSockets.buffer_snapshot_for_spec(socket.connection_id).should eq ["one", "two", "three"]
        end
        WebSockets::ClientSockets.max_message_buffer_size = 1_u32
        {first, second}.each do |socket|
          WebSockets::ClientSockets.buffer_snapshot_for_spec(socket.connection_id).should eq ["three"]
        end
        WebSockets::ClientSockets.buffer_message(first.connection_id, "four")
        WebSockets::ClientSockets.buffer_snapshot_for_spec(first.connection_id).should eq ["four"]
        WebSockets::ClientSockets.max_message_buffer_size = 0_u32
        {first, second}.each do |socket|
          WebSockets::ClientSockets.buffer_snapshot_for_spec(socket.connection_id).should be_empty
        end
        WebSockets::ClientSockets.buffer_message(first.connection_id, "discarded")
        WebSockets::ClientSockets.buffer_snapshot_for_spec(first.connection_id).should be_empty
        WebSockets::ClientSockets.max_message_buffer_size = 1_u32
        WebSockets::ClientSockets.buffer_message(first.connection_id, "fresh")
        entry = WebSockets::ClientSockets.recover_connection(first.connection_id, first.recovery_identity).should_not be_nil
        entry.list_of_buffered_messages.should eq ["fresh"]
      ensure
        WebSockets::ClientSockets.max_message_buffer_size = WebSockets::ClientSocket::DEFAULT_MESSAGE_BUFFER_SIZE
        WebSockets::ClientSockets.clear_disconnected_connections
      end
    end

    describe "#buffer_message" do
      it "ignores a missing recovery entry" do
        WebSockets::ClientSockets.buffer_message("absent", "discard")
        WebSockets::ClientSockets.has_disconnected_connection?("absent").should be_false
      end

      it "retains 100 messages and evicts just the first on the 101st enqueue" do
        _, socket = create_user_socket
        WebSockets::ClientSockets.track_disconnection(socket)
        id = socket.connection_id
        entry = WebSockets::ClientSockets.recover_connection(id, socket.recovery_identity).should_not be_nil
        entry.list_of_buffered_messages.should be_empty
        WebSockets::ClientSockets.track_disconnection(socket)
        100.times { |index| WebSockets::ClientSockets.buffer_message(id, index.to_s) }
        before = WebSockets::ClientSockets.recover_connection(id, socket.recovery_identity).should_not be_nil
        before.list_of_buffered_messages.size.should eq 100
        before.list_of_buffered_messages.first.should eq "0"
        before.list_of_buffered_messages.last.should eq "99"
        WebSockets::ClientSockets.track_disconnection(socket)
        before.list_of_buffered_messages.each { |text| WebSockets::ClientSockets.buffer_message(id, text) }
        WebSockets::ClientSockets.buffer_message(id, "100")
        after = WebSockets::ClientSockets.recover_connection(id, socket.recovery_identity).should_not be_nil
        after.list_of_buffered_messages.size.should eq 100
        after.list_of_buffered_messages.first.should eq "1"
        after.list_of_buffered_messages.last.should eq "100"
        WebSockets::ClientSockets.recover_connection(id, socket.recovery_identity).should be_nil
      ensure
        WebSockets::ClientSockets.clear_disconnected_connections
      end

      context "at the boundary: a one-message buffer" do
        it "retains just the newest entry" do
          _, socket = create_user_socket
          WebSockets::ClientSockets.max_message_buffer_size = 1
          WebSockets::ClientSockets.track_disconnection(socket)
          WebSockets::ClientSockets.buffer_message(socket.connection_id, "out")
          WebSockets::ClientSockets.buffer_message(socket.connection_id, "in")
          entry = WebSockets::ClientSockets.recover_connection(socket.connection_id, socket.recovery_identity).should_not be_nil
          entry.list_of_buffered_messages.should eq ["in"]
        ensure
          WebSockets::ClientSockets.max_message_buffer_size = WebSockets::ClientSocket::DEFAULT_MESSAGE_BUFFER_SIZE
          WebSockets::ClientSockets.clear_disconnected_connections
        end
      end

      context "just past the boundary: zero disables buffering and a negative capacity is invalid" do
        it "keeps the disabled setting after a negative assignment" do
          _, socket = create_user_socket
          WebSockets::ClientSockets.max_message_buffer_size = 0
          error = expect_raises(ArgumentError) do
            WebSockets::ClientSockets.max_message_buffer_size = -1
          end
          error.message.should eq "WebSocket message buffer size must be nonnegative, got -1"
          WebSockets::ClientSockets.track_disconnection(socket)
          WebSockets::ClientSockets.buffer_message(socket.connection_id, "discard")
          entry = WebSockets::ClientSockets.recover_connection(socket.connection_id, socket.recovery_identity).should_not be_nil
          entry.list_of_buffered_messages.should be_empty
        ensure
          WebSockets::ClientSockets.max_message_buffer_size = WebSockets::ClientSocket::DEFAULT_MESSAGE_BUFFER_SIZE
          WebSockets::ClientSockets.clear_disconnected_connections
        end
      end
    end
  end
end

# The registry owns this timestamp. Keep the test clock inside its lock so
# equality can be checked without depending on the scheduler or wall time.
module Amber::WebSockets::ClientSockets
  # Observes the retained messages before the next enqueue or recovery.
  def buffer_snapshot_for_spec(id : String) : Array(String)
    @@disconnected_mutex.synchronize { @@disconnected_connections[id].list_of_buffered_messages.dup }
  end

  # Recovers at a precise age through the production ownership and expiry checks.
  def recover_at_age_for_spec(id : String, owner : String, age : Time::Span) : Amber::WebSockets::DisconnectedConnection?
    recovered : Amber::WebSockets::DisconnectedConnection? = nil
    @@disconnected_mutex.synchronize do
      entry = @@disconnected_connections[id]?
      return nil unless entry
      recovered = take_recoverable_connection(id, owner, entry.disconnected_at + age)
      nil
    end
    recovered
  end
end

struct UserSocket
  # Supplies precise observations to the production idle decision.
  def record_heartbeat_for_spec(at : Time, answered : Bool) : Nil
    @pings << at
    @pongs << at if answered
    check_alive!
  end

  # Runs the production heartbeat once.
  def beat_for_spec : Nil
    beat
  end

  def heartbeat_times_for_spec : {Array(Time), Array(Time)}
    {@pings.dup, @pongs.dup}
  end
end

module Amber
  describe Amber::WebSockets::ClientSockets do
    describe "#recover_connection" do
      it "allows immediate recovery by the owner only once" do
        _, socket = create_user_socket
        WebSockets::ClientSockets.track_disconnection(socket)
        id = socket.connection_id
        WebSockets::ClientSockets.recover_connection(id, nil).should be_nil
        WebSockets::ClientSockets.has_disconnected_connection?(id).should be_true
        WebSockets::ClientSockets.recover_connection(id, "spec-user").should_not be_nil
        WebSockets::ClientSockets.recover_connection(id, "spec-user").should be_nil
      end

      context "at the boundary: one nanosecond remains in the recovery window" do
        it "returns the retained message and removes the entry" do
          _, socket = create_user_socket
          id = socket.connection_id
          WebSockets::ClientSockets.track_disconnection(socket)
          WebSockets::ClientSockets.buffer_message(id, "last")
          age = WebSockets::ClientSocket::RECONNECT_WINDOW - 1.nanosecond
          entry = WebSockets::ClientSockets.recover_at_age_for_spec(id, "spec-user", age).should_not be_nil
          entry.list_of_buffered_messages.should eq ["last"]
          WebSockets::ClientSockets.has_disconnected_connection?(id).should be_false
        end
      end

      context "just past the boundary: the recovery window has elapsed" do
        it "expires the entry at equality and keeps it absent" do
          _, socket = create_user_socket
          id = socket.connection_id
          WebSockets::ClientSockets.track_disconnection(socket)
          WebSockets::ClientSockets.has_disconnected_connection?(id).should be_true
          WebSockets::ClientSockets.recover_at_age_for_spec(id, "spec-user", WebSockets::ClientSocket::RECONNECT_WINDOW).should be_nil
          WebSockets::ClientSockets.has_disconnected_connection?(id).should be_false
          WebSockets::ClientSockets.recover_connection(id, "spec-user").should be_nil
        end
      end
    end
  end

  describe "RFC 6455 section 5.5.2 heartbeat observations" do
    it "keeps the last three of five pings and five pongs that beat and on_pong record" do
      from_peer, to_server = IO.pipe
      web_socket = HTTP::WebSocket.new(IO::Stapled.new(from_peer, IO::Memory.new))
      socket = UserSocket.new(web_socket, create_context(HTTP::Request.new("GET", "/")))
      spawn { web_socket.run }
      begin
        list_of_round_ends = [] of Time
        5.times do
          previous = socket.heartbeat_times_for_spec[1].last?
          # A masked pong with no payload.
          to_server.write(Bytes[0x8a, 0x80, 0, 0, 0, 0])
          to_server.flush
          give_up_at = Time.instant + 10.seconds
          while socket.heartbeat_times_for_spec[1].last? == previous
            fail "the pong was not recorded" if Time.instant > give_up_at
            Fiber.yield
          end
          socket.beat_for_spec
          list_of_round_ends << Time.utc
          sleep 1.millisecond
        end
        list_of_pings, list_of_pongs = socket.heartbeat_times_for_spec
        list_of_pings.size.should eq 3
        list_of_pongs.size.should eq 3
        # Nothing from the first two rounds is left.
        list_of_pings.first.should be > list_of_round_ends[1]
        list_of_pongs.first.should be > list_of_round_ends[1]
        web_socket.closed?.should be_false
      ensure
        to_server.close
        from_peer.close
      end
    end

    {true, false}.each do |answered|
      it "checks for a pong on exactly the third heartbeat (answers #{answered})" do
        peer, socket = create_user_socket
        WebSockets::ClientSockets.add_client_socket(socket)
        begin
          now = Time.utc
          socket.record_heartbeat_for_spec(now, answered)
          socket.record_heartbeat_for_spec(now + 1.second, answered)
          peer.closed?.should be_false
          socket.record_heartbeat_for_spec(now + 2.seconds, answered)
          peer.closed?.should eq !answered
          WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should eq answered
        ensure
          socket.disconnect! unless peer.closed?
          WebSockets::ClientSockets.clear_disconnected_connections
        end
      end
    end

    {0_u8, 1_u8}.each do |late|
      it "keeps the socket through 100 seconds and expires it one nanosecond later (#{late} ns)" do
        peer, socket = create_user_socket
        WebSockets::ClientSockets.add_client_socket(socket)
        begin
          now = Time.utc
          socket.record_heartbeat_for_spec(now, true)
          socket.record_heartbeat_for_spec(now + 1.second, false)
          peer.closed?.should be_false
          socket.record_heartbeat_for_spec(now + 100.seconds + late.nanoseconds, false)
          peer.closed?.should eq(late == 1)
          WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should eq(late == 0)
        ensure
          socket.disconnect! unless peer.closed?
          WebSockets::ClientSockets.clear_disconnected_connections
        end
      end
    end

    {0_u8, 1_u8}.each do |late|
      it "measures the 100 seconds from the oldest retained pong, not the newest (#{late} ns)" do
        peer, socket = create_user_socket
        WebSockets::ClientSockets.add_client_socket(socket)
        begin
          now = Time.utc
          socket.record_heartbeat_for_spec(now, true)
          socket.record_heartbeat_for_spec(now + 1.second, true)
          socket.record_heartbeat_for_spec(now + 100.seconds + late.nanoseconds, false)
          peer.closed?.should eq(late == 1)
          WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should eq(late == 0)
        ensure
          socket.disconnect! unless peer.closed?
          WebSockets::ClientSockets.clear_disconnected_connections
        end
      end
    end
  end
end
