require "../../spec_helper"

private class RequestBodySpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
  end
end

private def request_body_for_spec : Amber::HTTP2::RequestBody
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, RequestBodySpecHandler.new, policy)
  stream = Amber::HTTP2::Stream.new(connection, 1, [] of ::Mica::HPACK::Header, true)
  stream.request_body.should_not be_nil
end

module Amber::HTTP2
  describe RequestBody do
    it "keeps a body that arrives in one DATA frame as it came, with no copy and no queue" do
      payload = Bytes.new(257) { |index| (index % 251).to_u8 }
      body = request_body_for_spec
      body.append(payload)
      body.mark_ended
      body.holds_later_chunks?.should be_false
      # Fibers left by earlier specs may allocate meanwhile, so the
      # smallest of several measurements counts.
      list_of_bytesizes = Array.new(5) do
        spare_body = request_body_for_spec
        before = GC.stats.total_bytes
        spare_body.append(payload)
        GC.stats.total_bytes - before
      end
      list_of_bytesizes.min.should eq 0
      read = Bytes.new(300)
      count = body.take_into(read).should_not be_nil
      count.should eq 257
      read[0, count].should eq payload
      body.take_into(read).should eq 0
    end

    it "views lent bytes without a chunk, marked as lent until they are read" do
      body = request_body_for_spec
      body.can_view_next_bytes?.should be_true
      body.view_lent_bytes("lent".to_slice)
      body.may_view_lent_bytes?.should be_true
      body.can_view_next_bytes?.should be_false
      # The client has begun its body, so it waits for no 100 (Continue).
      body.expects_continue = true
      body.take_continue_request.should be_false
      read = Bytes.new(4)
      body.read(read[0, 3]).should eq 3
      body.can_view_next_bytes?.should be_false
      body.read(read + 3).should eq 1
      String.new(read).should eq "lent"
      body.may_view_lent_bytes?.should be_false
      body.can_view_next_bytes?.should be_true
    end

    it "takes no bytes into the view past a waiting chunk or uncredited bytes, or once it ended or was aborted" do
      body = request_body_for_spec
      body.append("first".to_slice)
      body.can_view_next_bytes?.should be_false
      body.take_into(Bytes.new(5)).should eq 5
      body.can_view_next_bytes?.should be_false
      body.take_acknowledgement.should eq 5
      body.can_view_next_bytes?.should be_true
      body.mark_ended
      body.can_view_next_bytes?.should be_false
      aborted_body = request_body_for_spec
      aborted_body.mark_aborted
      aborted_body.can_view_next_bytes?.should be_false
    end

    it "queues a streamed body's later frames and reads them in order across partial reads" do
      body = request_body_for_spec
      body.append("hello ".to_slice)
      body.append("streamed ".to_slice)
      body.holds_later_chunks?.should be_true
      read = Bytes.new(4)
      text = String.build do |io|
        body.append("body".to_slice)
        while count = body.take_into(read)
          break if count == 0
          io.write(read[0, count])
        end
      end
      text.should eq "hello streamed body"
      # Nothing has ended the body: the reader must wait for more.
      body.take_into(read).should be_nil
      body.append("!".to_slice)
      body.mark_ended
      body.take_into(read).should eq 1
      body.take_into(read).should eq 0
    end

    it "drops unread chunks on discard and credits them all" do
      body = request_body_for_spec
      body.append("abc".to_slice)
      body.append("defg".to_slice)
      body.take_into(Bytes.new(1)).should eq 1
      body.discard.should eq 7
      body.holds_later_chunks?.should be_false
      body.mark_ended
      body.take_into(Bytes.new(4)).should eq 0
    end

    describe "#keep_lent_bytes" do
      it "copies only the unread part of lent chunks, so a kept body survives the next read into the buffer" do
        read_buffer = "abcdefghij".to_slice.dup
        body = request_body_for_spec
        body.append(read_buffer[0, 4])
        body.append(read_buffer[4, 6])
        body.holds_lent_bytes?.should be_true
        # The handler read "ab" before the next socket read.
        read = Bytes.new(2)
        body.take_into(read).should eq 2
        body.keep_lent_bytes
        body.holds_lent_bytes?.should be_false
        # The next socket read overwrites the buffer the payloads viewed.
        read_buffer.fill('X'.ord.to_u8)
        body.mark_ended
        text = String.build do |io|
          while (count = body.take_into(read)) && count > 0
            io.write(read[0, count])
          end
        end
        text.should eq "cdefghij"
      end

      it "copies only the chunks lent since the last keep" do
        first_buffer = "1234".to_slice.dup
        body = request_body_for_spec
        body.append(first_buffer)
        body.keep_lent_bytes
        kept = body.@first_chunk.should_not be_nil
        second_buffer = "5678".to_slice.dup
        body.append(second_buffer)
        body.keep_lent_bytes
        # The first chunk, already the body's own, is not copied again.
        again = body.@first_chunk.should_not be_nil
        again.to_unsafe.should eq kept.to_unsafe
        first_buffer.fill(0_u8)
        second_buffer.fill(0_u8)
        body.mark_ended
        read = Bytes.new(8)
        body.take_into(read).should eq 4
        body.take_into(read[4, 4]).should eq 4
        String.new(read).should eq "12345678"
      end

      it "copies nothing of a body its handler drained before the next read" do
        read_buffer = Bytes.new(2_508, 7_u8)
        read = Bytes.new(2_508)
        # Fibers left by earlier specs may allocate meanwhile, so the
        # smallest of several measurements counts.
        list_of_bytesizes = Array.new(5) do
          body = request_body_for_spec
          body.append(read_buffer)
          body.take_into(read).should eq 2_508
          body.holds_lent_bytes?.should be_true
          before = GC.stats.total_bytes
          body.keep_lent_bytes
          GC.stats.total_bytes - before
        end
        list_of_bytesizes.min.should eq 0
      end
    end
  end
end

module Amber::HTTP2
  describe "RFC 9113 §6.9.1 buffered body credit" do
    it "returns exactly the first 16,384 consumed bytes once and retains the next byte" do
      body = request_body_for_spec
      body.append(Bytes.new(16_384, 0x61_u8))
      body.append(Bytes[0x62])
      body.take_acknowledgement.should eq 0
      body.take_into(Bytes.new(16_383)).should eq 16_383
      body.take_acknowledgement.should eq 0
      trigger = Bytes.new(1)
      body.take_into(trigger).should eq 1
      trigger[0].should eq 0x61_u8
      body.take_acknowledgement.should eq 16_384
      body.take_acknowledgement.should eq 0
      body.take_into(trigger).should eq 1
      trigger[0].should eq 0x62_u8
      body.take_acknowledgement.should eq 1
      body.take_acknowledgement.should eq 0
    end
  end
end
