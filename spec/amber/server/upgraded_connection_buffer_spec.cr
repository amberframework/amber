require "../../spec_helper"

# AC11: an HTTP/1.1 connection handed to an upgrade handler (a WebSocket,
# which can stay open for hours) holds no response buffer while the handler
# runs. Before the fix, `RequestLoop` kept the connection's heap lease (one
# `request_slots.buffer_bytesize` buffer, 32 KiB by default) for the
# WebSocket's whole life, through its `RequestSlotSource` and through the
# retired response output the WebSocket handler's context keeps.
{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  # Only HeapRequestSlotLease resolves GC here. Forward both operations to
  # the real allocator and observe the one address captured before handoff.
  # Clearing the lease's pointer alone must leave the observation pending.
  class Amber::Server::HeapRequestSlotLease
    module GC
      PENDING_ADDRESS = Atomic(UInt64).new(0_u64)

      # Allocates the same unscanned bytes as the production lease.
      def self.malloc_atomic(size : UInt32) : Void*
        ::GC.malloc_atomic(size)
      end

      # Acknowledges the matching release only after the allocator returns.
      def self.free(pointer : Void*) : Nil
        address = pointer.address
        ::GC.free(pointer)
        PENDING_ADDRESS.compare_and_set(address, 0_u64)
      end
    end
  end

  private def watch_upgrade_buffer(lease : Amber::Server::RequestSlotLease) : Nil
    lease.buffer.null?.should be_false
    lease.bytesize.should be > 0
    Amber::Server::HeapRequestSlotLease::GC::PENDING_ADDRESS.set(lease.buffer.address)
  end

  # The largest buffer the settings allow, so one held per connection stands
  # far above everything else an upgraded connection keeps.
  UPGRADE_SPEC_BUFFER_BYTESIZE = Amber::Configuration::RequestSlotsConfig::MAX_BUFFER_BYTESIZE

  # A WebSocket handler that, like Amber's and stdlib's, keeps the request's
  # context for the connection's life, and counts the connections it holds.
  private class HoldingWebSockets
    getter upgraded_count = Atomic(Int32).new(0)

    def handler : HTTP::Handler
      # stdlib's handler keeps the context in its upgrade block.
      HTTP::WebSocketHandler.new do |_web_socket, _context|
        @upgraded_count.add(1)
      end
    end
  end

  # Server settings with every HTTP/1.1 deadline off and the largest
  # response buffer, request slots off unless *request_slots_on*.
  private def settings_for_upgrade(request_slots_on : Bool = false, max_connections : UInt32 = 0_u32) : Amber::Configuration::ServerConfig
    server_settings = Amber::Configuration::ServerConfig.new
    server_settings.keep_alive_timeout_seconds = 0
    server_settings.max_connections = max_connections
    server_settings.request_slots.buffer_bytesize = UPGRADE_SPEC_BUFFER_BYTESIZE
    if request_slots_on
      server_settings.request_slots.enabled = true
      server_settings.request_slots.count = 4
    end
    server_settings
  end

  private def build_and_listen_for_upgrade(handler : HTTP::Handler, server_settings : Amber::Configuration::ServerConfig) : {Amber::HTTP2::DualProtocolServer, Int32}
    server = Amber::Server::BuildHTTPServer.new(handler, server_settings).perform
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    spawn { server.listen }
    {server, address.port}
  end

  # A client socket that buffers nothing, so the client side adds no buffer
  # to the heap the spec measures.
  private def unbuffered_client(port : Int32) : TCPSocket
    socket = TCPSocket.new("127.0.0.1", port)
    socket.sync = true
    socket.read_buffering = false
    socket.read_timeout = 5.seconds
    socket
  end

  # Sends a WebSocket upgrade head on *socket* and returns the response
  # head, read a byte at a time.
  private def upgrade_to_web_socket(socket : TCPSocket) : String
    socket << "GET /socket HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" \
              "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
    read_response_head(socket)
  end

  # Reads a response head from *socket* a byte at a time, so the socket
  # buffers nothing; returns what it read when the server closes first.
  private def read_response_head(socket : TCPSocket) : String
    head = IO::Memory.new
    byte = Bytes.new(1)
    until head.bytesize >= 4 && head.to_slice[-4, 4] == "\r\n\r\n".to_slice
      break if socket.read(byte) == 0
      head.write(byte)
    end
    head.to_s
  end

  # The bytes the collector's heap holds after two full collections.
  private def live_heap_bytes : Int64
    2.times { GC.collect }
    stats = GC.stats
    (stats.heap_size - stats.free_bytes).to_i64
  end

  # Waits up to five seconds for the block to hold.
  private def wait_for_upgrades(&) : Bool
    500.times do
      return true if yield
      sleep 10.milliseconds
    end
    yield
  end

  # Opens *count* connections to *port*, then upgrades each to a WebSocket,
  # and returns the heap bytes each upgrade added.
  private def heap_bytes_per_upgrade(port : Int32, holder : HoldingWebSockets, count : Int32, list_of_sockets : Array(TCPSocket)) : Int64
    count.times { list_of_sockets << unbuffered_client(port) }
    # Each server connection is now waiting for its request head.
    sleep 100.milliseconds
    live_before_upgrades = live_heap_bytes
    list_of_sockets.each do |socket|
      upgrade_to_web_socket(socket).should start_with("HTTP/1.1 101 Switching Protocols\r\n")
    end
    wait_for_upgrades { holder.upgraded_count.get == count }.should be_true
    (live_heap_bytes - live_before_upgrades) // count
  end

  describe "An HTTP/1.1 connection upgraded to a WebSocket through BuildHTTPServer" do
    {false, true}.each do |request_slots_on|
      context "with request slots #{request_slots_on ? "on" : "off"}" do
        it "holds no response buffer for the WebSocket's life" do
          holder = HoldingWebSockets.new
          server, port = build_and_listen_for_upgrade(holder.handler, settings_for_upgrade(request_slots_on))
          list_of_sockets = [] of TCPSocket
          begin
            bytes_per_upgrade = heap_bytes_per_upgrade(port, holder, 32, list_of_sockets)
            # A buffer held per connection adds at least 1 MiB each; what an
            # upgraded connection keeps besides (its request, context,
            # WebSocket and the socket's own write buffer) is a small part.
            bytes_per_upgrade.should be < UPGRADE_SPEC_BUFFER_BYTESIZE // 4
            if pool = server.request_slot_pool
              pool.all_slots_free?.should be_true
              pool.slot_miss_count.should eq 0
            end
          ensure
            list_of_sockets.each(&.close)
            server.close
          end
        end
      end
    end

    context "with request slots on and every slot taken, so each 101 is written on a heap fallback lease" do
      it "holds no response buffer for the WebSocket's life" do
        holder = HoldingWebSockets.new
        server, port = build_and_listen_for_upgrade(holder.handler, settings_for_upgrade(request_slots_on: true))
        pool = server.request_slot_pool
        fail "request slots on built no pool" unless pool
        list_of_taken_slots = [] of Amber::Server::RequestSlot
        while slot = pool.try_take
          list_of_taken_slots << slot
        end
        list_of_sockets = [] of TCPSocket
        begin
          bytes_per_upgrade = heap_bytes_per_upgrade(port, holder, 32, list_of_sockets)
          bytes_per_upgrade.should be < UPGRADE_SPEC_BUFFER_BYTESIZE // 4
          pool.slot_miss_count.should eq 32
          list_of_taken_slots.size.should eq 4
        ensure
          list_of_sockets.each(&.close)
          server.close
        end
      end
    end

    it "keeps holding every connection to server.max_connections, and serves the next once a WebSocket closes" do
      holder = HoldingWebSockets.new
      server, port = build_and_listen_for_upgrade(holder.handler, settings_for_upgrade(max_connections: 2))
      limit = server.connection_limit
      fail "server.max_connections 2 built no connection limit" unless limit
      list_of_sockets = [] of TCPSocket
      begin
        2.times do
          socket = unbuffered_client(port)
          list_of_sockets << socket
          upgrade_to_web_socket(socket).should start_with("HTTP/1.1 101")
        end
        wait_for_upgrades { limit.open_connection_count == 2 }.should be_true

        waiting_socket = unbuffered_client(port)
        list_of_sockets << waiting_socket
        waiting_socket.read_timeout = 300.milliseconds
        expect_raises(IO::TimeoutError, "Read timed out") { upgrade_to_web_socket(waiting_socket) }

        # Closing one WebSocket gives back its connection slot exactly once:
        # the waiting connection is served and the count is 2 again, not 1.
        list_of_sockets.first.close
        waiting_socket.read_timeout = 5.seconds
        read_response_head(waiting_socket).should start_with("HTTP/1.1 101")
        wait_for_upgrades { holder.upgraded_count.get == 3 }.should be_true
        limit.open_connection_count.should eq 2
      ensure
        list_of_sockets.each { |socket| socket.close unless socket.closed? }
        server.close
      end
    end
  end

  # Upgrades every request with 101, recording the connection's lease while
  # the response is open and what the response and its source hold while
  # the upgrade handler runs.
  private class UpgradingAndRecordingLeases
    getter lease_while_open : Amber::Server::RequestSlotLease? = nil
    getter generation_while_open = 0_u64
    getter? lease_bound_while_open = false
    getter? lease_free_during_upgrade = false
    getter? buffer_freed_during_upgrade = false
    getter? allocation_released_during_upgrade = false
    getter generation_during_upgrade = 0_u64
    getter? source_holds_lease_during_upgrade = true
    getter writer_count_during_upgrade = -1
    getter pool_free_count_during_upgrade = -1

    def initialize(@pool : Amber::Server::RequestSlotPool?)
    end

    def call(context : HTTP::Server::Context) : Nil
      response = context.response
      raise "RequestLoop made a #{response.class}, not a SlotResponse" unless response.is_a?(Amber::Server::SlotResponse)
      response.status = HTTP::Status::SWITCHING_PROTOCOLS
      response.headers["Upgrade"] = "test"
      response.upgrade do |_io|
        if lease = @lease_while_open
          @lease_free_during_upgrade = lease.free?
          @buffer_freed_during_upgrade = lease.buffer.null?
          @allocation_released_during_upgrade = Amber::Server::HeapRequestSlotLease::GC::PENDING_ADDRESS.get == 0
          @generation_during_upgrade = lease.generation
        end
        @source_holds_lease_during_upgrade = !response.source.connection_lease.nil?
        @writer_count_during_upgrade = response.slot_output.writer_count
        if pool = @pool
          @pool_free_count_during_upgrade = pool.free_count
        end
      end
      if pool = @pool
        @lease_while_open = pool.list_of_slots.find { |slot| !slot.free? }
      else
        @lease_while_open = response.source.connection_lease
      end
      if lease = @lease_while_open
        watch_upgrade_buffer(lease)
        @lease_bound_while_open = !lease.free?
        @generation_while_open = lease.generation
      end
    end
  end

  describe "Amber::Server::RequestLoop handing a connection to an upgrade handler" do
    after_each do
      Amber::Server::HeapRequestSlotLease::GC::PENDING_ADDRESS.set(0_u64)
    end

    context "with request slots off" do
      it "counts the 101 on the connection's lease, releases it once, and frees its buffer before the handler runs" do
        recorder = UpgradingAndRecordingLeases.new(nil)
        request_loop = Amber::Server::RequestLoop.new(nil, 4096) { |context| recorder.call(context) }
        output = IO::Memory.new
        request_loop.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n"), output)

        output.to_s.should start_with("HTTP/1.1 101 Switching Protocols\r\n")
        recorder.lease_while_open.should_not be_nil
        recorder.lease_bound_while_open?.should be_true
        # Bound once (generation 1); released once with no write in flight,
        # the only state in which its buffer is freed, and the lease can
        # never be bound again (generation 0).
        recorder.generation_while_open.should eq 1
        recorder.buffer_freed_during_upgrade?.should be_true
        recorder.allocation_released_during_upgrade?.should be_true
        recorder.generation_during_upgrade.should eq 0
        recorder.writer_count_during_upgrade.should eq 0
        recorder.source_holds_lease_during_upgrade?.should be_false
      end
    end

    context "with request slots on and the pool empty" do
      it "writes the 101 on a heap fallback lease and frees its buffer before the handler runs" do
        pool = Amber::Server::RequestSlotPool.new(1, 4096)
        taken = pool.try_take.should_not be_nil
        held_lease : Amber::Server::RequestSlotLease? = nil
        held_buffer_is_null = false
        allocation_released = false
        request_loop = Amber::Server::RequestLoop.new(pool) do |context|
          response = context.response.as?(Amber::Server::SlotResponse)
          raise "RequestLoop made a #{context.response.class}, not a SlotResponse" unless response
          response.status = HTTP::Status::SWITCHING_PROTOCOLS
          response.headers["Upgrade"] = "test"
          response.upgrade do |_io|
            installed_lease = response.slot_output.@lease.get
            held_lease = installed_lease
            held_buffer_is_null = installed_lease.nil? || installed_lease.buffer.null?
            allocation_released = Amber::Server::HeapRequestSlotLease::GC::PENDING_ADDRESS.get == 0
          end
          lease = response.slot_output.@lease.get
          fail "Expected a heap fallback for the 101" unless lease.is_a?(Amber::Server::HeapRequestSlotLease)
          watch_upgrade_buffer(lease)
        end
        output = IO::Memory.new
        request_loop.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n"), output)

        output.to_s.should start_with("HTTP/1.1 101 Switching Protocols\r\n")
        pool.slot_miss_count.should eq 1
        held_lease.should be_a(Amber::Server::HeapRequestSlotLease)
        held_buffer_is_null.should be_true
        allocation_released.should be_true
        taken.free?.should be_true
      end
    end

    context "with request slots on" do
      it "counts the 101 on a pool slot and gives it back exactly once before the handler runs" do
        pool = Amber::Server::RequestSlotPool.new(1, 4096, poison_on_release: true)
        recorder = UpgradingAndRecordingLeases.new(pool)
        request_loop = Amber::Server::RequestLoop.new(pool) { |context| recorder.call(context) }
        output = IO::Memory.new
        request_loop.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n"), output)

        output.to_s.should start_with("HTTP/1.1 101 Switching Protocols\r\n")
        recorder.lease_while_open.should_not be_nil
        recorder.lease_bound_while_open?.should be_true
        recorder.generation_while_open.should eq 1
        recorder.lease_free_during_upgrade?.should be_true
        recorder.buffer_freed_during_upgrade?.should be_false
        recorder.allocation_released_during_upgrade?.should be_false
        recorder.generation_during_upgrade.should eq 1
        recorder.writer_count_during_upgrade.should eq 0
        recorder.pool_free_count_during_upgrade.should eq 1
        pool.free_count.should eq 1
        pool.all_slots_free?.should be_true
        reused = pool.try_take.should_not be_nil
        reused.buffer.address.should eq Amber::Server::HeapRequestSlotLease::GC::PENDING_ADDRESS.get
      end
    end
  end
{% end %}
