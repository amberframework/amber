# Several fibers on 4 threads writing one response (design AC12, review 1,
# finding M1, from the reviewer's probe): each output runs its calls one
# at a time, so no write passes the end of its buffer into a neighboring
# slot, `@out_count` never exceeds the buffer, and the response carries
# exactly what its own writers wrote.
require "../../spec_helper"
require "../../support/slot_fuzz_records"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private module ConcurrentWriters
    WRITERS     =   4
    ROUNDS      = 300
    RECORD_TEXT = "SeveralWritersShareOneResponse42"
    # The neighbor slot's fill.
    NEIGHBOR_BYTE = 'B'.ord.to_u8

    class_getter context : Fiber::ExecutionContext::Parallel { Fiber::ExecutionContext::Parallel.new("concurrent-writers", 4) }

    # Runs `WRITERS` writers of `SlotFuzzRecords` on *output* on 4 threads,
    # each checking *buffered* after every write; returns the largest
    # `@out_count` seen.
    def self.write_all(output : IO, buffered : -> Int32) : Int32
      most_buffered = Atomic(Int32).new(0)
      done = Channel(Exception?).new(WRITERS)
      WRITERS.times do |writer|
        context.spawn do
          SlotFuzzRecords.write_records(output, RECORD_TEXT, writer) { most_buffered.max(buffered.call) }
          done.send(nil)
        rescue error
          done.send(error)
        end
      end
      WRITERS.times do
        if error = done.receive
          raise error
        end
      end
      most_buffered.get
    end

    def self.fill_neighbor(slot : Amber::Server::RequestSlot) : Nil
      Slice.new(slot.buffer, slot.bytesize).fill(NEIGHBOR_BYTE)
    end

    def self.neighbor_changed_bytes(slot : Amber::Server::RequestSlot) : Int32
      Slice.new(slot.buffer, slot.bytesize).count { |byte| byte != NEIGHBOR_BYTE }
    end
  end

  # A connection that keeps what it is given, safe on any thread.
  private class RecordingConnection < IO
    @lock = Mutex.new
    @bytes = IO::Memory.new

    def read(slice : Bytes) : Int32
      0
    end

    def write(slice : Bytes) : Nil
      @lock.synchronize { @bytes.write(slice) }
    end

    # Everything written so far.
    def raw : String
      @lock.synchronize { @bytes.to_s }
    end

    def clear : Nil
      @lock.synchronize { @bytes.clear }
    end

    # What follows the head of the one HTTP/1.1 response written.
    def body : String
      raw.split("\r\n\r\n", 2)[1]? || ""
    end
  end

  # HTTP/2 outputs that keep the body bytes they would send, instead of
  # sending them to a stream.
  private class RecordingSlotStreamOutput < Amber::HTTP2::StreamResponse::SlotStreamOutput
    getter recorded = RecordingConnection.new

    private def unbuffered_write(slice : Bytes) : Nil
      @recorded.write(slice)
    end
  end

  private class RecordingPooledStreamOutput < Amber::HTTP2::StreamResponse::PooledStreamOutput
    getter recorded = RecordingConnection.new

    private def unbuffered_write(slice : Bytes) : Nil
      @recorded.write(slice)
    end
  end

  private class ConcurrentWritersNoopHandler
    include HTTP::Handler

    def call(context : HTTP::Server::Context) : Nil
    end
  end

  private def concurrent_writers_stream(stream_id : Int32) : Amber::HTTP2::Stream
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, ConcurrentWritersNoopHandler.new, policy)
    Amber::HTTP2::Stream.new(connection, stream_id, [] of ::Mica::HPACK::Header, false)
  end

  describe "several writers on one response, on 4 threads" do
    {true, false}.each do |slots|
      it "HTTP/1.1 with request slots #{slots ? "on" : "off"}: no neighbor byte changes, @out_count stays within the buffer, and the body is exactly its writers' records" do
        pool = slots ? Amber::Server::RequestSlotPool.new(2, 4096) : nil
        neighbor = pool.try &.list_of_slots[1]
        neighbor.try { |slot| ConcurrentWriters.fill_neighbor(slot) }
        source = Amber::Server::RequestSlotSource.new(pool, 4096)
        total = SlotFuzzRecords.total_bytesize(ConcurrentWriters::RECORD_TEXT, ConcurrentWriters::WRITERS)
        ConcurrentWriters::ROUNDS.times do |round|
          connection = RecordingConnection.new
          response = Amber::Server::SlotResponse.new(connection, source)
          response.headers["Content-Length"] = total.to_s
          output = response.slot_output
          most_buffered = ConcurrentWriters.write_all(response, -> { output.@out_count })
          response.close
          response.retire
          most_buffered.should be <= source.buffer_bytesize
          if mismatch = SlotFuzzRecords.mismatch(ConcurrentWriters::RECORD_TEXT, ConcurrentWriters::WRITERS, connection.body)
            fail "round #{round}: #{mismatch}"
          end
          if slot = neighbor
            ConcurrentWriters.neighbor_changed_bytes(slot).should eq 0
          end
        end
        pool.try &.all_slots_free?.should(be_true)
      end

      it "HTTP/2 with request slots #{slots ? "on (slot output)" : "off (pooled output through its handle)"}: no neighbor byte changes, @out_count stays within the buffer, and the body is exactly its writers' records" do
        pool = slots ? Amber::Server::RequestSlotPool.new(2, 4096) : nil
        neighbor = pool.try &.list_of_slots[1]
        neighbor.try { |slot| ConcurrentWriters.fill_neighbor(slot) }
        buffer_bytesize = pool ? pool.buffer_bytesize : 4_096_u32
        pooled = RecordingPooledStreamOutput.new(nil, buffer_bytesize)
        ConcurrentWriters::ROUNDS.times do |round|
          stream = concurrent_writers_stream(1 + 2 * round)
          if pool
            slot_output = RecordingSlotStreamOutput.new(stream, Amber::Server::RequestSlotSource.new(pool, 4096))
            output = slot_output
            recorded = slot_output.recorded
            response = Amber::HTTP2::StreamResponse.new(stream, slot_output)
          else
            pooled.recorded.clear
            generation = pooled.bind_for(stream).should_not be_nil
            output = pooled
            recorded = pooled.recorded
            response = Amber::HTTP2::StreamResponse.new(stream, pooled, pooled.lease, generation)
          end
          most_buffered = ConcurrentWriters.write_all(response, -> { output.@out_count })
          response.flush
          retired = response.retire.should_not be_nil
          retired[1].should be_true
          most_buffered.should be <= buffer_bytesize
          if mismatch = SlotFuzzRecords.mismatch(ConcurrentWriters::RECORD_TEXT, ConcurrentWriters::WRITERS, recorded.raw)
            fail "round #{round}: #{mismatch}"
          end
          if slot = neighbor
            ConcurrentWriters.neighbor_changed_bytes(slot).should eq 0
          end
        end
        pool.try &.all_slots_free?.should(be_true)
      end
    end
  end
{% end %}
