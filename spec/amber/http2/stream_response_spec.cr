require "../../spec_helper"

private class StreamResponseSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
  end
end

private def spec_stream(stream_id : Int32) : Amber::HTTP2::Stream
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, StreamResponseSpecHandler.new, policy)
  Amber::HTTP2::Stream.new(connection, stream_id, [] of ::Mica::HPACK::Header, false)
end

private def pooled_output_of(response : Amber::HTTP2::StreamResponse) : Amber::HTTP2::StreamResponse::PooledStreamOutput
  response.@original_output.as(Amber::HTTP2::StreamResponse::PooledStreamOutput)
end

module Amber::HTTP2
  describe StreamResponse do
    describe "#retire" do
      it "releases the lease with no write in flight and hands back the output" do
        pool = ResponsePool.new(buffer_bytesize: 4096)
        response = pool.take(spec_stream(1))
        output = pooled_output_of(response)
        retired = response.retire.should_not be_nil
        retired.should eq({output, true})
        response.retired?.should be_true
        output.lease.free?.should be_true
      end

      context "at the boundary: a write of the request is in flight" do
        it "reports the lease quarantined" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          response = pool.take(spec_stream(1))
          lease = pooled_output_of(response).lease
          lease.enter(lease.generation)
          retired = response.retire.should_not be_nil
          retired[1].should be_false
          lease.quarantined?.should be_true
        end
      end

      context "just past the boundary: the response was already retired" do
        it "returns nil and every later write raises" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          response.retire
          response.retire.should be_nil
          expect_raises(IO::Error) { response.print "late" }
        end
      end
    end

    describe "#writes_in_flight?" do
      it "is false for a request with no write running" do
        ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1)).writes_in_flight?.should be_false
      end

      context "at the boundary: one write entered" do
        it "is true" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          lease = pooled_output_of(response).lease
          lease.enter(lease.generation)
          response.writes_in_flight?.should be_true
        end
      end

      context "just past the boundary: the write left" do
        it "is false, and a write under a stale generation raises" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          lease = pooled_output_of(response).lease
          generation = lease.generation
          lease.enter(generation)
          lease.leave(generation)
          response.writes_in_flight?.should be_false
          expect_raises(IO::Error) { lease.enter(generation + 1) }
        end
      end
    end

    describe "#reset" do
      it "works on an open response" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        response.headers["X-Before"] = "yes"
        response.reset
        response.headers.has_key?("X-Before").should be_false
      end

      context "at the boundary: the response is open until it retires" do
        it "is not retired" do
          ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1)).retired?.should be_false
        end
      end

      context "just past the boundary: the response retired" do
        it "raises IO::Error" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          response.retire
          expect_raises(IO::Error) do
            response.reset
          end
        end
      end
    end

    describe "#upgrade" do
      it "works on an open response" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        response.headers["X-Before"] = "yes"
        response.reset
        response.headers.has_key?("X-Before").should be_false
      end

      context "at the boundary: the response is open until it retires" do
        it "is not retired" do
          ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1)).retired?.should be_false
        end
      end

      context "just past the boundary: the response retired" do
        it "raises IO::Error" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          response.retire
          expect_raises(IO::Error) do
            response.upgrade { |_io| }
          end
        end
      end
    end

    describe "#respond_with_status" do
      it "works on an open response" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        response.headers["X-Before"] = "yes"
        response.reset
        response.headers.has_key?("X-Before").should be_false
      end

      context "at the boundary: the response is open until it retires" do
        it "is not retired" do
          ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1)).retired?.should be_false
        end
      end

      context "just past the boundary: the response retired" do
        it "raises IO::Error" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          response.retire
          expect_raises(IO::Error) do
            response.respond_with_status(:ok)
          end
        end
      end
    end
  end

  describe Amber::HTTP2::StreamResponse::PooledStreamOutput do
    describe "#bind_for" do
      it "binds a free lease under a new generation" do
        output = StreamResponse::PooledStreamOutput.new(nil, 4096)
        first = output.bind_for(spec_stream(1)).should_not be_nil
        output.lease.release(output, first)
        second = output.bind_for(spec_stream(3)).should_not be_nil
        second.should eq first + 1
      end

      context "at the boundary: the lease was released with no writer" do
        it "binds" do
          output = StreamResponse::PooledStreamOutput.new(nil, 4096)
          generation = output.bind_for(spec_stream(1)).should_not be_nil
          output.lease.release(output, generation).should be_true
          output.bind_for(spec_stream(3)).should_not be_nil
        end
      end

      context "just past the boundary: a writer is still in flight" do
        it "returns nil, and the late writer cannot enter the next binding" do
          output = StreamResponse::PooledStreamOutput.new(nil, 4096)
          generation = output.bind_for(spec_stream(1)).should_not be_nil
          output.lease.enter(generation)
          output.lease.release(output, generation).should be_false
          output.bind_for(spec_stream(3)).should be_nil
          output.lease.leave(generation)
          expect_raises(IO::Error) { output.lease.enter(generation) }
        end
      end
    end

    describe "#buffer_size=" do
      it "keeps the lease's size" do
        StreamResponse::PooledStreamOutput.new(nil, 4096).buffer_size.should eq 4096
      end

      context "at the boundary: the same size" do
        it "still raises, since the size belongs to the lease" do
          expect_raises(ArgumentError) { StreamResponse::PooledStreamOutput.new(nil, 4096).buffer_size = 4096 }
        end
      end

      context "just past the boundary: another size" do
        it "raises" do
          expect_raises(ArgumentError) { StreamResponse::PooledStreamOutput.new(nil, 4096).buffer_size = 8192 }
        end
      end
    end
  end

  describe Amber::HTTP2::StreamResponse::OutputHandle do
    describe "#write" do
      it "forwards to the request's output while the request runs" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handle = response.output.as(StreamResponse::OutputHandle)
        handle.write("in time".to_slice)
        handle.closed?.should be_false
        handle.writes_in_flight?.should be_false
      end

      context "at the boundary: the handle's request has just been released" do
        it "is closed" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.release.should be_true
          handle.closed?.should be_true
          handle.close
        end
      end

      context "just past the boundary: the output serves the next request" do
        it "refuses the late write and flush" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          finished = pool.take(spec_stream(1))
          handle = finished.output.as(StreamResponse::OutputHandle)
          pool.give_back(finished)
          taken = pool.take(spec_stream(3))
          expect_raises(IO::Error) { handle.write("late".to_slice) }
          expect_raises(IO::Error) { handle.flush }
          handle.writes_in_flight?.should be_false
          taken.closed?.should be_false
        end
      end
    end

    describe "#flush" do
      it "forwards to the request's output while the request runs" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handle = response.output.as(StreamResponse::OutputHandle)
        handle.write("in time".to_slice)
        handle.closed?.should be_false
        handle.writes_in_flight?.should be_false
      end

      context "at the boundary: the handle's request has just been released" do
        it "is closed" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.release.should be_true
          handle.closed?.should be_true
          handle.close
        end
      end

      context "just past the boundary: the output serves the next request" do
        it "refuses the late write and flush" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          finished = pool.take(spec_stream(1))
          handle = finished.output.as(StreamResponse::OutputHandle)
          pool.give_back(finished)
          taken = pool.take(spec_stream(3))
          expect_raises(IO::Error) { handle.write("late".to_slice) }
          expect_raises(IO::Error) { handle.flush }
          handle.writes_in_flight?.should be_false
          taken.closed?.should be_false
        end
      end
    end

    describe "#close" do
      it "forwards to the request's output while the request runs" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handle = response.output.as(StreamResponse::OutputHandle)
        handle.write("in time".to_slice)
        handle.closed?.should be_false
        handle.writes_in_flight?.should be_false
      end

      context "at the boundary: the handle's request has just been released" do
        it "is closed" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.release.should be_true
          handle.closed?.should be_true
          handle.close
        end
      end

      context "just past the boundary: the output serves the next request" do
        it "refuses the late write and flush" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          finished = pool.take(spec_stream(1))
          handle = finished.output.as(StreamResponse::OutputHandle)
          pool.give_back(finished)
          taken = pool.take(spec_stream(3))
          expect_raises(IO::Error) { handle.write("late".to_slice) }
          expect_raises(IO::Error) { handle.flush }
          handle.writes_in_flight?.should be_false
          taken.closed?.should be_false
        end
      end
    end

    describe "#closed?" do
      it "forwards to the request's output while the request runs" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handle = response.output.as(StreamResponse::OutputHandle)
        handle.write("in time".to_slice)
        handle.closed?.should be_false
        handle.writes_in_flight?.should be_false
      end

      context "at the boundary: the handle's request has just been released" do
        it "is closed" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.release.should be_true
          handle.closed?.should be_true
          handle.close
        end
      end

      context "just past the boundary: the output serves the next request" do
        it "refuses the late write and flush" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          finished = pool.take(spec_stream(1))
          handle = finished.output.as(StreamResponse::OutputHandle)
          pool.give_back(finished)
          taken = pool.take(spec_stream(3))
          expect_raises(IO::Error) { handle.write("late".to_slice) }
          expect_raises(IO::Error) { handle.flush }
          handle.writes_in_flight?.should be_false
          taken.closed?.should be_false
        end
      end
    end

    describe "#writes_in_flight?" do
      it "forwards to the request's output while the request runs" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handle = response.output.as(StreamResponse::OutputHandle)
        handle.write("in time".to_slice)
        handle.closed?.should be_false
        handle.writes_in_flight?.should be_false
      end

      context "at the boundary: the handle's request has just been released" do
        it "is closed" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.release.should be_true
          handle.closed?.should be_true
          handle.close
        end
      end

      context "just past the boundary: the output serves the next request" do
        it "refuses the late write and flush" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          finished = pool.take(spec_stream(1))
          handle = finished.output.as(StreamResponse::OutputHandle)
          pool.give_back(finished)
          taken = pool.take(spec_stream(3))
          expect_raises(IO::Error) { handle.write("late".to_slice) }
          expect_raises(IO::Error) { handle.flush }
          handle.writes_in_flight?.should be_false
          taken.closed?.should be_false
        end
      end
    end
  end

  describe Amber::HTTP2::StreamResponse::ReleasedOutput do
    describe "#reset" do
      it "is closed from the start" do
        StreamResponse::ReleasedOutput.new.closed?.should be_true
      end

      context "at the boundary: a write" do
        it "raises" do
          expect_raises(IO::Error) { StreamResponse::ReleasedOutput.new.print "x" }
        end
      end

      context "just past the boundary: a reset that would reopen it" do
        it "raises" do
          expect_raises(IO::Error) { StreamResponse::ReleasedOutput.new.reset }
        end
      end
    end
  end

  describe ResponsePool do
    describe "#take" do
      it "binds a pooled output for the stream" do
        pool = ResponsePool.new(buffer_bytesize: 4096)
        response = pool.take(spec_stream(1))
        pooled_output_of(response).lease.free?.should be_false
      end

      context "at the boundary: the idle output's lease is free" do
        it "reuses it" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          first = pool.take(spec_stream(1))
          output = pooled_output_of(first)
          pool.give_back(first)
          pooled_output_of(pool.take(spec_stream(3))).should be(output)
        end
      end

      context "just past the boundary: the idle output's lease does not bind" do
        it "drops it and makes a new one" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          first = pool.take(spec_stream(1))
          output = pooled_output_of(first)
          pool.give_back(first)
          # Bind it behind the pool's back, as a stray holder would.
          output.lease.bind?(output).should_not be_nil
          pooled_output_of(pool.take(spec_stream(3))).should_not be(output)
          expect_raises(Amber::Server::RequestSlotLease::AlreadyReturnedError) do
            generation = output.lease.generation
            output.lease.leave(generation)
            output.lease.release(output, generation)
            output.lease.release(output, generation)
          end
        end
      end
    end

    describe "#give_back" do
      it "pools an output whose request left no write in flight" do
        pool = ResponsePool.new(buffer_bytesize: 4096)
        pool.give_back(pool.take(spec_stream(1)))
        pool.idle_count.should eq 1
      end

      context "at the boundary: the last write left just before" do
        it "pools it" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          response = pool.take(spec_stream(1))
          lease = pooled_output_of(response).lease
          lease.enter(lease.generation)
          lease.leave(lease.generation)
          pool.give_back(response)
          pool.idle_count.should eq 1
        end
      end

      context "just past the boundary: a write is still in flight" do
        it "drops the output, and the late write cannot enter again" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          response = pool.take(spec_stream(1))
          lease = pooled_output_of(response).lease
          generation = lease.generation
          lease.enter(generation)
          pool.give_back(response)
          pool.idle_count.should eq 0
          lease.leave(generation)
          expect_raises(IO::Error) { lease.enter(generation) }
        end
      end
    end
  end
end

describe Amber::Server do
  describe ".describe_request_slots" do
    it "names the slot count, buffer size and address space" do
      settings = Amber::Configuration::RequestSlotsConfig.new
      pool = Amber::Server::RequestSlotPool.new(2, 4096)
      Amber::Server.describe_request_slots(settings, pool).should start_with("Request slots: 2 slots of #{pool.buffer_bytesize} bytes")
    end

    context "at the boundary: one slot" do
      it "names one slot" do
        settings = Amber::Configuration::RequestSlotsConfig.new
        pool = Amber::Server::RequestSlotPool.new(1, 4096)
        Amber::Server.describe_request_slots(settings, pool).should start_with("Request slots: 1 slots")
      end
    end

    context "just past the boundary: no pool" do
      it "says request slots are off, and a pool of 0 slots cannot be built" do
        settings = Amber::Configuration::RequestSlotsConfig.new
        Amber::Server.describe_request_slots(settings, nil).should start_with("Request slots: off")
        expect_raises(ArgumentError) { Amber::Server::RequestSlotPool.new(0, 4096) }
      end
    end
  end
end
