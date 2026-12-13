require "../../spec_helper"
require "http/web_socket"

# Review 1 of #1544: many WebSocket upgrades, each of which frees the
# buffer its 101 was written on, run alongside full collections, keep-alive
# traffic whose bodies are checked byte for byte, WebSocket echoes, and a
# fiber kept from each upgrade request that keeps writing to the retired
# response while its buffer is reclaimed and the memory is handed to other
# connections. No write from a kept fiber may land, and no response or echo
# may change. With request slots on, every pool slot is taken first, so every
# response, each 101 included, is written on a heap fallback lease.
{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  UPGRADE_STRESS_SMALL_BODY            = String.build { |io| 1500.times { |index| io << ('a' + (index % 26)) } }
  UPGRADE_STRESS_LARGE_BODY            = String.build { |io| 70_000.times { |index| io << ('A' + (index % 26)) } }
  UPGRADE_STRESS_ROUNDS                =  15
  UPGRADE_STRESS_WEB_SOCKETS_PER_ROUND =  20
  UPGRADE_STRESS_TRAFFIC_FIBERS        =   4
  UPGRADE_STRESS_KEPT_WRITES           = 200
  UPGRADE_STRESS_ALL_KEPT_WRITES       = UPGRADE_STRESS_ROUNDS * UPGRADE_STRESS_WEB_SOCKETS_PER_ROUND * UPGRADE_STRESS_KEPT_WRITES
  # How long the spec waits, once the traffic and the WebSockets are done,
  # for the kept fibers to make their last writes. Each makes 200 writes and
  # four full collections, so the last upgrades' fibers are still writing
  # when the traffic ends; on a loaded macOS runner 200 ms was not enough.
  UPGRADE_STRESS_KEPT_WRITES_DEADLINE = 30.seconds

  # Serves `/socket` as an echoing WebSocket whose upgrade request leaves a
  # fiber writing to the retired response, and anything else as a small or
  # large plain-text body.
  private class UpgradeStressApp
    include HTTP::Handler

    getter kept_writes_refused_count = Atomic(Int32).new(0)
    getter kept_writes_accepted_count = Atomic(Int32).new(0)

    # How many kept writes have ended, landed or refused.
    def kept_writes_ended_count : Int32
      @kept_writes_refused_count.get + @kept_writes_accepted_count.get
    end

    def initialize
      @web_sockets = HTTP::WebSocketHandler.new do |web_socket, context|
        keep_writing_to_the_retired_response(context.response)
        web_socket.on_message { |message| web_socket.send(message) }
      end
    end

    def call(context : HTTP::Server::Context) : Nil
      if context.request.path == "/socket"
        @web_sockets.call(context)
        return
      end
      context.response.content_type = "text/plain"
      context.response.print(context.request.path == "/large" ? UPGRADE_STRESS_LARGE_BODY : UPGRADE_STRESS_SMALL_BODY)
    end

    private def keep_writing_to_the_retired_response(response : HTTP::Server::Response) : Nil
      spawn do
        UPGRADE_STRESS_KEPT_WRITES.times do |index|
          begin
            response.print("KEPT-WRITE-#{index}-" * 200)
            response.flush
            @kept_writes_accepted_count.add(1)
          rescue IO::Error
            @kept_writes_refused_count.add(1)
          end
          Fiber.yield
          GC.collect if index % 50 == 0
        end
      end
    end
  end

  # Sends keep-alive requests for small and large bodies, checking each body
  # byte for byte, with a full collection every seventh request.
  private def send_checked_keep_alive_traffic(port : Int32, fiber_index : Int32, list_of_failures : Channel(String)) : Nil
    client = HTTP::Client.new("127.0.0.1", port)
    (UPGRADE_STRESS_ROUNDS * 15).times do |index|
      path = (index + fiber_index).even? ? "/large" : "/small"
      expected_body = path == "/large" ? UPGRADE_STRESS_LARGE_BODY : UPGRADE_STRESS_SMALL_BODY
      begin
        response = client.get(path)
        unless response.status_code == 200 && response.body == expected_body
          list_of_failures.send("traffic #{fiber_index}/#{index} #{path}: status #{response.status_code}, #{response.body.bytesize} bytes")
        end
      rescue error : IO::Error | Socket::Error
        list_of_failures.send("traffic #{fiber_index}/#{index} raised #{error.class}: #{error.message}")
        client = HTTP::Client.new("127.0.0.1", port)
      end
      GC.collect if index % 7 == 0
    end
    client.close
  end

  # Opens WebSockets round after round, checks each echo, and closes half of
  # the open ones after every round so their connections end too.
  private def open_and_echo_web_sockets(port : Int32, list_of_failures : Channel(String)) : Nil
    list_of_open_web_sockets = [] of HTTP::WebSocket
    UPGRADE_STRESS_ROUNDS.times do |round|
      UPGRADE_STRESS_WEB_SOCKETS_PER_ROUND.times do |index|
        begin
          web_socket = HTTP::WebSocket.new("127.0.0.1", "/socket", port)
          received_messages = Channel(String).new(1)
          web_socket.on_message { |message| received_messages.send(message) }
          spawn do
            web_socket.run
          rescue IO::Error | Socket::Error
          end
          sent_text = "echo-#{round}-#{index}-" * 50
          web_socket.send(sent_text)
          select
          when echoed_text = received_messages.receive
            list_of_failures.send("echo #{round}/#{index} changed") unless echoed_text == sent_text
          when timeout(5.seconds)
            list_of_failures.send("echo #{round}/#{index} timed out")
          end
          list_of_open_web_sockets << web_socket
        rescue error : IO::Error | Socket::Error
          list_of_failures.send("upgrade #{round}/#{index} raised #{error.class}: #{error.message}")
        end
      end
      GC.collect
      list_of_open_web_sockets.shift(list_of_open_web_sockets.size // 2).each { |web_socket| close_quietly(web_socket) }
    end
    list_of_open_web_sockets.each { |web_socket| close_quietly(web_socket) }
  end

  # Check completion first so a final write observed at the deadline counts.
  private def wait_for_every_kept_write(app : UpgradeStressApp, deadline : Time::Instant = Time.instant + UPGRADE_STRESS_KEPT_WRITES_DEADLINE) : Nil
    while (ended = app.kept_writes_ended_count) < UPGRADE_STRESS_ALL_KEPT_WRITES
      if Time.instant >= deadline
        fail "30-second wait for kept writes expired (#{ended} of #{UPGRADE_STRESS_ALL_KEPT_WRITES} finished)"
      end
      sleep 10.milliseconds
    end
  end

  private def close_quietly(web_socket : HTTP::WebSocket) : Nil
    web_socket.close
  rescue IO::Error | Socket::Error
  end

  describe "HTTP/1.1 upgrades freeing their response buffers under load" do
    context "at the boundary: the last kept write ends at the deadline" do
      it "accepts all 60,000 completed writes" do
        app = UpgradeStressApp.new
        app.kept_writes_refused_count.add(UPGRADE_STRESS_ALL_KEPT_WRITES - 1)
        app.kept_writes_ended_count.should eq 59_999
        app.kept_writes_refused_count.add(1)
        wait_for_every_kept_write(app, Time.instant)
        app.kept_writes_ended_count.should eq 60_000
      end
    end

    context "just past the boundary: the wait expires with writes still outstanding" do
      it "names the deadline and the missing last write" do
        app = UpgradeStressApp.new
        app.kept_writes_refused_count.add(UPGRADE_STRESS_ALL_KEPT_WRITES - 1)
        expect_raises(Spec::AssertionFailed, "30-second wait for kept writes expired (59999 of 60000 finished)") do
          wait_for_every_kept_write(app, Time.instant)
        end
      end

      it "reports a wait with no completed writes" do
        app = UpgradeStressApp.new
        expect_raises(Spec::AssertionFailed, "30-second wait for kept writes expired (0 of 60000 finished)") do
          wait_for_every_kept_write(app, Time.instant)
        end
      end
    end

    {false, true}.each do |request_slots_on|
      context "with request slots #{request_slots_on ? "on and every slot taken" : "off"}" do
        it "never lets a kept fiber's write land, and never changes a response or an echo" do
          server_settings = Amber::Configuration::ServerConfig.new
          server_settings.keep_alive_timeout_seconds = 0
          server_settings.max_connections = 0
          if request_slots_on
            server_settings.request_slots.enabled = true
          end
          app = UpgradeStressApp.new
          server = Amber::Server::BuildHTTPServer.new(app, server_settings).perform
          list_of_taken_slots = [] of Amber::Server::RequestSlot
          if pool = server.request_slot_pool
            while slot = pool.try_take
              list_of_taken_slots << slot
            end
          end
          port = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true).port
          spawn { server.listen }

          list_of_failures = Channel(String).new(10_000)
          finished = Channel(Nil).new
          UPGRADE_STRESS_TRAFFIC_FIBERS.times do |fiber_index|
            spawn do
              send_checked_keep_alive_traffic(port, fiber_index, list_of_failures)
              finished.send(nil)
            end
          end
          spawn do
            open_and_echo_web_sockets(port, list_of_failures)
            finished.send(nil)
          end
          (UPGRADE_STRESS_TRAFFIC_FIBERS + 1).times { finished.receive }
          begin
            wait_for_every_kept_write(app)
            GC.collect
          ensure
            server.close
          end

          collected_failures = [] of String
          while failure = (select
                when message = list_of_failures.receive then message
                else
                  nil
                end)
            collected_failures << failure
          end
          collected_failures.first(20).should be_empty
          app.kept_writes_accepted_count.get.should eq 0
          app.kept_writes_refused_count.get.should eq UPGRADE_STRESS_ALL_KEPT_WRITES
          if pool = server.request_slot_pool
            list_of_taken_slots.size.should eq pool.list_of_slots.size
            pool.slot_miss_count.should be > 0
          end
        end
      end
    end
  end
{% end %}
