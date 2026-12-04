require "../../spec_helper"

module Amber::HTTP2
  describe Stream do
    it "gives each status from 100 to 599 the same :status value every time" do
      Stream.status_value(200).should eq "200"
      Stream.status_value(200).should be(Stream.status_value(200))
      Stream.status_value(599).should be(Stream.status_value(599))
      Stream.status_value(100).should eq "100"
      Stream.status_value(600).should eq "600"
    end
  end
end
