require "../../spec_helper"

# Review 1 (M2): a response's upgrade writes as a counted call on its
# output, and a finished response cannot set an upgrade handler.
{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private def spec_slot_response(connection : IO = IO::Memory.new) : Amber::Server::SlotResponse
    Amber::Server::SlotResponse.new(connection, Amber::Server::RequestSlotSource.new(Amber::Server::RequestSlotPool.new(1, 4096), 4096))
  end

  describe Amber::Server::SlotResponse do
    describe "#upgrade" do
      it "writes the status line and headers to the connection and sets the handler, counted on the output" do
        connection = IO::Memory.new
        response = spec_slot_response(connection)
        response.status = HTTP::Status::SWITCHING_PROTOCOLS
        response.upgrade { |_io| }
        connection.to_s.should start_with("HTTP/1.1 101 Switching Protocols\r\n")
        response.upgrade_handler.should_not be_nil
        response.slot_output.writer_count.should eq 0
      end

      context "at the boundary: another fiber is running a call on the output" do
        it "waits for that call before it writes" do
          connection = IO::Memory.new
          response = spec_slot_response(connection)
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            response.slot_output.synchronize_calls do
              holding.send(nil)
              release.receive
            end
          end
          holding.receive
          upgraded = Channel(Nil).new(1)
          spawn do
            response.upgrade { |_io| }
            upgraded.send(nil)
          end
          sleep 10.milliseconds
          connection.to_s.should eq ""
          release.send(nil)
          upgraded.receive
          connection.to_s.should start_with("HTTP/1.1 200 OK")
        end
      end

      context "just past the boundary: the output closed (and retired) while the upgrade waited" do
        it "raises IO::Error, writes nothing and sets no handler" do
          connection = IO::Memory.new
          response = spec_slot_response(connection)
          response.headers["Content-Length"] = "0"
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            response.slot_output.synchronize_calls do
              holding.send(nil)
              release.receive
              response.slot_output.close
            end
          end
          holding.receive
          ending = Channel(String).new(1)
          spawn do
            response.upgrade { |_io| }
            ending.send("upgraded")
          rescue IO::Error
            ending.send("refused")
          end
          sleep 10.milliseconds
          release.send(nil)
          ending.receive.should eq "refused"
          response.upgrade_handler.should be_nil
          connection.to_s.scan("HTTP/1.1").size.should eq 1
        end
      end
    end

    describe "#upgrade_handler=" do
      it "sets the handler on an open response" do
        response = spec_slot_response
        handler = ->(_io : IO) { }
        response.upgrade_handler = handler
        response.upgrade_handler.should eq handler
      end

      context "at the boundary: the output is closed but the response not yet retired" do
        it "still sets it, as RequestLoop reads it only before it retires the response" do
          response = spec_slot_response
          response.slot_output.close
          response.upgrade_handler = ->(_io : IO) { }
          response.upgrade_handler.should_not be_nil
        end
      end

      context "just past the boundary: the response retired" do
        it "raises IO::Error" do
          response = spec_slot_response
          response.retire
          expect_raises(IO::Error) { response.upgrade_handler = ->(_io : IO) { } }
        end
      end
    end
  end

  describe Amber::Server::SlotOutput do
    describe "#counted_call" do
      it "runs the block counted on a lease it binds" do
        response = spec_slot_response
        output = response.slot_output
        writers = 0
        output.counted_call { writers = output.writer_count }
        writers.should eq 1
        output.writer_count.should eq 0
      end

      context "at the boundary: inside another call of the same fiber" do
        it "runs at once, counted twice" do
          response = spec_slot_response
          output = response.slot_output
          writers = 0
          output.counted_call { output.counted_call { writers = output.writer_count } }
          writers.should eq 2
        end
      end

      context "just past the boundary: the output retired" do
        it "raises IO::Error without running the block" do
          response = spec_slot_response
          response.retire
          ran = false
          expect_raises(IO::Error) { response.slot_output.counted_call { ran = true } }
          ran.should be_false
        end
      end
    end

    describe "#let_go_of_its_heap_buffer" do
      it "lets go of the buffer of the fresh heap lease a retired output wrote on, and leaves the connection's lease alone" do
        source = Amber::Server::RequestSlotSource.new(nil, 4096)
        # An open response keeps the connection's own lease bound, so the
        # next response's output writes on a fresh heap lease.
        open_response = Amber::Server::SlotResponse.new(IO::Memory.new, source)
        open_response.print("a")
        connection_lease = source.connection_lease.should_not be_nil
        response = Amber::Server::SlotResponse.new(IO::Memory.new, source)
        response.print("b")
        response.retire.should be_true
        fresh_lease = response.slot_output.@lease.get.should be_a(Amber::Server::HeapRequestSlotLease)
        fresh_lease.should_not be(connection_lease)

        response.slot_output.let_go_of_its_heap_buffer.should be_true
        fresh_lease.buffer.null?.should be_true
        connection_lease.buffer.null?.should be_false
        response.slot_output.let_go_of_its_heap_buffer.should be_false
        open_response.retire.should be_true
      end

      it "leaves a pool slot, which is back in the pool, alone" do
        pool = Amber::Server::RequestSlotPool.new(1, 4096)
        response = Amber::Server::SlotResponse.new(IO::Memory.new, Amber::Server::RequestSlotSource.new(pool, 4096))
        response.print("a")
        response.retire.should be_true
        response.slot_output.let_go_of_its_heap_buffer.should be_false
        slot = pool.list_of_slots.first
        slot.free?.should be_true
        slot.buffer.null?.should be_false
      end

      context "at the boundary: the output retired just as its last write left" do
        it "lets go of the pool miss's fallback buffer" do
          pool = Amber::Server::RequestSlotPool.new(1, 4096)
          pool.try_take.should_not be_nil
          response = Amber::Server::SlotResponse.new(IO::Memory.new, Amber::Server::RequestSlotSource.new(pool, 4096))
          response.print("a")
          response.retire.should be_true
          pool.slot_miss_count.should eq 1
          fallback_lease = response.slot_output.@lease.get.should be_a(Amber::Server::HeapRequestSlotLease)
          response.slot_output.let_go_of_its_heap_buffer.should be_true
          fallback_lease.buffer.null?.should be_true
        end
      end

      context "just past the boundary: the output is still open, or retired with a write in flight (quarantined)" do
        it "keeps the buffer for the writer" do
          pool = Amber::Server::RequestSlotPool.new(1, 4096)
          pool.try_take.should_not be_nil
          response = Amber::Server::SlotResponse.new(IO::Memory.new, Amber::Server::RequestSlotSource.new(pool, 4096))
          response.print("a")
          fallback_lease = response.slot_output.@lease.get.should be_a(Amber::Server::HeapRequestSlotLease)
          response.slot_output.let_go_of_its_heap_buffer.should be_false

          writing = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            response.slot_output.counted_call do
              writing.send(nil)
              release.receive
            end
          rescue IO::Error
          end
          writing.receive
          response.retire.should be_false
          response.slot_output.let_go_of_its_heap_buffer.should be_false
          fallback_lease.buffer.null?.should be_false
          release.send(nil)
        end
      end
    end

    describe "#try_synchronize_calls" do
      it "runs the block and returns true when no call is running" do
        spec_slot_response.slot_output.try_synchronize_calls { }.should be_true
      end

      context "at the boundary: the current fiber runs a call" do
        it "runs the block and returns true" do
          output = spec_slot_response.slot_output
          output.synchronize_calls { output.try_synchronize_calls { }.should be_true }
        end
      end

      context "just past the boundary: another fiber runs a call" do
        it "returns false at once" do
          output = spec_slot_response.slot_output
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            output.synchronize_calls do
              holding.send(nil)
              release.receive
            end
          end
          holding.receive
          output.try_synchronize_calls { }.should be_false
          release.send(nil)
        end
      end
    end
  end
{% end %}
