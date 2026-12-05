require "../../spec_helper"

{% skip_file if flag?(:gc_none) %}

describe Amber::Server::CapCollectorHeap do
  describe "#perform" do
    it "sets no cap when the setting is 0" do
      Amber::Server::CapCollectorHeap.new(0).perform.should eq 0
    end

    it "caps the heap at the setting, in bytes" do
      # Far above anything the specs use; the cap is lifted again afterward.
      Amber::Server::CapCollectorHeap.new(65_536).perform.should eq 65_536_u64 * 1_048_576
    ensure
      LibAmberGC.set_max_heap_size(LibGC::Word.new(0))
    end
  end
end
