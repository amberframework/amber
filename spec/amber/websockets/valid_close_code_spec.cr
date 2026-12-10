require "../../spec_helper"

describe Amber::WebSockets::Connection do
  describe ".valid_close_code?" do
    it "accepts 1000, a normal closure" do
      Amber::WebSockets::Connection.valid_close_code?(1000_u16).should be_true
    end

    Amber::WebSockets::Connection::VALID_CLOSE_CODE_RANGES.each do |range|
      context "at the boundary: the first and last code of #{range}" do
        it "accepts #{range.begin} and #{range.end}" do
          Amber::WebSockets::Connection.valid_close_code?(range.begin.to_u16).should be_true
          Amber::WebSockets::Connection.valid_close_code?(range.end.to_u16).should be_true
        end
      end

      context "just past the boundary: the codes beside #{range}" do
        it "refuses #{range.begin - 1} and #{range.end + 1}" do
          Amber::WebSockets::Connection.valid_close_code?((range.begin - 1).to_u16).should be_false
          Amber::WebSockets::Connection.valid_close_code?((range.end + 1).to_u16).should be_false
        end
      end
    end

    it "refuses the smallest and largest codes a frame can carry, 0 and 65535" do
      Amber::WebSockets::Connection.valid_close_code?(0_u16).should be_false
      Amber::WebSockets::Connection.valid_close_code?(UInt16::MAX).should be_false
    end
  end
end
