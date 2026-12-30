require "../../spec_helper"

# Observes the bytes the real deadline credits between extensions.
private class ObserveWriteProgress < Amber::Server::ConnectionDeadline
  # Returns the accepted bytes since the last extension.
  def bytes_since_extension : UInt16
    @bytes_accepted_since_extension.to_u16
  end
end

# Counts the pieces handed to the deadline and the flushes that reach it.
private class CountResponseWrites < Amber::Server::ConnectionWithDeadlines
  getter write_count = 0_u32
  getter flush_count = 0_u32

  # Counts a write before passing it to the connection.
  def write(slice : Bytes) : Nil
    @write_count += 1_u32
    super
  end

  # Counts a flush before passing it to the connection.
  def flush : Nil
    @flush_count += 1_u32
    super
  end
end

private def prepare_counted_response(version : String = "HTTP/1.1", wire : IO::Memory = IO::Memory.new) : {Amber::Server::SlotResponse, CountResponseWrites, ObserveWriteProgress, IO::Memory}
  deadline = ObserveWriteProgress.new(wire, Amber::Server::ConnectionTimeouts.new(write: 10.seconds), Time.instant)
  deadline.start_handling_request
  connection = CountResponseWrites.new(wire, deadline)
  response = Amber::Server::SlotResponse.new(connection, Amber::Server::RequestSlotSource.new(nil, 4_096_u32), version)
  {response, connection, deadline, wire}
end

# Sends one X field of each size and compares the bytes, the writes and the credit.
private def expect_writes_and_progress(list_of_cases : Enumerable({UInt32, UInt8, UInt16})) : Nil
  list_of_cases.each do |size, writes, progress|
    response, connection, deadline, wire = prepare_counted_response
    value = "a" * size
    response.headers["X"] = value
    response.headers_written?.should be_false
    response.write_headers.should be_true
    wire.to_s.should eq "HTTP/1.1 200 OK\r\nX: #{value}\r\n\r\n"
    deadline.bytes_since_extension.should eq progress
    connection.write_count.should eq writes
  end
end

describe Amber::Server::SlotResponse do
  describe "#write_headers" do
    it "writes a short response in three steps, including repeated fields and the body" do
      response, connection, deadline, wire = prepare_counted_response
      response.headers.add("X", "one")
      response.headers.add("X", "two")
      response.print "hello"
      connection.write_count.should eq 0_u32
      response.close
      wire.to_s.should eq "HTTP/1.1 200 OK\r\nX: one\r\nX: two\r\nContent-Length: 5\r\n\r\nhello"
      deadline.bytes_since_extension.should eq wire.to_s.bytesize
      connection.write_count.should eq 3_u32
    end

    # In both contexts X, colon, space and two CRLFs take seven bytes in the
    # buffer. Each row gives the value size, the writes and the credit after
    # the last extension.
    context "at the boundary of 1,024 grouped bytes and 65,536 bytes of progress" do
      it "joins every field piece that fits, and keeps the credit one byte short of an extension" do
        expect_writes_and_progress({
          {0_u32, 2_u8, 24_u16},
          {1_016_u32, 2_u8, 1_040_u16},
          {1_017_u32, 2_u8, 1_041_u16},
          {65_511_u32, 5_u8, 65_535_u16},
        })
      end
    end

    context "just past the boundary of 1,024 grouped bytes, 65,536 bytes of progress and a connection that takes 17 bytes" do
      # A CRLF that crosses 65,536 counts as one accepted piece.
      it "sends the fitting prefix, then each later piece, and extends at the original piece" do
        expect_writes_and_progress({
          {1_018_u32, 3_u8, 1_042_u16},
          {1_020_u32, 4_u8, 1_044_u16},
          {65_512_u32, 5_u8, 0_u16},
          {65_513_u32, 5_u8, 0_u16},
          {65_514_u32, 5_u8, 2_u16},
          {65_515_u32, 5_u8, 2_u16},
          {65_516_u32, 5_u8, 4_u16},
          {65_537_u32, 5_u8, 5_u16},
        })
      end

      it "credits only the status line when the field write fails" do
        wire = IO::Memory.new(Bytes.new(17))
        response, _, deadline, _ = prepare_counted_response(wire: wire)
        response.headers["X"] = "value"
        error = expect_raises(IO::Error, "Non-resizeable stream") { response.write_headers }
        error.class.should eq IO::Error
        error.message.should eq "Non-resizeable stream"
        wire.to_s.should eq "HTTP/1.1 200 OK\r\n"
        deadline.bytes_since_extension.should eq 17
        response.headers_written?.should be_false
      end
    end

    it "sends an oversized first name and every later piece directly" do
      response, connection, deadline, wire = prepare_counted_response
      field_name = "X" * 1_025
      response.headers[field_name] = "a"
      response.headers["Y"] = "b"
      response.write_headers
      wire.to_s.should eq "HTTP/1.1 200 OK\r\n#{field_name}: a\r\nY: b\r\n\r\n"
      deadline.bytes_since_extension.should eq wire.to_s.bytesize
      connection.write_count.should eq 10_u32
    end

    it "refuses an invalid length before the first write" do
      response, connection, _, wire = prepare_counted_response
      response.headers["Content-Length"] = "5x"
      message = %(Response Content-Length "5x" is not 1*DIGIT within UInt64 (RFC 9110 section 8.6); the response was not sent)
      error = expect_raises(Amber::Server::InvalidContentLength, message) { response.write_headers }
      error.message.should eq message
      connection.write_count.should eq 0_u32
      wire.to_s.should eq ""
    end

    it "keeps the version, code and reason on every status line" do
      {"HTTP/1.0", "HTTP/1.1"}.each do |version|
        {HTTP::Status::OK, HTTP::Status::CREATED}.each do |status|
          {"OK", "Custom"}.each do |reason|
            response, _, _, wire = prepare_counted_response(version)
            response.status = status
            response.status_message = reason
            response.write_headers
            wire.to_s.should eq "#{version} #{status.code} #{reason}\r\n\r\n"
          end
        end
      end
    end

    it "keeps the earlier response's progress boundary on an early refusal" do
      response, connection, deadline, wire = prepare_counted_response
      deadline.writing_response(65_522) { }
      deadline.start_reading_head
      response.write_headers
      wire.to_s.should eq "HTTP/1.1 200 OK\r\n\r\n"
      deadline.bytes_since_extension.should eq 4
      connection.write_count.should eq 7
    end

    it "sends each server-sent event at the application flush" do
      response, connection, _, wire = prepare_counted_response
      response.content_type = "text/event-stream"
      response.print "data: a\n\n"
      response.flush
      connection.flush_count.should eq 1
      wire.to_s.should end_with("9\r\ndata: a\n\n\r\n")
      response.print "data: b\n\n"
      wire.to_s.should end_with("9\r\ndata: a\n\n\r\n")
      response.flush
      connection.flush_count.should eq 2
      wire.to_s.should end_with("9\r\ndata: b\n\n\r\n")
      response.close
      wire.to_s.should end_with("0\r\n\r\n")
    end
  end
end
