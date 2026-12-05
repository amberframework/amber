require "../../spec_helper"

private class SpecSlotOwner
  include Amber::Server::RequestSlotOwner
end

private def spec_pool(count : Int32 = 2, poison : Bool = false) : Amber::Server::RequestSlotPool
  Amber::Server::RequestSlotPool.new(count, 4096, poison_on_release: poison)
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

# Whether *status* is a death by SIGSEGV or SIGBUS, either raised by the
# kernel or reported by Crystal's own handler, which exits with the
# signal's number after printing "Invalid memory access".
private def died_on_guard_page?(status : Process::Status, error_output : String) : Bool
  list_of_signals = [Signal::SEGV.value, Signal::BUS.value]
  return true if (signal = status.exit_signal?) && list_of_signals.includes?(signal.value)
  status.exit_code.in?(list_of_signals) && error_output.includes?("Invalid memory access")
end

describe Amber::Server::RequestSlotPool do
  describe "#try_take" do
    it "binds a slot and takes it back on release" do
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
      {first, second}.each do |slot|
        generation = slot.bind?(owner).should_not be_nil
        slot.leave(generation)
        slot.release(owner, generation)
      end
      pool.try_take.should be(second)
    end

    it "returns nil when every slot is taken, and the output falls back to a heap lease with a slot miss counted" do
      pool = spec_pool(count: 1)
      held = pool.try_take.should_not be_nil
      pool.try_take.should be_nil

      lease, generation = Amber::Server::RequestSlotSource.new(pool, 4096).bind(SpecSlotOwner.new)
      lease.should be_a(Amber::Server::HeapRequestSlotLease)
      lease.bytesize.should eq pool.buffer_bytesize
      lease.writer_count.should eq 1
      pool.slot_miss_count.should eq 1
      lease.leave(generation)
      held.should_not be_nil
    end
  end

  describe "#release" do
    it "raises on a second release" do
      pool = spec_pool
      owner = SpecSlotOwner.new
      slot = pool.try_take.should_not be_nil
      generation = slot.bind?(owner).should_not be_nil
      slot.leave(generation)
      slot.release(owner, generation)
      expect_raises(Amber::Server::RequestSlot::AlreadyReturnedError) { slot.release(owner, generation) }
      pool.free_count.should eq 2
    end

    it "raises on a release by another output or under a stale generation" do
      pool = spec_pool
      owner = SpecSlotOwner.new
      slot = pool.try_take.should_not be_nil
      generation = slot.bind?(owner).should_not be_nil
      expect_raises(Amber::Server::RequestSlot::WrongOwnerError) { slot.release(SpecSlotOwner.new, generation) }
      expect_raises(Amber::Server::RequestSlot::WrongOwnerError) { slot.release(owner, generation - 1) }
      slot.leave(generation)
      slot.release(owner, generation).should be_true
    end

    it "quarantines a slot released with a write in flight until the write ends" do
      pool = spec_pool(count: 1)
      owner = SpecSlotOwner.new
      slot = pool.try_take.should_not be_nil
      generation = slot.bind?(owner).should_not be_nil
      slot.enter(generation)
      slot.leave(generation)

      slot.release(owner, generation).should be_false
      slot.quarantined?.should be_true
      pool.free_count.should eq 0
      expect_raises(IO::Error) { slot.enter(generation) }

      slot.leave(generation)
      slot.quarantined?.should be_false
      pool.all_slots_free?.should be_true
    end

    it "poisons a slot with a marker naming it when it returns" do
      pool = spec_pool(count: 1, poison: true)
      owner = SpecSlotOwner.new
      slot = pool.try_take.should_not be_nil
      generation = slot.bind?(owner).should_not be_nil
      slot.leave(generation)
      slot.release(owner, generation)
      contents = String.new(Slice.new(slot.buffer, 64))
      contents.should start_with("<#{Amber::Server::POISON_MARKER}:0:#{generation}>")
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
  end

  describe ".count_for" do
    it "sizes the pool from the connection limit plus 1,024 for HTTP/2 streams, at most 16,384" do
      Amber::Server::RequestSlotPool.count_for(0).should eq 2_048
      Amber::Server::RequestSlotPool.count_for(3_000).should eq 4_024
      Amber::Server::RequestSlotPool.count_for(20_000).should eq 16_384
    end

    it "rounds buffers up to whole pages" do
      page = Amber::Server::RequestSlotPool.page_size
      Amber::Server::RequestSlotPool.round_to_pages(1).should eq page
      Amber::Server::RequestSlotPool.round_to_pages(page + 1).should eq page * 2
      spec_pool.buffer_bytesize.should eq Amber::Server::RequestSlotPool.round_to_pages(4096)
    end

    it "builds the pool from server.request_slots" do
      settings = Amber::Configuration::RequestSlotsConfig.new
      Amber::Server.instance.build_request_slot_pool(settings, 100).should be_nil

      settings.enabled = true
      settings.buffer_bytesize = 4096
      settings.poison_on_release = true
      pool = Amber::Server.instance.build_request_slot_pool(settings, 100).should_not be_nil
      pool.count.should eq 1_124
      pool.poison_on_release?.should be_true

      settings.count = 8
      Amber::Server.instance.build_request_slot_pool(settings, 100).should_not(be_nil).count.should eq 8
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
