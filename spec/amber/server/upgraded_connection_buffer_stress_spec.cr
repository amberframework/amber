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
  UPGRADE_STRESS_ALL_KEPT_WRITES       = (UPGRADE_STRESS_ROUNDS * UPGRADE_STRESS_WEB_SOCKETS_PER_ROUND * UPGRADE_STRESS_KEPT_WRITES).to_u16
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

    @progress_lock = Mutex.new
    @latest_completion : Time::Instant?
    getter kept_writes_refused_count = 0_u16
    getter kept_writes_accepted_count = 0_u16

    # Publishes the count and the writer's timestamp together. Writers can
    # take the lock in a different order from the one in which they finished.
    def record_kept_write(*, refused : Bool, completed_at : Time::Instant = Time.instant) : Nil
      @progress_lock.synchronize do
        if ended_count == UPGRADE_STRESS_ALL_KEPT_WRITES
          raise ArgumentError.new("more than #{UPGRADE_STRESS_ALL_KEPT_WRITES} kept writes")
        end
        if refused
          @kept_writes_refused_count += 1_u16
        else
          @kept_writes_accepted_count += 1_u16
        end
        latest = @latest_completion
        @latest_completion = completed_at if !latest || completed_at > latest
      end
    end

    private def ended_count : UInt16
      @kept_writes_refused_count + @kept_writes_accepted_count
    end

    # Reports a completion time only once all writers have finished.
    def kept_write_progress : Tuple(UInt16, Time::Instant?)
      @progress_lock.synchronize do
        ended = ended_count
        {ended, ended == UPGRADE_STRESS_ALL_KEPT_WRITES ? @latest_completion : nil}
      end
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
            record_kept_write(refused: false)
          rescue IO::Error
            record_kept_write(refused: true)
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

  # All producers have finished. Report a failed upgrade before waiting
  # for a writer that the failed upgrade could never start.
  private def finish_upgrade_traffic(app : UpgradeStressApp, list_of_failures : Channel(String), deadline : Time::Instant = Time.instant + UPGRADE_STRESS_KEPT_WRITES_DEADLINE) : Nil
    list_of_failures.close
    collected_failures = [] of String
    while failure = list_of_failures.receive?
      collected_failures << failure
    end
    collected_failures.should be_empty
    wait_for_every_kept_write(app, deadline)
  end

  # The observer may wake after the deadline for an on-time write.
  private def wait_for_every_kept_write(app : UpgradeStressApp, deadline : Time::Instant) : UInt16
    wait_for_every_kept_write(app, deadline) { |_| nil }
  end

  # Report the first incomplete snapshot after releasing the writer lock.
  # Return the count from the very snapshot that satisfied the deadline.
  private def wait_for_every_kept_write(app : UpgradeStressApp, deadline : Time::Instant, & : UInt16 -> Nil) : UInt16
    first_poll = true
    loop do
      now = Time.instant
      ended, completed_at = app.kept_write_progress
      if completed_at
        if completed_at > deadline
          fail "30-second wait for kept writes expired (#{ended} of #{UPGRADE_STRESS_ALL_KEPT_WRITES} finished, final write late)"
        end
        return ended
      end
      if now >= deadline
        fail "30-second wait for kept writes expired (#{ended} of #{UPGRADE_STRESS_ALL_KEPT_WRITES} finished)"
      end
      if first_poll
        first_poll = false
        yield ended
      end
      sleep 10_u8.milliseconds
    end
  end

  private def app_waiting_for_last_write(deadline : Time::Instant) : UpgradeStressApp
    app = UpgradeStressApp.new
    app.kept_write_progress.should eq({0_u16, nil})
    (UPGRADE_STRESS_ALL_KEPT_WRITES - 1_u16).times do
      app.record_kept_write(refused: true, completed_at: deadline - 1_u8.nanoseconds)
    end
    app.kept_write_progress.should eq({59_999_u16, nil})
    app
  end

  private def close_quietly(web_socket : HTTP::WebSocket) : Nil
    web_socket.close
  rescue IO::Error | Socket::Error
  end

  describe "HTTP/1.1 upgrades freeing their response buffers under load" do
    context "at the boundary: the last kept write ends at the deadline" do
      it "accepts all 60,000 completed writes" do
        deadline = Time.instant
        app = app_waiting_for_last_write(deadline)
        app.record_kept_write(refused: true, completed_at: deadline)
        wait_for_every_kept_write(app, deadline)
        app.kept_write_progress.should eq({60_000_u16, deadline})
        app.kept_writes_refused_count.should eq 60_000_u16
        app.kept_writes_accepted_count.should eq 0_u16
        error = expect_raises(ArgumentError) do
          app.record_kept_write(refused: true)
        end
        error.message.should eq "more than 60000 kept writes"
        app.kept_write_progress.should eq({60_000_u16, deadline})
        error = expect_raises(ArgumentError) do
          app.record_kept_write(refused: false)
        end
        error.message.should eq "more than 60000 kept writes"
        app.kept_write_progress.should eq({60_000_u16, deadline})
        app.kept_writes_refused_count.should eq 60_000_u16
        app.kept_writes_accepted_count.should eq 0_u16
      end
    end

    context "just past the boundary: the wait expires" do
      it "rejects a final write one nanosecond late even when the observer sees all writes" do
        deadline = Time.instant
        app = app_waiting_for_last_write(deadline)
        late = deadline + 1_u8.nanoseconds
        app.record_kept_write(refused: false, completed_at: late)
        app.kept_write_progress.should eq({60_000_u16, late})
        error = expect_raises(Spec::AssertionFailed) do
          wait_for_every_kept_write(app, deadline)
        end
        error.message.should eq "30-second wait for kept writes expired (60000 of 60000 finished, final write late)"
      end

      it "keeps the late completion when an earlier writer takes the lock last" do
        deadline = Time.instant
        late = deadline + 1_u8.nanoseconds
        app = UpgradeStressApp.new
        (UPGRADE_STRESS_ALL_KEPT_WRITES - 2_u16).times do
          app.record_kept_write(refused: true, completed_at: deadline - 1_u8.nanoseconds)
        end
        app.kept_write_progress.should eq({59_998_u16, nil})
        app.record_kept_write(refused: true, completed_at: late)
        app.kept_write_progress.should eq({59_999_u16, nil})
        app.kept_writes_refused_count.should eq 59_999_u16
        app.kept_writes_accepted_count.should eq 0_u16
        app.record_kept_write(refused: false, completed_at: deadline)
        app.kept_write_progress.should eq({60_000_u16, late})
        app.kept_writes_refused_count.should eq 59_999_u16
        app.kept_writes_accepted_count.should eq 1_u16
        error = expect_raises(Spec::AssertionFailed) do
          wait_for_every_kept_write(app, deadline)
        end
        error.message.should eq "30-second wait for kept writes expired (60000 of 60000 finished, final write late)"
        app.kept_write_progress.should eq({60_000_u16, late})
      end

      it "names the deadline and the missing last write" do
        deadline = Time.instant
        app = app_waiting_for_last_write(deadline)
        error = expect_raises(Spec::AssertionFailed) do
          wait_for_every_kept_write(app, deadline)
        end
        error.message.should eq "30-second wait for kept writes expired (59999 of 60000 finished)"
      end

      it "reports a failed upgrade before the deadline for its missing writer" do
        app = UpgradeStressApp.new
        list_of_failures = Channel(String).new(1_u8.to_i32)
        list_of_failures.send("upgrade 0/0 raised IO::Error: closed")
        error = expect_raises(Spec::AssertionFailed) do
          finish_upgrade_traffic(app, list_of_failures, Time.instant)
        end
        error.message.should eq %(Expected: ["upgrade 0/0 raised IO::Error: closed"] to be empty)
        list_of_failures.receive?.should be_nil
        app.kept_write_progress.should eq({0_u16, nil})
      end

      it "reports a wait with no completed writes" do
        app = UpgradeStressApp.new
        list_of_failures = Channel(String).new
        error = expect_raises(Spec::AssertionFailed) do
          finish_upgrade_traffic(app, list_of_failures, Time.instant)
        end
        error.message.should eq "30-second wait for kept writes expired (0 of 60000 finished)"
      end

      {19_u8, 20_u8}.each do |traffic_failures|
        it "keeps the upgrade error after #{traffic_failures} traffic failures" do
          app = UpgradeStressApp.new
          list_of_failures = Channel(String).new(21_u8.to_i32)
          expected = [] of String
          traffic_failures.times do |index|
            failure = "traffic 0/#{index} failed"
            list_of_failures.send(failure)
            expected << failure
          end
          upgrade = "upgrade 0/0 raised IO::Error: closed"
          list_of_failures.send(upgrade)
          expected << upgrade
          error = expect_raises(Spec::AssertionFailed) do
            finish_upgrade_traffic(app, list_of_failures, Time.instant)
          end
          error.message.should eq "Expected: #{expected.pretty_inspect} to be empty"
          list_of_failures.receive?.should be_nil
          app.kept_write_progress.should eq({0_u16, nil})
        end
      end
    end

    it "wakes an already polling observer when the final write is published" do
      deadline = Time.instant + 5_u8.seconds
      app = app_waiting_for_last_write(deadline)
      polling = Channel(UInt16).new(1)
      returned = Channel(UInt16).new(1)
      observer = spawn do
        count = wait_for_every_kept_write(app, deadline) do |incomplete|
          polling.send(incomplete)
        end
        returned.send(count)
      end
      select
      when observed = polling.receive
        observed.should eq 59_999_u16
      when premature = returned.receive
        fail "observer returned at #{premature} before the final write"
      when timeout(5_u8.seconds)
        fail "observer missed the incomplete write snapshot"
      end
      observer.dead?.should be_false
      app.kept_write_progress.should eq({59_999_u16, nil})
      app.record_kept_write(refused: true, completed_at: deadline)
      select
      when completed = returned.receive
        completed.should eq 60_000_u16
      when timeout(5_u8.seconds)
        fail "observer missed the final write"
      end
      500_u16.times do
        break if observer.dead?
        sleep 10_u8.milliseconds
      end
      observer.dead?.should be_true
      app.kept_write_progress.should eq({60_000_u16, deadline})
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
            finish_upgrade_traffic(app, list_of_failures)
            GC.collect
          ensure
            server.close
          end

          app.kept_writes_accepted_count.should eq 0_u16
          app.kept_writes_refused_count.should eq UPGRADE_STRESS_ALL_KEPT_WRITES
          if pool = server.request_slot_pool
            list_of_taken_slots.size.should eq pool.list_of_slots.size
            pool.slot_miss_count.should be > 0
          end
        end
      end
    end
  end
{% end %}
