require "../../spec_helper"

private class ResponsePoolSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
  end
end

private def new_stream(stream_id : Int32) : Amber::HTTP2::Stream
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, ResponsePoolSpecHandler.new, policy)
  Amber::HTTP2::Stream.new(connection, stream_id, [] of Amber::Mica::HPACK::Header, false)
end

module Amber::HTTP2
  describe ResponsePool do
    it "hands back a given-back response cleared and detached from its stream" do
      pool = ResponsePool.new
      response = pool.take(new_stream(1))
      response.status_code = 201
      response.headers["X-Once"] = "yes"
      response.cookies << HTTP::Cookie.new("session", "abc")

      pool.give_back(response)
      pool.idle_count.should eq 1
      expect_raises(StreamClosedError) { response.stream }

      next_stream = new_stream(3)
      reused = pool.take(next_stream)
      reused.should be(response)
      reused.stream.should be(next_stream)
      reused.status_code.should eq 200
      reused.headers.has_key?("X-Once").should be_false
      reused.cookies.size.should eq 0
    end

    it "keeps no more idle responses than its capacity" do
      pool = ResponsePool.new(1)
      list_of_responses = [pool.take(new_stream(1)), pool.take(new_stream(3))]
      list_of_responses.each { |response| pool.give_back(response) }
      pool.idle_count.should eq 1
    end
  end
end
