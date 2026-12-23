require "../../spec_helper"

private class SpecSlotOwner
  include Amber::Server::RequestSlotOwner
end

# A lease over a small heap buffer whose word starts in any state, so a spec
# can stand it at the edge of its 48-bit generation or 15-bit writer count.
private class SpecLease < Amber::Server::RequestSlotLease
  getter returned_count = 0

  def initialize(word : UInt64 = Amber::Server::RequestSlotLease::RELEASED_BIT)
    super(Bytes.new(16).to_unsafe, 16)
    @word = Atomic(UInt64).new(word)
  end

  protected def returned : Nil
    @returned_count += 1
  end
end

# The lease word for *generation*, the released bit and *writers* in flight.
private def lease_word(generation : UInt64, released : Bool, writers : UInt64 = 0_u64) : UInt64
  released_bit = released ? Amber::Server::RequestSlotLease::RELEASED_BIT : 0_u64
  (generation << Amber::Server::RequestSlotLease::GENERATION_SHIFT) | released_bit | writers
end

# A lease bound by *owner*, returned with the generation it was bound under.
private def bound_lease(owner : SpecSlotOwner) : {SpecLease, UInt64}
  lease = SpecLease.new
  generation = lease.bind?(owner).should_not be_nil
  {lease, generation}
end

private def last_generation : UInt64
  Amber::Server::RequestSlotLease::GENERATION_MASK
end

private def max_writers : UInt64
  Amber::Server::RequestSlotLease::MAX_WRITERS
end

describe Amber::Server::RequestSlotLease do
  describe "#bind?" do
    it "binds a free lease under the next generation, counting the binder as its first writer" do
      lease = SpecLease.new
      lease.bind?(SpecSlotOwner.new).should eq 1_u64
      lease.writer_count.should eq 1
      lease.free?.should be_false
    end

    it "returns nil for a lease that is bound, or released with a write in flight" do
      owner = SpecSlotOwner.new
      lease, _ = bound_lease(owner)
      lease.bind?(owner).should be_nil
      SpecLease.new(lease_word(4_u64, released: true, writers: 1_u64)).bind?(owner).should be_nil
    end

    context "at the boundary: the last 48-bit generation" do
      it "binds under generation 2^48 - 1" do
        lease = SpecLease.new(lease_word(last_generation - 1, released: true))
        lease.bind?(SpecSlotOwner.new).should eq last_generation
        lease.generation.should eq last_generation
      end
    end

    context "just past the boundary: the 48-bit generation wraps" do
      it "skips generation 0, which means never bound, and binds under generation 1" do
        lease = SpecLease.new(lease_word(last_generation, released: true))
        generation = lease.bind?(SpecSlotOwner.new)
        generation.should_not eq 0_u64
        generation.should eq 1_u64
        lease.writer_count.should eq 1
      end
    end
  end

  describe "#enter" do
    it "counts one more write in flight under the bound generation" do
      lease, generation = bound_lease(SpecSlotOwner.new)
      lease.enter(generation)
      lease.writer_count.should eq 2
    end

    it "raises IO::Error under a stale generation or once released" do
      owner = SpecSlotOwner.new
      lease, generation = bound_lease(owner)
      expect_raises(IO::Error, /\AClosed stream\z/) { lease.enter(generation + 1) }
      lease.release(owner, generation)
      expect_raises(IO::Error, /\AClosed stream\z/) { lease.enter(generation) }
      lease.writer_count.should eq 1
    end

    context "at the boundary: the 15-bit writer count reaches MAX_WRITERS" do
      it "admits the write that brings the count to 32,767" do
        lease = SpecLease.new(lease_word(3_u64, released: false, writers: max_writers - 1))
        lease.enter(3_u64)
        lease.writer_count.should eq 32_767
        lease.generation.should eq 3_u64
      end
    end

    context "just past the boundary: one write past MAX_WRITERS" do
      it "raises IO::Error and leaves the count and the released bit as they were" do
        lease = SpecLease.new(lease_word(3_u64, released: false, writers: max_writers))
        expect_raises(IO::Error, "Too many writes in flight") { lease.enter(3_u64) }
        lease.writer_count.should eq 32_767
        lease.quarantined?.should be_false
        lease.generation.should eq 3_u64
      end
    end
  end

  describe "#leave" do
    it "ends one write in flight and keeps the buffer while the lease is bound" do
      lease, generation = bound_lease(SpecSlotOwner.new)
      lease.enter(generation)
      lease.leave(generation)
      lease.writer_count.should eq 1
      lease.leave(generation)
      lease.writer_count.should eq 0
      lease.returned_count.should eq 0
      lease.free?.should be_false
    end

    context "at the boundary: the last writer leaves a released lease" do
      it "returns the buffer exactly once and leaves the lease free" do
        owner = SpecSlotOwner.new
        lease, generation = bound_lease(owner)
        lease.release(owner, generation).should be_false
        lease.leave(generation)
        lease.returned_count.should eq 1
        lease.free?.should be_true
      end
    end

    context "just past the boundary: a leave with no write in flight" do
      it "raises StateError and returns nothing" do
        lease = SpecLease.new(lease_word(5_u64, released: true))
        expect_raises(Amber::Server::RequestSlotLease::StateError, /generation 5/) { lease.leave(5_u64) }
        lease.returned_count.should eq 0
      end

      # The leave subtracts first and checks after, so the failed leave
      # borrows from the released bit: the word reads (5, released false,
      # 32,767 writers), the lease is never free again and its slot never
      # returns to the pool.
      it "leaves the lease word as it was" do
        lease = SpecLease.new(lease_word(5_u64, released: true))
        expect_raises(Amber::Server::RequestSlotLease::StateError, "Request slot left under generation 5 in state (generation 5, released true, writers 0)") { lease.leave(5_u64) }
        lease.free?.should be_true
        lease.writer_count.should eq 0
      end
    end
  end

  describe "#release" do
    it "releases the binding and returns the buffer at once when its writers have left" do
      owner = SpecSlotOwner.new
      lease, generation = bound_lease(owner)
      lease.leave(generation)
      lease.release(owner, generation).should be_true
      lease.returned_count.should eq 1
      lease.free?.should be_true
    end

    it "raises on a second release" do
      owner = SpecSlotOwner.new
      lease, generation = bound_lease(owner)
      lease.leave(generation)
      lease.release(owner, generation)
      expect_raises(Amber::Server::RequestSlotLease::AlreadyReturnedError, "Request slot already released") { lease.release(owner, generation) }
      lease.returned_count.should eq 1
    end

    it "raises on a release by another output or under a stale generation" do
      owner = SpecSlotOwner.new
      lease, generation = bound_lease(owner)
      expect_raises(Amber::Server::RequestSlotLease::WrongOwnerError, "Request slot released by an output that does not own it") { lease.release(SpecSlotOwner.new, generation) }
      expect_raises(Amber::Server::RequestSlotLease::WrongOwnerError, "Request slot released under generation #{generation - 1}, bound under #{generation}") { lease.release(owner, generation - 1) }
      lease.leave(generation)
      lease.release(owner, generation).should be_true
    end

    context "at the boundary: no write in flight" do
      it "returns true and hands the buffer back" do
        owner = SpecSlotOwner.new
        lease, generation = bound_lease(owner)
        lease.leave(generation)
        lease.writer_count.should eq 0
        lease.release(owner, generation).should be_true
        lease.returned_count.should eq 1
      end
    end

    context "just past the boundary: one write still in flight" do
      it "returns false and quarantines the lease until that write leaves" do
        owner = SpecSlotOwner.new
        lease, generation = bound_lease(owner)
        lease.release(owner, generation).should be_false
        lease.returned_count.should eq 0
        lease.quarantined?.should be_true
        expect_raises(IO::Error, /\AClosed stream\z/) { lease.enter(generation) }
        lease.leave(generation)
        lease.returned_count.should eq 1
      end
    end
  end

  describe "#writers_in_flight?" do
    it "is true while the binder is counted" do
      lease, generation = bound_lease(SpecSlotOwner.new)
      lease.writers_in_flight?(generation).should be_true
    end

    it "is false under another generation" do
      lease, generation = bound_lease(SpecSlotOwner.new)
      lease.writers_in_flight?(generation + 1).should be_false
    end

    context "at the boundary: one write in flight" do
      it "is true" do
        lease = SpecLease.new(lease_word(9_u64, released: true, writers: 1_u64))
        lease.writers_in_flight?(9_u64).should be_true
      end
    end

    context "just past the boundary: no write in flight" do
      it "is false" do
        lease = SpecLease.new(lease_word(9_u64, released: false, writers: 0_u64))
        lease.writers_in_flight?(9_u64).should be_false
      end
    end
  end

  describe "#quarantined?" do
    it "is true for a lease released while writes are in flight" do
      owner = SpecSlotOwner.new
      lease, generation = bound_lease(owner)
      lease.enter(generation)
      lease.release(owner, generation)
      lease.quarantined?.should be_true
    end

    it "is false for a bound lease" do
      lease, _ = bound_lease(SpecSlotOwner.new)
      lease.quarantined?.should be_false
    end

    context "at the boundary: released with its last write in flight" do
      it "is true" do
        SpecLease.new(lease_word(2_u64, released: true, writers: 1_u64)).quarantined?.should be_true
      end
    end

    context "just past the boundary: that last write has left" do
      it "is false, and the lease is free" do
        lease = SpecLease.new(lease_word(2_u64, released: true, writers: 1_u64))
        lease.leave(2_u64)
        lease.quarantined?.should be_false
        lease.free?.should be_true
      end
    end
  end
end

describe Amber::Server::HeapRequestSlotLease do
  describe ".new" do
    it "allocates a buffer of bytesize bytes" do
      Amber::Server::HeapRequestSlotLease.new(4_096_u32).bytesize.should eq 4_096_u32
    end

    context "at the boundary: the smallest and the largest buffer, 4,096 and 1,048,576 bytes" do
      it "allocates every byte" do
        Amber::Server::HeapRequestSlotLease.new(Amber::Server::RequestSlotPool::MIN_BUFFER_BYTESIZE).bytesize.should eq 4_096_u32
        lease = Amber::Server::HeapRequestSlotLease.new(Amber::Server::RequestSlotPool::MAX_BUFFER_BYTESIZE)
        lease.bytesize.should eq 1_048_576_u32
        bytes = Slice.new(lease.buffer, lease.bytesize)
        bytes.fill(7_u8)
        bytes[1_048_575].should eq 7_u8
      end
    end

    context "just past the boundary: 4095, 1048577, Int32::MAX + 1 and UInt32::MAX" do
      it "raises ArgumentError with the whole message before it allocates" do
        [4_095_u32, 1_048_577_u32, Int32::MAX.to_u32 + 1, UInt32::MAX].each do |bytesize|
          error = expect_raises(ArgumentError) { Amber::Server::HeapRequestSlotLease.new(bytesize) }
          error.message.should eq "Response buffer size must be between 4096 and 1048576, got #{bytesize}"
          error.should_not be_a OverflowError
        end
      end
    end

    context "with poison_on_release" do
      it "fills the buffer with a marker naming the heap and the generation" do
        owner = SpecSlotOwner.new
        lease = Amber::Server::HeapRequestSlotLease.new(4_096_u32, poison_on_release: true)
        generation = lease.bind?(owner).should_not be_nil
        lease.leave(generation)
        lease.release(owner, generation).should be_true
        marker = "<#{Amber::Server::POISON_MARKER}:heap:#{generation}>"
        text = String.new(Slice.new(lease.buffer, marker.bytesize))
        text.should eq marker
      end
    end
  end

  describe "#free_the_buffer_unless_bound" do
    it "frees a free lease's buffer and leaves the lease unbindable" do
      lease = Amber::Server::HeapRequestSlotLease.new(4096)
      lease.free_the_buffer_unless_bound.should be_true
      lease.buffer.null?.should be_true
      lease.bytesize.should eq 0
      lease.bind?(SpecSlotOwner.new).should be_nil
      expect_raises(IO::Error, /\AClosed stream\z/) { lease.enter(1_u64) }
    end

    it "frees nothing the second time" do
      lease = Amber::Server::HeapRequestSlotLease.new(4096)
      lease.free_the_buffer_unless_bound.should be_true
      lease.free_the_buffer_unless_bound.should be_false
    end

    context "at the boundary: released, its last write has just left" do
      it "frees the buffer" do
        owner = SpecSlotOwner.new
        lease = Amber::Server::HeapRequestSlotLease.new(4096)
        generation = lease.bind?(owner).should_not be_nil
        lease.release(owner, generation).should be_false
        lease.leave(generation)
        lease.free_the_buffer_unless_bound.should be_true
      end
    end

    context "just past the boundary: released with that write still in flight (quarantined), or bound" do
      it "keeps the buffer for the writer" do
        owner = SpecSlotOwner.new
        lease = Amber::Server::HeapRequestSlotLease.new(4096)
        generation = lease.bind?(owner).should_not be_nil
        lease.free_the_buffer_unless_bound.should be_false
        lease.release(owner, generation).should be_false
        lease.quarantined?.should be_true
        lease.free_the_buffer_unless_bound.should be_false
        lease.buffer.null?.should be_false
        lease.leave(generation)
        lease.free?.should be_true
      end
    end
  end
end
