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
          expect_raises(IO::Error, /\AClosed stream\z/) { response.print "late" }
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
          expect_raises(IO::Error, /\AClosed stream\z/) { lease.enter(generation + 1) }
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
          expect_raises(IO::Error, /\AClosed stream: this response's request has finished\z/) do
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
          expect_raises(IO::Error, /\AClosed stream: this response's request has finished\z/) do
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
          expect_raises(IO::Error, /\AClosed stream: this response's request has finished\z/) do
            response.respond_with_status(:ok)
          end
        end
      end
    end
  end

  # Review 1 (M1, M2, minor 1): a response's calls run one at a time on
  # its output, and none of them hands out the output itself.
  describe StreamResponse do
    describe "#reset" do
      it "runs as one call on the output: it waits while another fiber runs one, and #output stays the handle" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handle = response.output
        output = pooled_output_of(response)
        holding = Channel(Nil).new
        release = Channel(Nil).new
        spawn do
          output.synchronize_calls do
            holding.send(nil)
            release.receive
          end
        end
        holding.receive
        reset_done = Channel(Nil).new(1)
        spawn do
          response.reset
          reset_done.send(nil)
        end
        sleep 10.milliseconds
        reset_done.@queue.try(&.empty?).should be_true
        response.output.should be(handle)
        release.send(nil)
        reset_done.receive
        response.output.should be(handle)
        output.lease.writer_count.should eq 0
      end

      context "at the boundary: a body is buffered" do
        it "empties the buffer and keeps #output the handle" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output
          response.print "dropped"
          response.reset
          pooled_output_of(response).@out_count.should eq 0
          response.output.should be(handle)
        end
      end

      context "just past the boundary: the output serves the next request" do
        it "raises IO::Error for the finished response and leaves the next request's bytes" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          finished = pool.take(spec_stream(1))
          output = pooled_output_of(finished)
          late = StreamResponse::OutputHandle.new(output, output.lease, output.lease.generation)
          pool.give_back(finished)
          taken = pool.take(spec_stream(3))
          taken.print "next"
          expect_raises(IO::Error, /\AClosed stream\z/) { late.counted_call { late.reset_output } }
          output.@out_count.should eq 4
        end
      end
    end

    describe "#upgrade_handler=" do
      it "sets the handler on an open response" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handler = ->(_io : IO) { }
        response.upgrade_handler = handler
        response.upgrade_handler.should eq handler
      end

      context "at the boundary: clearing it on an open response" do
        it "sets nil" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          response.upgrade_handler = nil
          response.upgrade_handler.should be_nil
        end
      end

      context "just past the boundary: the response retired" do
        it "raises IO::Error" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          response.retire
          expect_raises(IO::Error, /\AClosed stream: this response's request has finished\z/) { response.upgrade_handler = ->(_io : IO) { } }
        end
      end
    end

    describe "#close_unless_busy" do
      it "closes a response no other fiber is writing" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        # The spec stream has no live connection, so the end it sends fails:
        # the close ran.
        expect_raises(HTTP::Server::ClientError, "Error while writing data to the client") { response.close_unless_busy }
        response.closed?.should be_true
      end

      context "at the boundary: the response already retired" do
        it "returns true and does nothing" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          response.retire
          response.close_unless_busy.should be_true
        end
      end

      context "just past the boundary: another fiber is running a call on the output" do
        it "returns false at once and leaves the response open" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          output = pooled_output_of(response)
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            output.synchronize_calls do
              holding.send(nil)
              release.receive
            end
          end
          holding.receive
          response.close_unless_busy.should be_false
          response.closed?.should be_false
          release.send(nil)
        end
      end
    end

    describe "#close_unless_busy_with" do
      it "runs the block as one counted call and returns true" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        in_flight = false
        response.close_unless_busy_with { in_flight = response.writes_in_flight? }.should be_true
        in_flight.should be_true
      end

      context "at the boundary: the current fiber already runs a call on the output" do
        it "runs the block and returns true" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          ran = false
          pooled_output_of(response).synchronize_calls do
            response.close_unless_busy_with { ran = true }.should be_true
          end
          ran.should be_true
        end
      end

      context "just past the boundary: the response retired" do
        it "raises IO::Error" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          response.retire
          expect_raises(IO::Error, /\AClosed stream: this response's request has finished\z/) { response.close_unless_busy_with { } }
        end
      end
    end
  end

  describe Amber::HTTP2::StreamResponse::OutputHandle do
    describe "#counted_call" do
      it "runs the block entered on the request's lease" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handle = response.output.as(StreamResponse::OutputHandle)
        in_flight = false
        handle.counted_call { in_flight = handle.writes_in_flight? }
        in_flight.should be_true
        handle.writes_in_flight?.should be_false
      end

      context "at the boundary: the request has just been released" do
        it "raises IO::Error" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.release
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.counted_call { } }
        end
      end

      context "just past the boundary: the output serves the next request" do
        it "raises IO::Error, since its generation no longer enters" do
          pool = ResponsePool.new(buffer_bytesize: 4096)
          finished = pool.take(spec_stream(1))
          output = pooled_output_of(finished)
          late = StreamResponse::OutputHandle.new(output, output.lease, output.lease.generation)
          pool.give_back(finished)
          pool.take(spec_stream(3))
          expect_raises(IO::Error, /\AClosed stream\z/) { late.counted_call { } }
        end
      end
    end

    describe "#try_counted_call" do
      it "runs the block and returns true when no call is running" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        response.output.as(StreamResponse::OutputHandle).try_counted_call { }.should be_true
      end

      context "at the boundary: the current fiber runs a call on the output" do
        it "runs the block and returns true" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.counted_call { handle.try_counted_call { }.should be_true }
        end
      end

      context "just past the boundary: another fiber runs a call on the output" do
        it "returns false at once" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            handle.counted_call do
              holding.send(nil)
              release.receive
            end
          end
          holding.receive
          ran = false
          handle.try_counted_call { ran = true }.should be_false
          ran.should be_false
          release.send(nil)
        end
      end
    end

    describe "#reset_output" do
      it "empties the output's buffer inside a call" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        handle = response.output.as(StreamResponse::OutputHandle)
        handle.write("buffered".to_slice)
        handle.counted_call { handle.reset_output }
        pooled_output_of(response).@out_count.should eq 0
      end

      context "at the boundary: nothing buffered" do
        it "leaves the output open" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.counted_call { handle.reset_output }
          handle.closed?.should be_false
        end
      end

      context "just past the boundary: the request has been released" do
        it "raises IO::Error" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          handle = response.output.as(StreamResponse::OutputHandle)
          handle.release
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.reset_output }
        end
      end
    end
  end

  describe Amber::HTTP2::StreamResponse::PooledStreamOutput do
    describe "#write" do
      it "copies into the lease's buffer inside a call of the bound request" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        output = pooled_output_of(response)
        output.counted_call(output.lease.generation) { output.write("mine".to_slice) }
        String.new(output.lease.buffer.to_slice(output.@out_count)).should eq "mine"
      end

      context "at the boundary: outside any call (the raw output kept by a handler)" do
        it "raises IO::Error and copies nothing" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          output = pooled_output_of(response)
          expect_raises(IO::Error, /\AClosed stream\z/) { output.write("raw".to_slice) }
          expect_raises(IO::Error, /\AClosed stream\z/) { output.write(Bytes.new(8192, 1_u8)) }
          output.@out_count.should eq 0
        end
      end

      context "just past the boundary: a call of the previous request's generation" do
        it "raises IO::Error at its entry" do
          output = StreamResponse::PooledStreamOutput.new(nil, 4096)
          first = output.bind_for(spec_stream(1)).should_not be_nil
          output.lease.release(output, first)
          output.bind_for(spec_stream(3)).should_not be_nil
          expect_raises(IO::Error, /\AClosed stream\z/) { output.counted_call(first) { output.write("late".to_slice) } }
          output.@out_count.should eq 0
        end
      end
    end

    describe "#write_byte" do
      it "copies into the lease's buffer inside a call of the bound request" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        output = pooled_output_of(response)
        output.counted_call(output.lease.generation) { output.write_byte('m'.ord.to_u8) }
        output.lease.buffer[0].should eq 'm'.ord.to_u8
      end

      context "at the boundary: the buffer's last free byte" do
        it "fills it" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          output = pooled_output_of(response)
          output.counted_call(output.lease.generation) do
            output.write(Bytes.new(4095, 1_u8))
            output.write_byte(2_u8)
          end
          output.@out_count.should eq 4096
        end
      end

      context "just past the boundary: outside any call" do
        it "raises IO::Error and copies nothing" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          output = pooled_output_of(response)
          expect_raises(IO::Error, /\AClosed stream\z/) { output.write_byte(1_u8) }
          output.@out_count.should eq 0
        end
      end
    end

    describe "#close" do
      it "ends the response inside a call of the bound request" do
        response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
        output = pooled_output_of(response)
        # The spec stream has no live connection, so the end it sends fails:
        # the close ran.
        expect_raises(HTTP::Server::ClientError, "Error while writing data to the client") do
          output.counted_call(output.lease.generation) { output.close }
        end
      end

      context "at the boundary: the output is already closed" do
        it "does nothing, even outside a call" do
          output = StreamResponse::ReleasedOutput.new
          output.close
          output.closed?.should be_true
        end
      end

      context "just past the boundary: an open output outside any call" do
        it "raises IO::Error and leaves it open" do
          response = ResponsePool.new(buffer_bytesize: 4096).take(spec_stream(1))
          output = pooled_output_of(response)
          expect_raises(IO::Error, /\AClosed stream\z/) { output.close }
          output.closed?.should be_false
        end
      end
    end

    describe "#synchronize_calls" do
      it "runs the block holding the output's call lock" do
        output = StreamResponse::PooledStreamOutput.new(nil, 4096)
        output.synchronize_calls { output.try_synchronize_calls { }.should be_true }
      end

      context "at the boundary: a call inside a call of the same fiber" do
        it "runs at once" do
          output = StreamResponse::PooledStreamOutput.new(nil, 4096)
          output.synchronize_calls { output.synchronize_calls { 1 } }.should eq 1
        end
      end

      context "just past the boundary: the block raises" do
        it "lets the lock go" do
          output = StreamResponse::PooledStreamOutput.new(nil, 4096)
          expect_raises(Exception, "call failed") { output.synchronize_calls { raise "call failed" } }
          output.try_synchronize_calls { }.should be_true
        end
      end
    end

    describe "#try_synchronize_calls" do
      it "runs the block and returns true when no call is running" do
        StreamResponse::PooledStreamOutput.new(nil, 4096).try_synchronize_calls { }.should be_true
      end

      context "at the boundary: the current fiber runs a call" do
        it "runs the block and returns true" do
          output = StreamResponse::PooledStreamOutput.new(nil, 4096)
          output.synchronize_calls { output.try_synchronize_calls { }.should be_true }
        end
      end

      context "just past the boundary: another fiber runs a call" do
        it "returns false at once" do
          output = StreamResponse::PooledStreamOutput.new(nil, 4096)
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            output.synchronize_calls do
              holding.send(nil)
              release.receive
            end
          end
          holding.receive
          output.try_synchronize_calls { }.should be_false
          release.send(nil)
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
          expect_raises(IO::Error, /\AClosed stream\z/) { output.lease.enter(generation) }
        end
      end
    end

    describe "#buffer_size=" do
      it "keeps the lease's size" do
        StreamResponse::PooledStreamOutput.new(nil, 4096).buffer_size.should eq 4096
      end

      context "at the boundary: the same size" do
        it "still raises, since the size belongs to the lease" do
          expect_raises(ArgumentError, "A pooled HTTP/2 output's buffer size is fixed") { StreamResponse::PooledStreamOutput.new(nil, 4096).buffer_size = 4096 }
        end
      end

      context "just past the boundary: another size" do
        it "raises" do
          expect_raises(ArgumentError, "A pooled HTTP/2 output's buffer size is fixed") { StreamResponse::PooledStreamOutput.new(nil, 4096).buffer_size = 8192 }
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
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.write("late".to_slice) }
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.flush }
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
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.write("late".to_slice) }
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.flush }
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
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.write("late".to_slice) }
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.flush }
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
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.write("late".to_slice) }
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.flush }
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
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.write("late".to_slice) }
          expect_raises(IO::Error, /\AClosed stream\z/) { handle.flush }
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
          expect_raises(IO::Error, /\AClosed stream\z/) { StreamResponse::ReleasedOutput.new.print "x" }
        end
      end

      context "just past the boundary: a reset that would reopen it" do
        it "raises" do
          expect_raises(IO::Error, /\AClosed stream\z/) { StreamResponse::ReleasedOutput.new.reset }
        end
      end
    end

    describe "#stage_headers" do
      it "raises, so no finished response stages header fields in the shared list" do
        expect_raises(IO::Error, /\AClosed stream\z/) do
          StreamResponse::ReleasedOutput::INSTANCE.stage_headers(spec_stream(1), ::HTTP::Status::OK, ::HTTP::Headers{"x-request-of" => "a"})
        end
      end

      context "at the boundary: headers with no fields" do
        it "raises" do
          expect_raises(IO::Error, /\AClosed stream\z/) do
            StreamResponse::ReleasedOutput::INSTANCE.stage_headers(spec_stream(1), ::HTTP::Status::NO_CONTENT, ::HTTP::Headers.new)
          end
        end
      end

      context "just past the boundary: an output made apart from the shared one" do
        it "raises" do
          expect_raises(IO::Error, /\AClosed stream\z/) do
            StreamResponse::ReleasedOutput.new.stage_headers(spec_stream(1), ::HTTP::Status::OK, ::HTTP::Headers{"x-request-of" => "a"})
          end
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
          expect_raises(Amber::Server::RequestSlotLease::AlreadyReturnedError, "Request slot already released") do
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
          expect_raises(IO::Error, /\AClosed stream\z/) { lease.enter(generation) }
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
        expect_raises(ArgumentError, "Request slot count must be between 1 and 16384, got 0") { Amber::Server::RequestSlotPool.new(0, 4096) }
      end
    end
  end
end
