require "../../spec_helper"

describe Amber::WebSockets::Connection do
  describe ".valid_close_code?" do
    it "accepts 1000, a normal closure" do
      Amber::WebSockets::Connection.valid_close_code?(1000_u16).should be_true
    end

    {
      {first: 1000_u16, last: 1003_u16},
      {first: 1007_u16, last: 1014_u16},
      {first: 3000_u16, last: 4999_u16},
    }.each do |range|
      context "at the boundary: #{range[:first]} and #{range[:last]}, the first and last code of a range" do
        it "accepts both" do
          Amber::WebSockets::Connection.valid_close_code?(range[:first]).should be_true
          Amber::WebSockets::Connection.valid_close_code?(range[:last]).should be_true
        end
      end
    end

    {
      {below: 999_u16, above: 1004_u16},
      {below: 1006_u16, above: 1015_u16},
      {below: 2999_u16, above: 5000_u16},
    }.each do |beside|
      context "just past the boundary: #{beside[:below]} and #{beside[:above]}, the codes beside a range" do
        it "refuses both" do
          Amber::WebSockets::Connection.valid_close_code?(beside[:below]).should be_false
          Amber::WebSockets::Connection.valid_close_code?(beside[:above]).should be_false
        end
      end
    end

    it "refuses the smallest and largest codes a frame can carry, 0 and 65535" do
      Amber::WebSockets::Connection.valid_close_code?(0_u16).should be_false
      Amber::WebSockets::Connection.valid_close_code?(UInt16::MAX).should be_false
    end
  end
end
