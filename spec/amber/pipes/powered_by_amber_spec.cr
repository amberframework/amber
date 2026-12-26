require "../../spec_helper"

module Amber
  module Pipe
    describe PoweredByAmber do
      context "Adds X-Powered-By: Amber to response" do
        pipeline = Pipeline.new
        before_each do
          pipeline = Pipeline.new
          pipeline.build :web do
            plug PoweredByAmber.new
          end

          Amber::Server.router.draw :web do
            options "/poweredbyamber", HelloController, :world
          end

          pipeline.prepare_pipelines
        end
        it "should contain X-Powered-By in response" do
          request = HTTP::Request.new("OPTIONS", "/poweredbyamber")
          response = create_request_and_return_io(pipeline, request)

          response.status_code.should eq 200
          response.headers["X-Powered-By"].should eq "Amber"
          response.body.should contain "Hello World!"
        end
      end
    end
  end
end

describe "X-Powered-By and Server on a fresh response (RFC 9110 section 10.2.4)" do
  {true => ["Amber"], false => nil}.each do |plugged, powered_by|
    it "sends #{plugged ? "X-Powered-By: Amber" : "no X-Powered-By"} and no Server #{plugged ? "with" : "without"} the pipe" do
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build :web do
        plug Amber::Pipe::PoweredByAmber.new if plugged
      end
      Amber::Server.router.draw :web do
        options "/poweredbyamber", HelloController, :world
      end
      pipeline.prepare_pipelines

      response = create_request_and_return_io(pipeline, HTTP::Request.new("OPTIONS", "/poweredbyamber"))
      response.status_code.should eq 200
      response.headers.get?("X-Powered-By").should eq powered_by
      response.headers["Server"]?.should be_nil
    end
  end
end
