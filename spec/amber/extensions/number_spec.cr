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
      it "returns true when the receiver is greater than the argument" do
        10.gt?(5).should be_true
      end

      context "at the boundary: equal operands" do
        it "returns false when operands are equal" do
          5.gt?(5).should be_false
        end
      end

      context "just past the boundary: smaller receiver or NaN" do
        it "returns false when receiver is smaller or NaN" do
          5.gt?(6).should be_false
          Float64::NAN.gt?(5.0).should be_false
        end
      end
    end

    describe "#lteq?" do
      it "returns true when the receiver is less than the argument" do
        5.lteq?(10).should be_true
      end

      context "at the boundary: equal operands" do
        it "returns true when operands are equal" do
          5.lteq?(5).should be_true
        end
      end

      context "just past the boundary: greater receiver or NaN" do
        it "returns false when receiver is greater or NaN" do
          6.lteq?(5).should be_false
          Float64::NAN.lteq?(5.0).should be_false
        end
      end
    end

    describe "#gteq?" do
      it "returns true when the receiver is greater than the argument" do
        10.gteq?(5).should be_true
      end

      context "at the boundary: equal operands" do
        it "returns true when operands are equal" do
          5.gteq?(5).should be_true
        end
      end

      context "just past the boundary: smaller receiver or NaN" do
        it "returns false when receiver is smaller or NaN" do
          4.gteq?(5).should be_false
          Float64::NAN.gteq?(5.0).should be_false
        end
      end
    end
  end
end
