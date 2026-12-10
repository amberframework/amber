require "../../spec_helper"

# A block that allocates one 4,096-byte buffer per call costs the same
# number of bytes every call, so the helper's edges can be pinned exactly.
private def allocate_one_buffer : Bytes
  Bytes.new(4_096)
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
      bytes_allocated_per_call(64) { 1 + 1 }.should eq 0_u64
    end
  end

  describe "#expect_allocation_under" do
    measured = 0_u64

    before_each do
      measured = bytes_allocated_per_call(64) { allocate_one_buffer }
    end

    context "at the boundary: a ceiling one byte above the measurement" do
      it "passes and returns the measurement" do
        expect_allocation_under(measured + 1, "one buffer") { allocate_one_buffer }.should eq measured
      end
    end

    context "just past the boundary: a ceiling equal to the measurement" do
      it "fails the example, naming the path, the measurement and the ceiling" do
        expect_raises(Spec::AssertionFailed, "one buffer allocated #{measured} bytes per call; its ceiling is #{measured}") do
          expect_allocation_under(measured, "one buffer") { allocate_one_buffer }
        end
      end
    end

    it "appends the measurement to the file AMBER_ALLOCATION_RECORD names" do
      previous = ENV[AllocationHelper::ALLOCATION_RECORD_ENV]?
      record = File.tempfile("allocation-record", ".tsv")
      begin
        ENV[AllocationHelper::ALLOCATION_RECORD_ENV] = record.path
        expect_allocation_under(measured + 1, "one buffer") { allocate_one_buffer }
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
