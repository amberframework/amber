require "../../spec_helper"

describe Amber::HTTP2::SocketWriteRight do
  describe "#take_on_credit" do
    it "takes the right and spends the credit, down to the last byte" do
      write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
      write_right.lend_credit(Int32::MAX, 16_384)
      write_right.take_on_credit(Int32::MAX, 16_385_u32).should be_false
      write_right.held?.should be_false
      write_right.take_on_credit(Int32::MAX, 16_000_u32).should be_true
      write_right.held?.should be_true
      write_right.give_up.should be_false
      write_right.take_on_credit(Int32::MAX, 385_u32).should be_false
      write_right.take_on_credit(Int32::MAX, 384_u32).should be_true
      write_right.give_up.should be_false
      write_right.take_back_credit.should eq({Int32::MAX, 0})
    end

    context "at the boundary: the most credit, and no bytes at all" do
      it "spends the whole credit in one step, and an empty frame none" do
        write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
        most_credit_bytesize = Amber::HTTP2::SocketWriteRight::MOST_CREDIT_BYTESIZE
        most_credit_bytesize.should eq 16_384
        write_right.lend_credit(1, most_credit_bytesize.to_u16)
        write_right.take_on_credit(1, 0_u32).should be_true
        write_right.give_up.should be_false
        write_right.take_on_credit(1, most_credit_bytesize.to_u32).should be_true
        write_right.give_up.should be_false
        write_right.take_back_credit.should eq({1, 0})
      end
    end

    context "just past the boundary: more than the most credit, and an unlent right" do
      it "takes nothing, and leaves the credit whole" do
        write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
        write_right.take_on_credit(1, 0_u32).should be_false
        write_right.lend_credit(1, 16_384_u16)
        {16_385_u32, Int32::MAX.to_u32 + 14, UInt32::MAX}.each do |bytesize|
          write_right.take_on_credit(1, bytesize).should be_false
        end
        write_right.held?.should be_false
        write_right.take_back_credit.should eq({1, 16_384})
      end
    end

    it "takes nothing for another stream than the one the credit was lent to" do
      write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
      write_right.lend_credit(3, 100)
      write_right.take_on_credit(1, 10_u32).should be_false
      write_right.take_on_credit(3, 10_u32).should be_true
    end

    it "takes nothing while a fiber holds the right or a writer is asked for" do
      write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
      write_right.lend_credit(1, 100)
      write_right.take_or_ask.should be_true
      write_right.take_on_credit(1, 10_u32).should be_false
      write_right.take_or_ask.should be_false
      write_right.give_up.should be_true
      # Asked for, not yet there: what waits goes first.
      write_right.take_on_credit(1, 10_u32).should be_false
      write_right.take_or_ask.should be_true
      write_right.writer_asked?.should be_false
      write_right.give_up.should be_false
      write_right.take_back_credit.should eq({1, 100})
    end
  end

  describe "#take_back_credit" do
    context "at the boundary: the whole credit, and its last byte" do
      it "returns all of it unspent, and one byte when one is left" do
        write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
        write_right.lend_credit(Int32::MAX, 16_384)
        write_right.take_back_credit.should eq({Int32::MAX, 16_384})
        write_right.lend_credit(Int32::MAX, 16_384)
        write_right.take_on_credit(Int32::MAX, 16_383_u32).should be_true
        write_right.take_back_credit.should eq({Int32::MAX, 1})
      end
    end

    context "just past the boundary: no credit lent" do
      it "returns none, and refuses even an empty frame" do
        write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
        write_right.take_back_credit.should eq({0, 0})
        write_right.take_on_credit(1, 0_u32).should be_false
      end
    end

    it "returns the unused credit once, and leaves a holder its right and its request for a writer" do
      write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
      write_right.take_back_credit.should eq({0, 0})
      write_right.lend_credit(5, 1_000)
      write_right.take_on_credit(5, 300_u32).should be_true
      write_right.ask_for_writer
      write_right.take_back_credit.should eq({5, 700})
      write_right.take_back_credit.should eq({0, 0})
      write_right.give_up.should be_true
      write_right.take_on_credit(5, 1_u32).should be_false
    end
  end

  describe "#give_up_and_take_back_credit" do
    context "at the boundary: the whole credit, and its last byte" do
      it "returns all of it unspent, and one byte when one is left" do
        write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
        write_right.lend_credit(Int32::MAX, 16_384)
        write_right.give_up_and_take_back_credit.should eq({Int32::MAX, 16_384})
        write_right.lend_credit(Int32::MAX, 16_384)
        write_right.take_on_credit(Int32::MAX, 16_383_u32).should be_true
        write_right.give_up_and_take_back_credit.should eq({Int32::MAX, 1})
      end
    end

    context "just past the boundary: no credit lent" do
      it "returns none, and refuses even an empty frame" do
        write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
        write_right.take_for_direct_send
        write_right.give_up_and_take_back_credit.should eq({0, 0})
        write_right.take_on_credit(1, 0_u32).should be_false
      end
    end

    it "frees the right with no credit left to take it on" do
      write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
      write_right.lend_credit(5, 1_000)
      write_right.take_on_credit(5, 300_u32).should be_true
      write_right.give_up_and_take_back_credit.should eq({5, 700})
      write_right.held?.should be_false
      write_right.take_on_credit(5, 1_u32).should be_false
    end
  end

  {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
    it "gives the right to the fiber that asks, or tells the holder it was asked, as both act at once on two threads" do
      write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
      context = Fiber::ExecutionContext::Parallel.new("socket-write-right-release", 2)
      deadline = Time.instant + 3.seconds
      # The round the asker may start (-1 ends it), and the last it finished.
      started_round = Atomic(Int32).new(0)
      finished_round = Atomic(Int32).new(0)
      has_asker_taken = false
      finished = Channel({Int32, Int32}).new(1)
      context.spawn(name: "asks") do
        round = 1
        loop do
          while (started = started_round.get) == round - 1
            Intrinsics.pause
          end
          break if started == -1
          (round % 13).times { Intrinsics.pause }
          has_asker_taken = write_right.take_or_ask
          finished_round.set(round)
          round += 1
        end
      end
      context.spawn(name: "gives up") do
        round = 0
        count_of_lost_requests = 0
        while round < 500_000 && (round % 1_024 != 0 || Time.instant < deadline)
          write_right.take_for_direct_send
          round += 1
          started_round.set(round)
          (round % 17).times { Intrinsics.pause }
          was_asked = write_right.give_up
          while finished_round.get != round
            Intrinsics.pause
          end
          count_of_lost_requests += 1 unless was_asked || has_asker_taken
        end
        started_round.set(-1)
        finished.send({round, count_of_lost_requests})
      end
      round_count, count_of_lost_requests = finished.receive
      round_count.should be > 0
      count_of_lost_requests.should eq 0
    end

    it "gives the right to one fiber at a time, loses no request for a writer and no credit, on four threads" do
      write_right = Amber::HTTP2::SocketWriteRight.new(IO::Memory.new)
      context = Fiber::ExecutionContext::Parallel.new("socket-write-right", 4)
      # Stands for the connection's lock, its queue and its window.
      lock = Mutex.new
      list_of_queued = [] of Int32
      window = 100_000_000_i64
      # Changed only by the fiber that holds the right, with no other guard.
      count_of_holders = 0
      count_of_overlaps = 0
      count_of_written = 0
      count_of_sends_on_credit = 0_i64
      # Writes what is queued, as `ServeConnection#write_outbound`.
      write_queued = -> do
        is_done = !lock.synchronize { write_right.take_or_ask }
        until is_done
          count_of_overlaps += 1 unless (count_of_holders += 1) == 1
          is_done = lock.synchronize do
            count_of_written += list_of_queued.size
            is_empty = list_of_queued.empty?
            list_of_queued.clear
            count_of_holders -= 1
            write_right.give_up_with_nothing_to_write if is_empty
            is_empty
          end
        end
      end
      finished = Channel(Nil).new(4)
      2.times do
        context.spawn(name: "sends on credit") do
          sent = 0
          while sent < 100_000
            if write_right.take_on_credit(7, 10_u32)
              count_of_overlaps += 1 unless (count_of_holders += 1) == 1
              count_of_sends_on_credit += 1
              count_of_holders -= 1
              write_queued.call if write_right.give_up
              sent += 1
            else
              lock.synchronize do
                window += write_right.take_back_credit[1]
                window -= 1_000
                write_right.lend_credit(7, 1_000)
              end
              Fiber.yield
            end
          end
          finished.send(nil)
        end
      end
      2.times do
        context.spawn(name: "queues") do
          50_000.times do |index|
            lock.synchronize do
              list_of_queued << index
              window += write_right.take_back_credit[1]
            end
            write_queued.call
          end
          finished.send(nil)
        end
      end
      4.times { finished.receive }
      window += write_right.take_back_credit[1]

      count_of_overlaps.should eq 0
      count_of_sends_on_credit.should eq 200_000
      # Nobody writes any more: each queued item found a writer.
      count_of_written.should eq 100_000
      write_right.held?.should be_false
      window.should eq 100_000_000_i64 - 200_000 * 10
    end
  {% end %}
end
