require "../../spec_helper"

module Amber::Extensions
  describe Number do
    it "negative number test" do
      (-5.542_3).negative?.should eq(true)
    end

    it "positive number test" do
      (17).positive?.should eq(true)
    end

    it "returns true when number is 0" do
      (0).zero?.should eq(true)
      (10/5 - 2).zero?.should eq(true)
    end

    it "returns true when number is divisible by X" do
      (10).div?(5).should eq(true)
    end

    it "returns true when X above Number" do
      10.above?(5).should eq(true)
      17.above?(21).should eq(false)
    end

    it "returns true when X below Number" do
      100.below?(200).should eq(true)
      50.below?(25).should eq(false)
    end

    describe "#gt?" do
      it "is true only above the value" do
        11.gt?(10).should be_true
        10.gt?(10).should be_false
        9.gt?(10).should be_false
      end
    end

    describe "#lteq?" do
      it "is true at and below the value and false just above it" do
        9.lteq?(10).should be_true
        10.lteq?(10).should be_true
        11.lteq?(10).should be_false
        10.5.lteq?(10).should be_false
      end
    end
  end
end
