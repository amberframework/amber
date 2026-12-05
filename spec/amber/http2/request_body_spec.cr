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
  end
end
