require "wait_group"
require "../../spec_helper"

ExampleDeadline.cover_this_file

describe Amber::HTTP2::BufferPool do
  it "hands out a small buffer for up to SMALL_BYTESIZE bytes and a large one above it" do
    pool = Amber::HTTP2::BufferPool.new
    pool.take(1).size.should eq Amber::HTTP2::BufferPool::SMALL_BYTESIZE
    pool.take(Amber::HTTP2::BufferPool::SMALL_BYTESIZE).size.should eq Amber::HTTP2::BufferPool::SMALL_BYTESIZE
    pool.take(Amber::HTTP2::BufferPool::SMALL_BYTESIZE + 1).size.should eq Amber::HTTP2::BufferPool::LARGE_BYTESIZE
    pool.take(Amber::HTTP2::BufferPool::LARGE_BYTESIZE + 1).size.should eq Amber::HTTP2::BufferPool::LARGE_BYTESIZE + 1
  end

  it "lends a buffer it was given back again" do
    pool = Amber::HTTP2::BufferPool.new
    small = pool.take(10)
    large = pool.take(20_000)
    pool.give_back(small)
    pool.give_back(large)
    pool.count_of_idle_buffers.should eq({1, 1})
    pool.take(100).to_unsafe.should eq small.to_unsafe
    pool.take(10_000).to_unsafe.should eq large.to_unsafe
    pool.count_of_idle_buffers.should eq({0, 0})
  end

  it "keeps neither a buffer of another size nor more than its idle cap of each size" do
    pool = Amber::HTTP2::BufferPool.new
    pool.give_back(Bytes.new(100))
    pool.give_back(pool.take(Amber::HTTP2::BufferPool::LARGE_BYTESIZE + 1))
    pool.count_of_idle_buffers.should eq({0, 0})
    list_of_small = Array.new(Amber::HTTP2::BufferPool::MAX_IDLE_SMALL_BUFFERS + 2) { Bytes.new(Amber::HTTP2::BufferPool::SMALL_BYTESIZE) }
    list_of_large = Array.new(Amber::HTTP2::BufferPool::MAX_IDLE_LARGE_BUFFERS + 2) { Bytes.new(Amber::HTTP2::BufferPool::LARGE_BYTESIZE) }
    (list_of_small + list_of_large).each { |buffer| pool.give_back(buffer) }
    pool.count_of_idle_buffers.should eq({Amber::HTTP2::BufferPool::MAX_IDLE_SMALL_BUFFERS, Amber::HTTP2::BufferPool::MAX_IDLE_LARGE_BUFFERS})
  end

  it "makes no new buffer in a steady load once a burst as large as its idle cap went back" do
    pool = Amber::HTTP2::BufferPool.new
    burst = Amber::HTTP2::BufferPool::MAX_IDLE_SMALL_BUFFERS
    3.times do
      list_of_in_flight = Array.new(burst) { pool.take(60) }
      list_of_in_flight.each { |buffer| pool.give_back(buffer) }
    end
    # Only the first burst made buffers; the next two reused all of them.
    pool.count_of_buffers_made.should eq burst
  end

  it "bounds the idle memory it keeps to 7 MiB" do
    idle_bytesize = Amber::HTTP2::BufferPool::MAX_IDLE_SMALL_BUFFERS * (Amber::HTTP2::BufferPool::SMALL_BYTESIZE + 1) +
                    Amber::HTTP2::BufferPool::MAX_IDLE_LARGE_BUFFERS * (Amber::HTTP2::BufferPool::LARGE_BYTESIZE + 1)
    idle_bytesize.should eq 7 * 1024 * 1024
  end

  # Execution contexts arrived in Crystal 1.22; on the lowest Crystal
  # shard.yml declares, the parallel example is left out.
  {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
    it "keeps every buffer given back at once from four threads, up to its idle cap" do
      cap = Amber::HTTP2::BufferPool::MAX_IDLE_LARGE_BUFFERS
      thread_count = 4
      list_of_buffers = Array.new(cap) { Bytes.new(Amber::HTTP2::BufferPool::LARGE_BYTESIZE) }
      context = BufferPoolRaceSpec.parallel_context
      BufferPoolRaceSpec::ROUND_COUNT.times do |round|
        pool = Amber::HTTP2::BufferPool.new
        is_started = Atomic(Bool).new(false)
        done = WaitGroup.new(thread_count)
        thread_count.times do |thread_index|
          context.spawn(name: "buffer pool race #{thread_index}") do
            until is_started.get(:acquire)
              Fiber.yield
            end
            (thread_index...cap).step(thread_count) { |index| pool.give_back(list_of_buffers[index]) }
          ensure
            done.done
          end
        end
        is_started.set(true, :release)
        done.wait
        # A give-back that filled a slot another thread filled at the same
        # moment would lose a buffer and leave a slot empty.
        kept_count = pool.count_of_idle_buffers[1]
        fail "round #{round}: kept #{kept_count} of #{cap} buffers" unless kept_count == cap
        list_of_taken = Array.new(cap) { pool.take(Amber::HTTP2::BufferPool::LARGE_BYTESIZE).to_unsafe.address }
        list_of_taken.uniq.size.should eq cap
        pool.count_of_buffers_made.should eq 0
      end
    end

    it "never hands one buffer to two takers while four threads take and give back at once" do
      thread_count = 4
      depth = 4
      context = BufferPoolRaceSpec.parallel_context
      BufferPoolRaceSpec::SHARED_ROUND_COUNT.times do |round|
        pool = Amber::HTTP2::BufferPool.new
        # Fewer idle buffers than the threads hold at once, so takers meet
        # on the same slots and some find the pool empty.
        Array.new(BufferPoolRaceSpec::SEED_COUNT) { Bytes.new(Amber::HTTP2::BufferPool::LARGE_BYTESIZE) }.each { |buffer| pool.give_back(buffer) }
        held = BufferPoolRaceSpec::HeldAddresses.new
        is_started = Atomic(Bool).new(false)
        done = WaitGroup.new(thread_count)
        thread_count.times do |thread_index|
          context.spawn(name: "buffer pool take race #{thread_index}") do
            until is_started.get(:acquire)
              Fiber.yield
            end
            BufferPoolRaceSpec::TAKE_LOOP_COUNT.times do
              list_of_taken = Array.new(depth) { pool.take(Amber::HTTP2::BufferPool::LARGE_BYTESIZE) }
              list_of_taken.each { |buffer| held.hold(buffer) }
              list_of_taken.each do |buffer|
                held.release(buffer)
                pool.give_back(buffer)
              end
            end
          ensure
            done.done
          end
        end
        is_started.set(true, :release)
        done.wait
        # A take that read a slot's buffer and emptied it in two steps can
        # hand the buffer to a second taker before the first gives it back.
        fail "round #{round}: #{held.count_of_double_takes} buffers held by two takers at once" unless held.count_of_double_takes == 0
      end
    end

    it "hands each idle buffer to one taker when four threads take every idle buffer at the same moment" do
      cap = Amber::HTTP2::BufferPool::MAX_IDLE_LARGE_BUFFERS
      thread_count = 4
      takes_per_thread = cap // thread_count
      list_of_buffers = Array.new(cap) { Bytes.new(Amber::HTTP2::BufferPool::LARGE_BYTESIZE) }
      context = BufferPoolRaceSpec.parallel_context
      BufferPoolRaceSpec::SAME_MOMENT_ROUND_COUNT.times do |round|
        pool = Amber::HTTP2::BufferPool.new
        list_of_buffers.each { |buffer| pool.give_back(buffer) }
        list_of_addresses_by_thread = Array.new(thread_count) { Array(UInt64).new(takes_per_thread) }
        ready_count = Atomic(Int32).new(0)
        is_started = Atomic(Bool).new(false)
        done = WaitGroup.new(thread_count)
        thread_count.times do |thread_index|
          list_of_addresses = list_of_addresses_by_thread[thread_index]
          context.spawn(name: "buffer pool same-moment take #{thread_index}") do
            ready_count.add(1, :release)
            BufferPoolRaceSpec.spin_until { is_started.get(:acquire) }
            # Every thread starts at the same hint and walks the same slots
            # down, so takers meet on each slot as it empties.
            takes_per_thread.times { list_of_addresses << pool.take(Amber::HTTP2::BufferPool::LARGE_BYTESIZE).to_unsafe.address }
          ensure
            done.done
          end
        end
        until ready_count.get(:acquire) == thread_count
          Fiber.yield
        end
        is_started.set(true, :release)
        done.wait
        # A take that read a slot's buffer and emptied it in two steps hands
        # one buffer to two takers that read the slot before either
        # emptied it.
        list_of_addresses = list_of_addresses_by_thread.flatten
        count_of_double_takes = list_of_addresses.size - list_of_addresses.uniq.size
        fail "round #{round}: #{count_of_double_takes} buffers handed to two takers" unless count_of_double_takes == 0
      end
    end
  {% end %}
end

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  module BufferPoolRaceSpec
    ROUND_COUNT = 2_000

    # Rounds, and take-and-give-back loops per thread in each, of the
    # concurrent take example.
    SHARED_ROUND_COUNT = 200
    TAKE_LOOP_COUNT    = 200

    # Rounds of the same-moment take example. Each costs a few
    # milliseconds, mostly waking the four threads; a take that empties a
    # slot in two steps is caught in about every other round.
    SAME_MOMENT_ROUND_COUNT = 300

    # Idle buffers the concurrent take example starts with: fewer than its
    # four threads hold at once.
    SEED_COUNT = 8

    # The addresses of the buffers takers hold, so a buffer handed to a
    # second taker before the first gave it back is counted.
    class HeldAddresses
      @lock = Mutex.new
      @list_of_addresses = Set(UInt64).new
      @count_of_double_takes = Atomic(Int32).new(0)

      def hold(buffer : Bytes) : Nil
        is_new = @lock.synchronize { @list_of_addresses.add?(buffer.to_unsafe.address) }
        @count_of_double_takes.add(1, :relaxed) unless is_new
      end

      def release(buffer : Bytes) : Nil
        @lock.synchronize { @list_of_addresses.delete(buffer.to_unsafe.address) }
      end

      def count_of_double_takes : Int32
        @count_of_double_takes.get(:relaxed)
      end
    end

    # Spins until the block returns true, without giving up its thread, so
    # threads released together start within a cache line's trip of each
    # other; yields now and then, so a fiber queued behind this one on its
    # thread still gets to run. It takes a block, not the `Atomic`: an
    # `Atomic` is a struct, so a method given one spins on a copy.
    def self.spin_until(& : -> Bool) : Nil
      spin_count = 0
      until yield
        spin_count += 1
        Fiber.yield if spin_count % 4_096 == 0
      end
    end

    # Four threads for the parallel example, made once.
    class_getter parallel_context : Fiber::ExecutionContext::Parallel do
      Fiber::ExecutionContext::Parallel.new("buffer-pool-race", 4)
    end
  end
{% end %}

describe Amber::HTTP2::PlaintextWait do
  it "cannot wait on an IO with no plaintext of its own, so the caller reads into its buffer" do
    Amber::HTTP2::PlaintextWait.wait_for_plaintext(IO::Memory.new("bytes")).should be_nil
  end
end
