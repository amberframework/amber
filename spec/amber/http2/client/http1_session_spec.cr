require "../../../spec_helper"

describe Amber::HTTP2::Client::HTTP1Session do
  describe ".replayable?" do
    it "allows a bodiless request with a safe method" do
      Amber::HTTP2::Client::HTTP1Session.replayable?(HTTP::Request.new("GET", "/")).should be_true
      Amber::HTTP2::Client::HTTP1Session.replayable?(HTTP::Request.new("HEAD", "/")).should be_true
    end

    it "refuses a bodiless POST without an idempotency key" do
      Amber::HTTP2::Client::HTTP1Session.replayable?(HTTP::Request.new("POST", "/")).should be_false
    end

    it "allows a bodiless POST that carries an idempotency key" do
      headers = HTTP::Headers{"Idempotency-Key" => "order-42"}
      Amber::HTTP2::Client::HTTP1Session.replayable?(HTTP::Request.new("POST", "/", headers)).should be_true
    end

    it "refuses any request with a body" do
      Amber::HTTP2::Client::HTTP1Session.replayable?(HTTP::Request.new("GET", "/", body: "x")).should be_false
    end
  end
end
