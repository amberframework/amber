require "../../spec_helper"

private class ResponsePoolSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
  end
end

private def new_stream(stream_id : Int32) : Amber::HTTP2::Stream
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, ResponsePoolSpecHandler.new, policy)
  Amber::HTTP2::Stream.new(connection, stream_id, [] of ::Mica::HPACK::Header, false)
end

module Amber::HTTP2
  describe ResponsePool do
    describe "#give_back" do
      it "leaves the finished response closed, so a later write raises" do
        pool = ResponsePool.new
        response = pool.take(new_stream(1))
        pool.give_back(response)

        pool.idle_count.should eq 1
        response.closed?.should be_true
        expect_raises(IO::Error) { response.print "written after the request ended" }
        expect_raises(StreamClosedError) { response.stream }
      end

      it "lets no status, header, cookie or body of a finished response reach the next one" do
        pool = ResponsePool.new
        finished = pool.take(new_stream(1))
        finished.status_code = 201
        finished.headers["X-Once"] = "yes"
        finished.cookies << HTTP::Cookie.new("session", "abc")
        pool.give_back(finished)

        # A handler that kept the finished response changes it again.
        finished.headers["X-Leaked"] = "stale"
        finished.cookies << HTTP::Cookie.new("leaked", "stale")
        expect_raises(IO::Error) { finished.print "stale body" }

        next_stream = new_stream(3)
        taken = pool.take(next_stream)
        pool.idle_count.should eq 0
        taken.should_not be(finished)
        taken.stream.should be(next_stream)
        taken.status_code.should eq 200
        taken.headers.empty?.should be_true
        taken.cookies.size.should eq 0
        taken.closed?.should be_false
      end

      it "closes an output kept from a finished response for good" do
        pool = ResponsePool.new
        finished = pool.take(new_stream(1))
        kept_output = finished.output
        pool.give_back(finished)

        taken = pool.take(new_stream(3))
        taken.closed?.should be_false
        kept_output.closed?.should be_true
        expect_raises(IO::Error) { kept_output.print "stale body" }
        kept_output.close
        taken.output.should_not be(kept_output)
        taken.closed?.should be_false
      end

      it "keeps the request's own output after a reset" do
        pool = ResponsePool.new
        finished = pool.take(new_stream(1))
        handle = finished.output
        # respond_with_status resets the response; nothing is written, as
        # the stream has no client here.
        finished.reset
        kept_output = finished.output
        kept_output.should be(handle)
        pool.give_back(finished)

        taken = pool.take(new_stream(3))
        expect_raises(IO::Error) { kept_output.print "SECRET-OF-A;" }
        taken.output.should_not be(kept_output)
        taken.closed?.should be_false
      end

      it "keeps a finished response closed after a reset, though every finished response shares one closed output" do
        pool = ResponsePool.new
        first = pool.take(new_stream(1))
        second = pool.take(new_stream(3))
        pool.give_back(first)
        pool.give_back(second)

        # A handler that kept a finished response resets it, as
        # respond_with_status does: the reset raises (design S4), and
        # the output every finished response shares stays closed.
        expect_raises(IO::Error) { first.reset }
        first.closed?.should be_true
        expect_raises(IO::Error) { first.print "written after a reset" }
        StreamResponse::ReleasedOutput::INSTANCE.closed?.should be_true
        second.closed?.should be_true
        expect_raises(IO::Error) { second.print "written after the other's reset" }
      end

      it "takes an output back only once" do
        pool = ResponsePool.new
        response = pool.take(new_stream(1))
        pool.give_back(response)
        pool.give_back(response)
        pool.idle_count.should eq 1
      end
    end

    it "keeps no more idle outputs than its capacity" do
      pool = ResponsePool.new(1)
      list_of_responses = [pool.take(new_stream(1)), pool.take(new_stream(3))]
      list_of_responses.each { |response| pool.give_back(response) }
      pool.idle_count.should eq 1
    end
  end
end
