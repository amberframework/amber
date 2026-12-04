require "../../spec_helper"

{% skip_file if flag?(:gc_none) %}

# Runs the block, then puts the collector's divisor back as it was.
private def keeping_the_free_space_divisor(&)
  divisor_before = LibAmberGC.get_free_space_divisor
  begin
    yield
  ensure
    LibAmberGC.set_free_space_divisor(divisor_before)
  end
end

describe Amber::Server::SetCollectorFreeSpaceDivisor do
  describe "#perform" do
    it "sets the collector's free space divisor" do
      keeping_the_free_space_divisor do
        Amber::Server::SetCollectorFreeSpaceDivisor.new(1).perform.should eq 1
        LibAmberGC.get_free_space_divisor.should eq 1
      end
    end

    it "leaves the collector's own divisor when the setting is 0" do
      keeping_the_free_space_divisor do
        divisor_before = LibAmberGC.get_free_space_divisor
        Amber::Server::SetCollectorFreeSpaceDivisor.new(0).perform.should eq divisor_before
        LibAmberGC.get_free_space_divisor.should eq divisor_before
      end
    end
  end
end
