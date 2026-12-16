require "../../spec_helper"

# A block that allocates one 4,096-byte buffer per call costs the same
# number of bytes every call, so the helper's edges can be pinned exactly.
private def allocate_one_buffer : Bytes
  Bytes.new(4_096)
end

# The smallest object the collector hands out: 16 bytes.
private class SixteenByteObject
  def initialize(@value : Int32)
  end
end

describe AllocationHelper do
  describe "#bytes_allocated_per_call" do
    it "reports the bytes one call allocates, the warm-up call left out" do
      bytes_allocated_per_call(64) { allocate_one_buffer }.should be >= 4_096_u64
    end

    context "at the boundary: the fewest calls, 1" do
      it "measures one call" do
        bytes_allocated_per_call(1) { allocate_one_buffer }.should be >= 4_096_u64
      end
    end

    context "just past the boundary: 0 calls" do
      it "raises ArgumentError naming the count" do
        expect_raises(ArgumentError, "calls must be at least 1, got 0") do
          bytes_allocated_per_call(0) { allocate_one_buffer }
        end
      end
    end

    it "measures nothing for a block that allocates nothing" do
      bytes_allocated_per_call(1_000) { 1 + 1 }.should eq 0_u64
    end

    it "counts one 16-byte object per call when each sample spans 1000 calls" do
      bytes_allocated_per_call(1_000) { SixteenByteObject.new(1) }.should be > 0_u64
    end

    it "leaves out a sample in which something else allocated" do
      call_count = 0_u32
      measured = bytes_allocated_per_call(64) do
        call_count += 1_u32
        # The first counted call also allocates 64 KiB, as another fiber
        # might while the first sample runs: 1024 more bytes per call there.
        Bytes.new(65_536) if call_count == 2_u32
        allocate_one_buffer
      end
      call_count.should eq 1_u32 + 64_u32 * AllocationHelper::MEASUREMENT_SAMPLES
      measured.should be >= 4_096_u64
      measured.should be < 4_096_u64 + 1_024_u64
    end
  end

  describe "#expect_allocation_under" do
    measured = 0_u64

    # 1000 calls per sample, so one more 16-byte object per call in the
    # measured block shows as at least 8 more bytes per call.
    before_each do
      measured = bytes_allocated_per_call(1_000) { allocate_one_buffer }
    end

    context "at the boundary: a ceiling one byte above the measurement" do
      it "passes and returns the measurement" do
        expect_allocation_under(measured + 1, "one buffer", calls: 1_000) { allocate_one_buffer }.should eq measured
      end
    end

    context "just past the boundary: a ceiling equal to the measurement" do
      it "fails the example, naming the path, the measurement and the ceiling" do
        expect_raises(Spec::AssertionFailed, "one buffer allocated #{measured} bytes per call; its ceiling is #{measured}") do
          expect_allocation_under(measured, "one buffer", calls: 1_000) { allocate_one_buffer }
        end
      end
    end

    context "with its default calls per sample" do
      it "passes and returns 0 for a block that allocates nothing" do
        expect_allocation_under(1_u64, "nothing") { 1 + 1 }.should eq 0_u64
      end

      # 8 bytes, not 16: the collector counts refills, not objects, so one
      # 16-byte object per call read 10 to 16 bytes per call at 768 calls on
      # the compilers probed (decision 0061). The match accepts any reading of
      # 8 or more because a sample can take two refills and read 21.
      it "fails an 8-byte ceiling for one 16-byte object per call" do
        failure = expect_raises(Spec::AssertionFailed) do
          expect_allocation_under(8_u64, "one small object") { SixteenByteObject.new(1) }
        end
        failure.message.should match(/\Aone small object allocated (?:[89]|[1-9]\d+) bytes per call; its ceiling is 8\z/)
      end
    end

    it "appends the measurement to the file AMBER_ALLOCATION_RECORD names" do
      previous = ENV[AllocationHelper::ALLOCATION_RECORD_ENV]?
      record = File.tempfile("allocation-record", ".tsv")
      begin
        ENV[AllocationHelper::ALLOCATION_RECORD_ENV] = record.path
        expect_allocation_under(measured + 1, "one buffer", calls: 1_000) { allocate_one_buffer }
        File.read(record.path).should eq "one buffer\t#{measured}\t#{measured + 1}\n"
      ensure
        if previous
          ENV[AllocationHelper::ALLOCATION_RECORD_ENV] = previous
        else
          ENV.delete(AllocationHelper::ALLOCATION_RECORD_ENV)
        end
        record.delete
      end
    end
  end
end
