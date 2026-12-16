require "../../spec_helper"

private class SpecSlotOwner
  include Amber::Server::RequestSlotOwner
end

private def spec_pool(count : UInt16 = 2_u16, poison : Bool = false, buffer_bytesize : UInt32 = 4_096_u32) : Amber::Server::RequestSlotPool
  Amber::Server::RequestSlotPool.new(count, buffer_bytesize, poison_on_release: poison)
end

# Takes, binds and releases *slot* for *owner*, so it goes back to the pool.
private def take_back(slot : Amber::Server::RequestSlot, owner : SpecSlotOwner) : Nil
  generation = slot.bind?(owner).should_not be_nil
  slot.leave(generation)
  slot.release(owner, generation)
end

# Waits up to two seconds for the block to be true.
private def eventually(& : -> Bool) : Bool
  200.times do
    return true if yield
    sleep 10.milliseconds
  end
  false
end

# Builds the guard-page probe once, with per-slot guard pages.
private def slot_guard_probe : String
  path = File.join(Dir.tempdir, "amber_slot_guard_probe_#{Process.pid}")
  unless File.exists?(path)
    error = IO::Memory.new
    status = Process.run(FixtureCompiler.executable,
      ["build", "-Damber_slot_guards", "spec/support/slot_guard_probe.cr", "-o", path],
      output: error, error: error)
    raise "slot guard probe did not build: #{error}" unless status.success?
  end
  path
end

# The slot count a pool asked for *requested_count* holds in a
# `-Damber_slot_guards` build.
private def guarded_pool_count(requested_count : UInt16) : String
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(slot_guard_probe, ["cap", requested_count.to_s], output: output, error: error)
  raise "slot guard probe failed: #{error}" unless status.success?
  output.to_s.strip
end

# Whether *status* is a death by SIGSEGV or SIGBUS, either raised by the
# kernel or reported by Crystal's own handler, which exits with the
# signal's number after printing "Invalid memory access".
private def died_on_guard_page?(status : Process::Status, error_output : String) : Bool
  list_of_signals = [Signal::SEGV.value, Signal::BUS.value]
  return true if (signal = status.exit_signal?) && list_of_signals.includes?(signal.value)
  status.exit_code.in?(list_of_signals) && error_output.includes?("Invalid memory access")
end

describe Amber::Server::RequestSlotPool do
  describe ".round_to_pages" do
    it "rounds a byte count up to a whole page" do
      page = Amber::Server::RequestSlotPool.page_size
      Amber::Server::RequestSlotPool.round_to_pages(1).should eq page
      Amber::Server::RequestSlotPool.round_to_pages(1).should be_a UInt32
      spec_pool.buffer_bytesize.should eq Amber::Server::RequestSlotPool.round_to_pages(4096)
    end

    context "at the boundary: exactly one page" do
      it "keeps the size" do
        page = Amber::Server::RequestSlotPool.page_size
        Amber::Server::RequestSlotPool.round_to_pages(page).should eq page
      end
    end

    context "just past the boundary: one byte over a page" do
      it "takes a second page" do
        page = Amber::Server::RequestSlotPool.page_size
        rounded = Amber::Server::RequestSlotPool.round_to_pages(page + 1)
        rounded.should_not eq page
        rounded.should eq page * 2
      end
    end

    context "at the boundary: the largest whole number of pages a UInt32 holds" do
      it "keeps the size" do
        page = Amber::Server::RequestSlotPool.page_size
        largest = (UInt32::MAX // page) * page
        Amber::Server::RequestSlotPool.round_to_pages(largest).should eq largest
      end
    end

    context "just past the boundary: one byte over that, which would round past UInt32::MAX" do
      it "raises ArgumentError with the whole message instead of overflowing" do
        page = Amber::Server::RequestSlotPool.page_size
        over = (UInt32::MAX // page) * page + 1
        error = expect_raises(ArgumentError) { Amber::Server::RequestSlotPool.round_to_pages(over) }
        error.message.should eq "#{over} bytes rounded up to whole pages of #{page} bytes is past 4294967295"
        error.should_not be_a OverflowError
      end
    end
  end

  describe ".count_for" do
    it "sizes the pool from the connection limit plus 1,024 for HTTP/2 streams, at most 16,384" do
      Amber::Server::RequestSlotPool.count_for(3_000).should eq 4_024
      Amber::Server::RequestSlotPool.count_for(20_000).should eq 16_384
      Amber::Server::RequestSlotPool.count_for(2_147_483_647_u32).should eq 16_384
    end

    it "returns a UInt16" do
      Amber::Server::RequestSlotPool.count_for(3_000).should be_a UInt16
      Amber::Server::RequestSlotPool::MAX_COUNT.should be_a UInt16
      spec_pool(count: 1).count.should be_a UInt16
    end

    it "gives 2,048 slots with no connection limit (0)" do
      Amber::Server::RequestSlotPool.count_for(0).should eq 2_048
      Amber::Server::RequestSlotPool.count_for(1).should eq 1_025
    end

    context "at the boundary: 15,360 connections fill MAX_COUNT exactly" do
      it "gives 16,384 slots" do
        Amber::Server::RequestSlotPool.count_for(15_360).should eq Amber::Server::RequestSlotPool::MAX_COUNT
      end
    end

    context "just past the boundary: 15,361 connections" do
      it "stays at 16,384 slots" do
        count = Amber::Server::RequestSlotPool.count_for(15_361)
        count.should_not eq 16_385
        count.should eq 16_384
      end
    end
  end

  describe ".new" do
    it "maps count slots of whole pages, every one free, slot 0 on top" do
      pool = spec_pool(count: 3, buffer_bytesize: 5_000)
      pool.count.should eq 3
      pool.list_of_slots.size.should eq 3
      pool.buffer_bytesize.should eq Amber::Server::RequestSlotPool.round_to_pages(5_000)
      pool.free_count.should eq 3
      pool.try_take.should_not(be_nil).index.should eq 0
    end

    context "at the boundary: MAX_COUNT slots, and 1 slot" do
      it "maps 16,384 slots (1,024 when every slot is guarded) and a pool of one" do
        expected_count = Amber::Server::RequestSlotPool::GUARDS_EVERY_SLOT ? 1_024 : 16_384
        spec_pool(count: 16_384).count.should eq expected_count
        spec_pool(count: 1).count.should eq 1
      end
    end

    context "just past the boundary: 16,385 slots, and 0 slots" do
      it "raises ArgumentError" do
        error = expect_raises(ArgumentError) { spec_pool(count: 16_385) }
        error.message.should eq "Request slot count must be between 1 and 16384, got 16385"
        error = expect_raises(ArgumentError) { spec_pool(count: 0) }
        error.message.should eq "Request slot count must be between 1 and 16384, got 0"
      end
    end

    context "at the boundary: the largest buffer, server.request_slots' 1,048,576 bytes" do
      it "lends a slot of 1,048,576 bytes, every byte of it writable" do
        pool = spec_pool(count: 1, buffer_bytesize: Amber::Configuration::RequestSlotsConfig::MAX_BUFFER_BYTESIZE)
        pool.buffer_bytesize.should eq 1_048_576_u32
        slot = pool.try_take.should_not be_nil
        slot.bytesize.should eq 1_048_576_u32
        bytes = Slice.new(slot.buffer, slot.bytesize)
        bytes.fill(7_u8)
        bytes[1_048_575].should eq 7_u8
      end
    end

    context "at the boundary: the smallest buffer, 4,096 bytes" do
      it "lends a slot of at least 4,096 bytes" do
        pool = spec_pool(count: 1, buffer_bytesize: Amber::Server::RequestSlotPool::MIN_BUFFER_BYTESIZE)
        pool.buffer_bytesize.should eq Amber::Server::RequestSlotPool.round_to_pages(4_096_u32)
      end
    end

    context "just past the boundary: 4,095 and 1,048,577 bytes" do
      it "raises ArgumentError with the whole message" do
        error = expect_raises(ArgumentError) { spec_pool(count: 1, buffer_bytesize: 4_095_u32) }
        error.message.should eq "Response buffer size must be between 4096 and 1048576, got 4095"
        error = expect_raises(ArgumentError) { spec_pool(count: 1, buffer_bytesize: 1_048_577_u32) }
        error.message.should eq "Response buffer size must be between 4096 and 1048576, got 1048577"
        error.message.to_s.should_not contain "Arithmetic overflow"
      end
    end

    context "just past the boundary: UInt32::MAX bytes" do
      it "raises ArgumentError instead of overflowing while it rounds to pages" do
        error = expect_raises(ArgumentError) { spec_pool(count: 1, buffer_bytesize: UInt32::MAX) }
        error.message.should eq "Response buffer size must be between 4096 and 1048576, got 4294967295"
        error.should_not be_a OverflowError
      end
    end

    context "with poison_on_release" do
      it "fills a returned slot with a marker naming its index and generation" do
        pool = spec_pool(count: 1, poison: true)
        owner = SpecSlotOwner.new
        slot = pool.try_take.should_not be_nil
        generation = slot.bind?(owner).should_not be_nil
        slot.leave(generation)
        slot.release(owner, generation).should be_true
        marker = "<#{Amber::Server::POISON_MARKER}:0:#{generation}>"
        String.new(Slice.new(slot.buffer, marker.bytesize)).should eq marker
      end
    end

    context "at the boundary: GUARDED_MAX_COUNT slots with -Damber_slot_guards" do
      it "maps 1,024 slots" do
        guarded_pool_count(1_024).should eq "count 1024"
      end
    end

    context "just past the boundary: 1,025 slots with -Damber_slot_guards" do
      it "caps the pool at 1,024 slots" do
        count_line = guarded_pool_count(1_025)
        count_line.should_not eq "count 1025"
        count_line.should eq "count 1024"
      end
    end
  end

  describe "#try_take" do
    it "takes a slot the caller binds, and gets it back on release" do
      pool = spec_pool
      owner = SpecSlotOwner.new
      slot = pool.try_take.should_not be_nil
      generation = slot.bind?(owner).should_not be_nil
      pool.free_count.should eq 1
      slot.leave(generation)
      slot.release(owner, generation).should be_true
      pool.all_slots_free?.should be_true
    end

    it "takes slots last in, first out" do
      pool = spec_pool
      owner = SpecSlotOwner.new
      first = pool.try_take.should_not be_nil
      second = pool.try_take.should_not be_nil
      first.index.should eq 0
      second.index.should eq 1
      {first, second}.each { |slot| take_back(slot, owner) }
      pool.try_take.should be(second)
    end

    it "leaves the output a heap lease with a slot miss counted when every slot is taken" do
      pool = spec_pool(count: 1)
      held = pool.try_take.should_not be_nil
      lease, generation = Amber::Server::RequestSlotSource.new(pool, 4096).bind(SpecSlotOwner.new)
      lease.should be_a(Amber::Server::HeapRequestSlotLease)
      lease.bytesize.should eq pool.buffer_bytesize
      lease.writer_count.should eq 1
      pool.slot_miss_count.should eq 1
      lease.leave(generation)
      held.index.should eq 0
    end

    context "at the boundary: the last free slot" do
      it "takes it and leaves the stack empty" do
        pool = spec_pool(count: 2)
        pool.try_take.should_not be_nil
        pool.try_take.should_not(be_nil).index.should eq 1
        pool.free_count.should eq 0
      end
    end

    context "just past the boundary: no free slot" do
      it "returns nil" do
        pool = spec_pool(count: 2)
        2.times { pool.try_take }
        pool.try_take.should be_nil
        pool.free_count.should eq 0
      end
    end
  end

  describe "#all_slots_free?" do
    it "is true for a fresh pool" do
      spec_pool.all_slots_free?.should be_true
    end

    it "is false while a slot is taken" do
      pool = spec_pool
      pool.try_take
      pool.all_slots_free?.should be_false
    end

    context "at the boundary: the last slot comes back" do
      it "is true" do
        pool = spec_pool(count: 2)
        owner = SpecSlotOwner.new
        list_of_taken = [pool.try_take.should_not(be_nil), pool.try_take.should_not(be_nil)]
        take_back(list_of_taken[0], owner)
        pool.all_slots_free?.should be_false
        take_back(list_of_taken[1], owner)
        pool.all_slots_free?.should be_true
      end
    end

    context "just past the boundary: the last slot is released with a write in flight" do
      it "is false until that write leaves" do
        pool = spec_pool(count: 1)
        owner = SpecSlotOwner.new
        slot = pool.try_take.should_not be_nil
        generation = slot.bind?(owner).should_not be_nil
        slot.release(owner, generation).should be_false
        pool.all_slots_free?.should be_false
        slot.leave(generation)
        pool.all_slots_free?.should be_true
      end
    end
  end

  describe "#trim" do
    it "hands back the pages of slots no request took since the previous trim" do
      pool = spec_pool
      owner = SpecSlotOwner.new
      slot = pool.try_take.should_not be_nil
      generation = slot.bind?(owner).should_not be_nil
      Slice.new(slot.buffer, pool.buffer_bytesize).fill(7_u8)
      slot.leave(generation)
      slot.release(owner, generation)

      # The first trim finds the slot taken since the start, so it is warm;
      # slot 1 was never taken and is cold.
      pool.trim.should eq 1
      slot.trimmed?.should be_false
      pool.trim.should eq 1
      slot.trimmed?.should be_true
      pool.free_count.should eq 2
      # Trimmed slots wait at the bottom; the next take is the warmest.
      pool.trim.should eq 0

      {% if flag?(:linux) %}
        pool.resident_pages(slot).should eq 0
      {% end %}
    end

    {% unless flag?(:linux) %}
      pending "releases the pages of an idle slot (checked through mincore on Linux only)"
    {% end %}

    context "at the boundary: a slot taken just before the trim" do
      it "is warm, so the trim keeps its pages" do
        pool = spec_pool(count: 1)
        slot = pool.try_take.should_not be_nil
        take_back(slot, SpecSlotOwner.new)
        pool.trim.should eq 0
        slot.trimmed?.should be_false
      end
    end

    context "just past the boundary: no take between two trims" do
      it "is cold, so the second trim hands its pages back" do
        pool = spec_pool(count: 1)
        slot = pool.try_take.should_not be_nil
        take_back(slot, SpecSlotOwner.new)
        pool.trim
        slot.taken_since_trim?.should be_false
        pool.trim.should eq 1
        slot.trimmed?.should be_true
      end
    end
  end

  describe "#reuse_advice_count" do
    it "counts a trimmed slot advised back into use when it is taken again (macOS only)" do
      pool = spec_pool(count: 1)
      # Never taken, so the first trim finds it cold.
      pool.trim.should eq 1
      slot = pool.try_take.should_not be_nil
      slot.trimmed?.should be_false
      {% if flag?(:darwin) %}
        pool.reuse_advice_count.should eq 1
      {% else %}
        pool.reuse_advice_count.should eq 0
      {% end %}
      take_back(slot, SpecSlotOwner.new)
    end

    context "at the boundary: the trimmed slot taken a second time with no trim between" do
      it "advises it once only" do
        pool = spec_pool(count: 1)
        pool.trim
        owner = SpecSlotOwner.new
        2.times { take_back(pool.try_take.should_not(be_nil), owner) }
        pool.reuse_advice_count.should eq({{ flag?(:darwin) ? 1 : 0 }})
      end
    end

    context "just past the boundary: a slot that was never trimmed" do
      it "is not advised" do
        pool = spec_pool(count: 1)
        take_back(pool.try_take.should_not(be_nil), SpecSlotOwner.new)
        pool.reuse_advice_count.should eq 0
      end
    end
  end

  describe "#start_trimming" do
    it "trims cold slots every interval until #stop_trimming" do
      pool = spec_pool
      begin
        pool.start_trimming(10.milliseconds)
        eventually { pool.list_of_slots.all?(&.trimmed?) }.should be_true
      ensure
        pool.stop_trimming
      end
    end

    context "at the boundary: the first interval" do
      it "trims nothing before the first interval has passed" do
        pool = spec_pool
        begin
          pool.start_trimming(1.hour)
          sleep 50.milliseconds
          pool.list_of_slots.none?(&.trimmed?).should be_true
        ensure
          pool.stop_trimming
        end
      end
    end

    context "just past the boundary: a pool that poisons returned slots" do
      it "never trims, so the markers stay" do
        pool = spec_pool(poison: true)
        begin
          pool.start_trimming(10.milliseconds)
          sleep 100.milliseconds
          pool.list_of_slots.any?(&.trimmed?).should be_false
        ensure
          pool.stop_trimming
        end
      end
    end
  end

  # `mincore` reports residency on Unix only; elsewhere the count is `nil`.
  describe "#resident_pages" do
    it "counts every page of a slot that was written end to end" do
      page = Amber::Server::RequestSlotPool.page_size
      pool = spec_pool(count: 1, buffer_bytesize: page * 2)
      slot = pool.list_of_slots.first
      Slice.new(slot.buffer, pool.buffer_bytesize).fill(1_u8)
      pool.resident_pages(slot).should eq({{ flag?(:unix) ? 2 : nil }})
    end

    context "at the boundary: only the slot's last byte written" do
      it "counts its last page alone" do
        page = Amber::Server::RequestSlotPool.page_size
        pool = spec_pool(count: 1, buffer_bytesize: page * 2)
        slot = pool.list_of_slots.first
        (slot.buffer + (pool.buffer_bytesize - 1)).value = 1_u8
        pool.resident_pages(slot).should eq({{ flag?(:unix) ? 1 : nil }})
      end
    end

    context "just past the boundary: nothing written" do
      it "counts no page" do
        page = Amber::Server::RequestSlotPool.page_size
        pool = spec_pool(count: 1, buffer_bytesize: page * 2)
        resident_count = pool.resident_pages(pool.list_of_slots.first)
        resident_count.should_not eq 1
        resident_count.should eq({{ flag?(:unix) ? 0 : nil }})
      end
    end
  end

  {% if flag?(:unix) %}
    describe "guard pages" do
      it "stops a write one byte past a slot (-Damber_slot_guards)" do
        output = IO::Memory.new
        error = IO::Memory.new
        status = Process.run(slot_guard_probe, ["slot"], output: output, error: error)
        output.to_s.should contain("writing past slot 0")
        output.to_s.should_not contain("survived")
        died_on_guard_page?(status, error.to_s).should be_true
      end

      it "stops a write one byte past the region's last slot" do
        output = IO::Memory.new
        error = IO::Memory.new
        status = Process.run(slot_guard_probe, ["region"], output: output, error: error)
        output.to_s.should contain("writing past slot 1")
        output.to_s.should_not contain("survived")
        died_on_guard_page?(status, error.to_s).should be_true
      end
    end
  {% end %}
end

describe Amber::Server do
  describe "#build_request_slot_pool" do
    it "maps no pool with server.request_slots off" do
      settings = Amber::Configuration::RequestSlotsConfig.new
      Amber::Server.instance.build_request_slot_pool(settings, 100).should be_nil
    end

    it "sizes the pool from max_connections unless count is set, and poisons when asked" do
      settings = Amber::Configuration::RequestSlotsConfig.new
      settings.enabled = true
      settings.buffer_bytesize = 4096
      settings.poison_on_release = true
      pool = Amber::Server.instance.build_request_slot_pool(settings, 100).should_not be_nil
      # `-Damber_slot_guards` caps a pool at RequestSlotPool::GUARDED_MAX_COUNT.
      {% if flag?(:amber_slot_guards) %}
        pool.count.should eq Amber::Server::RequestSlotPool::GUARDED_MAX_COUNT
      {% else %}
        pool.count.should eq 1_124
      {% end %}
      pool.poison_on_release?.should be_true

      settings.count = 8
      eight_slot_pool = Amber::Server.instance.build_request_slot_pool(settings, 100).should_not be_nil
      eight_slot_pool.stop_trimming
      eight_slot_pool.count.should eq 8
    end

    context "at the boundary: count 1" do
      it "maps a pool of one slot" do
        settings = Amber::Configuration::RequestSlotsConfig.new
        settings.enabled = true
        settings.count = 1
        pool = Amber::Server.instance.build_request_slot_pool(settings, 100).should_not be_nil
        pool.stop_trimming
        pool.count.should eq 1
      end
    end

    context "just past the boundary: count 0" do
      it "raises ArgumentError" do
        settings = Amber::Configuration::RequestSlotsConfig.new
        settings.enabled = true
        settings.count = 0
        expect_raises(ArgumentError, "between 1 and 16384, got 0") do
          Amber::Server.instance.build_request_slot_pool(settings, 100)
        end
      end
    end
  end
end

describe Amber::Server::RequestSlotSource do
  describe ".new" do
    it "takes the pool's buffer size, whole pages, over the one it is given" do
      pool = spec_pool(count: 1, buffer_bytesize: 5000)
      Amber::Server::RequestSlotSource.new(pool, 4096).buffer_bytesize.should eq pool.buffer_bytesize
      pool.buffer_bytesize.should be >= 5000
    end

    context "at the boundary: no pool (request slots off)" do
      it "keeps the buffer size it is given and has no connection lease yet" do
        source = Amber::Server::RequestSlotSource.new(nil, 4096)
        source.buffer_bytesize.should eq 4096
        source.connection_lease.should be_nil
      end
    end

    context "just past the boundary: a pool, and a buffer size one byte over it" do
      it "ignores the size it is given" do
        pool = spec_pool(count: 1)
        Amber::Server::RequestSlotSource.new(pool, pool.buffer_bytesize + 1).buffer_bytesize.should_not eq pool.buffer_bytesize + 1
      end
    end
  end

  describe "#bind" do
    it "binds a free pool slot for the owner, counted as its first writer" do
      pool = spec_pool(count: 2)
      owner = SpecSlotOwner.new
      lease, generation = Amber::Server::RequestSlotSource.new(pool, 4096).bind(owner)
      lease.should be(pool.list_of_slots[0])
      lease.writer_count.should eq 1
      lease.leave(generation)
      lease.release(owner, generation).should be_true
      pool.all_slots_free?.should be_true
    end

    context "at the boundary: request slots off, the connection lease is free" do
      it "binds the connection lease again for each response" do
        source = Amber::Server::RequestSlotSource.new(nil, 4096)
        owner = SpecSlotOwner.new
        first, first_generation = source.bind(owner)
        first.leave(first_generation)
        first.release(owner, first_generation)
        second, second_generation = source.bind(owner)
        second.should be(first)
        second.should be(source.connection_lease)
        second_generation.should eq first_generation + 1
        second.leave(second_generation)
      end
    end

    context "just past the boundary: the connection lease is still bound, or the pool is empty" do
      it "binds a fresh heap lease" do
        source = Amber::Server::RequestSlotSource.new(nil, 4096)
        owner = SpecSlotOwner.new
        held, held_generation = source.bind(owner)
        fresh, fresh_generation = source.bind(owner)
        fresh.should_not be(held)
        fresh.should be_a(Amber::Server::HeapRequestSlotLease)
        {held.leave(held_generation), fresh.leave(fresh_generation)}

        pool = spec_pool(count: 1)
        taken = pool.try_take.should_not be_nil
        fallback, fallback_generation = Amber::Server::RequestSlotSource.new(pool, 4096).bind(owner)
        fallback.should be_a(Amber::Server::HeapRequestSlotLease)
        pool.slot_miss_count.should eq 1
        fallback.leave(fallback_generation)
        taken.index.should eq 0
      end
    end
  end

  describe "#stop_holding_the_connection_lease" do
    it "lets go of a free connection lease and frees its buffer, and the next bind makes a fresh one" do
      source = Amber::Server::RequestSlotSource.new(nil, 4096)
      owner = SpecSlotOwner.new
      lease, generation = source.bind(owner)
      lease.leave(generation)
      lease.release(owner, generation)
      source.stop_holding_the_connection_lease
      source.connection_lease.should be_nil
      lease.buffer.null?.should be_true
      fresh, fresh_generation = source.bind(owner)
      fresh.should_not be(lease)
      fresh.buffer.null?.should be_false
      fresh.leave(fresh_generation)
    end

    context "at the boundary: request slots off and no response has made the connection lease yet" do
      it "does nothing" do
        source = Amber::Server::RequestSlotSource.new(nil, 4096)
        source.stop_holding_the_connection_lease
        source.connection_lease.should be_nil
      end
    end

    context "just past the boundary: the connection lease is still bound" do
      it "lets go of it but leaves its buffer to the writer that holds it" do
        source = Amber::Server::RequestSlotSource.new(nil, 4096)
        owner = SpecSlotOwner.new
        lease, generation = source.bind(owner)
        source.stop_holding_the_connection_lease
        source.connection_lease.should be_nil
        lease.buffer.null?.should be_false
        lease.leave(generation)
        lease.release(owner, generation).should be_true
      end
    end
  end
end
