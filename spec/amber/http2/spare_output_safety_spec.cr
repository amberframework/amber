require "../../spec_helper"

# The connection's spare output (#1526) under the AC12 rules (design AC12,
# section 3.5, S4 to S6): with request slots off the spare is a
# `PooledStreamOutput` bound under a new generation and kept only after a
# clean release; with request slots on there is no spare; its HPACK field
# list is reused only once the core has encoded the fields; and the end of
# the connection retires every response and returns the spare.
{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  module Amber::HTTP2
    private class SpareOutputSpecHandler
      include ::HTTP::Handler

      def call(context : ::HTTP::Server::Context)
      end
    end

    module SpareOutputSpec
      BUFFER_BYTESIZE = 4_096_u32

      class_getter context : Fiber::ExecutionContext::Parallel { Fiber::ExecutionContext::Parallel.new("h2-spare-race", 4) }

      def self.connection(response_pool : ResponsePool = ResponsePool.new(buffer_bytesize: BUFFER_BYTESIZE),
                          request_slot_pool : Amber::Server::RequestSlotPool? = nil,
                          socket : IO = IO::Memory.new) : ServeConnection
        policy = ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
        ServeConnection.new(socket, SpareOutputSpecHandler.new, policy, response_pool, request_slot_pool: request_slot_pool)
      end

      def self.stream(connection : ServeConnection, stream_id : Int32) : Stream
        list_of_headers = [::Mica::HPACK::Header.new(":method", "GET"), ::Mica::HPACK::Header.new(":scheme", "http"),
                           ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", "/")]
        Stream.new(connection, stream_id, list_of_headers, false)
      end

      def self.pooled_output(response : StreamResponse) : StreamResponse::PooledStreamOutput
        response.@original_output.as(StreamResponse::PooledStreamOutput)
      end

      def self.buffered_text(output : StreamResponse::PooledStreamOutput) : String
        String.new(output.lease.buffer.to_slice(output.@out_count))
      end
    end

    describe ServeConnection do
      describe "spare output, request slots off" do
        it "binds the spare's lease under a new generation for the request that takes it" do
          connection = SpareOutputSpec.connection
          first = connection.take_response(SpareOutputSpec.stream(connection, 1))
          output = SpareOutputSpec.pooled_output(first)
          first_generation = output.lease.generation
          connection.give_back_response(first).should be_true
          connection.spare_output.should be(output)

          second = connection.take_response(SpareOutputSpec.stream(connection, 3))
          SpareOutputSpec.pooled_output(second).should be(output)
          output.lease.generation.should be > first_generation
          expect_raises(IO::Error, /\AClosed stream\z/) { first.print "written after the request ended" }
          second.print "second"
          SpareOutputSpec.buffered_text(output).should eq "second"
        end

        it "lets no writer of a kept response reach the spare's next use (several writers, 4 threads)" do
          connection = SpareOutputSpec.connection
          reuse_count = 0
          200.times do |round|
            kept = connection.take_response(SpareOutputSpec.stream(connection, 4 * round + 1))
            kept_output = SpareOutputSpec.pooled_output(kept)
            outcomes = Channel(Int32).new(4)
            4.times do |writer|
              SpareOutputSpec.context.spawn do
                late_writes = 0
                20.times do
                  kept.print "A#{writer};"
                  Fiber.yield
                rescue IO::Error
                  late_writes += 1
                end
                outcomes.send(late_writes)
              end
            end
            Fiber.yield
            released_cleanly = connection.give_back_response(kept)

            taken = connection.take_response(SpareOutputSpec.stream(connection, 4 * round + 3))
            taken_output = SpareOutputSpec.pooled_output(taken)
            # Only an output released with no write in flight is ever reused.
            if taken_output.same?(kept_output)
              released_cleanly.should be_true
              reuse_count += 1
            end
            taken.print "BYTES-OF-B-#{round};"
            4.times { outcomes.receive }

            SpareOutputSpec.buffered_text(taken_output).should eq "BYTES-OF-B-#{round};"
            taken_output.lease.writer_count.should eq 0
            expect_raises(IO::Error, /\AClosed stream\z/) { kept.print "A after B" }
            connection.give_back_response(taken)
          end
          reuse_count.should be > 0
        end

        it "never reuses a quarantined output: one whose request still had a write in flight at the release" do
          pool = ResponsePool.new(buffer_bytesize: SpareOutputSpec::BUFFER_BYTESIZE)
          connection = SpareOutputSpec.connection(pool)
          finished = connection.take_response(SpareOutputSpec.stream(connection, 1))
          output = SpareOutputSpec.pooled_output(finished)
          in_call = Channel(Nil).new(1)
          gate = Channel(Nil).new
          left = Channel(Nil).new(1)
          handle = finished.output.as(StreamResponse::OutputHandle)
          spawn do
            handle.counted_call do
              in_call.send(nil)
              gate.receive
            end
            left.send(nil)
          end
          in_call.receive

          connection.give_back_response(finished).should be_false
          connection.spare_output.should be_nil
          pool.idle_count.should eq 0
          output.lease.quarantined?.should be_true
          gate.send(nil)
          left.receive

          4.times do |offset|
            taken = connection.take_response(SpareOutputSpec.stream(connection, 3 + 2 * offset))
            SpareOutputSpec.pooled_output(taken).should_not be(output)
            connection.give_back_response(taken).should be_true
          end
          connection.spare_output.should_not be(output)
        end

        it "keeps the field list once the core has encoded its fields, for the next request" do
          connection = SpareOutputSpec.connection
          stream = SpareOutputSpec.stream(connection, 1)
          finished = connection.take_response(stream)
          output = SpareOutputSpec.pooled_output(finished)
          finished.headers["X-First"] = "one"
          finished.output.as(StreamResponse::OutputHandle).counted_call { finished.write_headers }
          list_of_fields = output.list_of_header_fields
          stream.take_staged_headers.should be(list_of_fields)
          connection.give_back_response(finished).should be_true
          connection.spare_output.should be(output)
          output.list_of_header_fields.should be(list_of_fields)
        end

        it "gives the spare a fresh field list while the finished stream still holds its staged fields unsent" do
          connection = SpareOutputSpec.connection
          tunnel_stream = SpareOutputSpec.stream(connection, 1)
          finished = connection.take_response(tunnel_stream)
          output = SpareOutputSpec.pooled_output(finished)
          finished.headers["X-Tunnel"] = "first"
          finished.output.as(StreamResponse::OutputHandle).counted_call { finished.write_headers }
          staged = output.list_of_header_fields
          # Retired before its HEADERS leave, as the tunnel hand-off does.
          connection.give_back_response(finished).should be_true

          spare = connection.spare_output.should_not be_nil
          spare.list_of_header_fields.should_not be(staged)
          second = connection.take_response(SpareOutputSpec.stream(connection, 3))
          second.headers["X-Second"] = "second"
          second.output.as(StreamResponse::OutputHandle).counted_call { second.write_headers }

          list_of_sent = tunnel_stream.take_staged_headers
          list_of_sent.should be(staged)
          list_of_sent.map(&.name).should eq [":status", "x-tunnel"]
        end

        it "stages headers into a fresh list, not the output's, outside a call of the live request" do
          connection = SpareOutputSpec.connection
          stream = SpareOutputSpec.stream(connection, 1)
          response = connection.take_response(stream)
          output = SpareOutputSpec.pooled_output(response)
          response.headers["X-Outside"] = "yes"
          response.write_headers
          stream.holds_staged_headers?(output.list_of_header_fields).should be_false
          stream.take_staged_headers.map(&.name).should eq [":status", "x-outside"]
        end

        it "retires a response still held when the connection ends, and keeps nothing of it" do
          pool = ResponsePool.new(buffer_bytesize: SpareOutputSpec::BUFFER_BYTESIZE)
          connection = SpareOutputSpec.connection(pool)
          spare_source = connection.take_response(SpareOutputSpec.stream(connection, 1))
          connection.give_back_response(spare_source)
          spare = connection.spare_output.should_not be_nil
          held = connection.take_response(SpareOutputSpec.stream(connection, 3))
          SpareOutputSpec.pooled_output(held).should be(spare)

          # The empty socket ends at once; the backstop retires *held*.
          connection.perform
          held.retired?.should be_true
          expect_raises(IO::Error, /\AClosed stream\z/) { held.print "after the end" }
          connection.give_back_response(held).should be_true
          connection.spare_output.should be_nil
          pool.idle_count.should eq 0
        end

        it "returns the spare to the pool when the connection ends" do
          pool = ResponsePool.new(buffer_bytesize: SpareOutputSpec::BUFFER_BYTESIZE)
          connection = SpareOutputSpec.connection(pool)
          finished = connection.take_response(SpareOutputSpec.stream(connection, 1))
          connection.give_back_response(finished)
          spare = connection.spare_output.should_not be_nil
          connection.perform
          connection.spare_output.should be_nil
          pool.idle_count.should eq 1
          pool.take(SpareOutputSpec.stream(connection, 3)).@original_output.should be(spare)
        end
      end

      describe "request slots on" do
        it "keeps no spare: every stream gets a fresh slot output" do
          slot_pool = Amber::Server::RequestSlotPool.new(2, SpareOutputSpec::BUFFER_BYTESIZE)
          response_pool = ResponsePool.new(buffer_bytesize: SpareOutputSpec::BUFFER_BYTESIZE)
          connection = SpareOutputSpec.connection(response_pool, slot_pool)
          first = connection.take_response(SpareOutputSpec.stream(connection, 1))
          first_output = first.@original_output
          first_output.should be_a(StreamResponse::SlotStreamOutput)
          first.print "first"
          connection.give_back_response(first).should be_true
          connection.spare_output.should be_nil

          second = connection.take_response(SpareOutputSpec.stream(connection, 3))
          second.@original_output.should be_a(StreamResponse::SlotStreamOutput)
          second.@original_output.should_not be(first_output)
          connection.give_back_response(second).should be_true
          connection.spare_output.should be_nil
          response_pool.idle_count.should eq 0
        end
      end
    end
  end
{% end %}
