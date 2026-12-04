require "../../spec_helper"

private PREFACE_BYTES = Amber::Mica::HTTP2::PREFACE

# Writes *list_of_parts* into a pipe, pausing between them so each arrives
# in its own read, and returns the reading end.
private def pipe_with(*list_of_parts : Bytes) : IO::FileDescriptor
  reader, writer = IO.pipe
  spawn(name: "preface detection spec writer") do
    list_of_parts.each do |part|
      writer.write(part)
      writer.flush
      sleep 10.milliseconds
    end
    writer.close
  end
  reader
end

module Amber::HTTP2
  describe PrefaceDetection do
    describe ".detect" do
      it "finds the preface without consuming it when it is all there" do
        io = pipe_with(PREFACE_BYTES + "rest".to_slice)
        detection = PrefaceDetection.detect(io, true)
        detection.is_http2?.should be_true
        detection.list_of_early_bytes.empty?.should be_true
        io.gets_to_end.to_slice.should eq PREFACE_BYTES + "rest".to_slice
      end

      it "reads on when the preface arrives in pieces, and hands the bytes over" do
        io = pipe_with(PREFACE_BYTES[0, 3], PREFACE_BYTES[3, 21])
        detection = PrefaceDetection.detect(io, true)
        detection.is_http2?.should be_true
        detection.list_of_early_bytes.should eq PREFACE_BYTES
      end

      it "answers HTTP/1.1 for a request line, leaving it unread" do
        io = pipe_with("GET / HTTP/1.1\r\n\r\n".to_slice)
        detection = PrefaceDetection.detect(io, true)
        detection.is_http2?.should be_false
        detection.list_of_early_bytes.empty?.should be_true
        io.gets.should eq "GET / HTTP/1.1"
      end

      it "answers HTTP/1.1 for a POST that arrives one letter first, keeping what it read" do
        io = pipe_with("P".to_slice, "OST / HTTP/1.1\r\n".to_slice)
        detection = PrefaceDetection.detect(io, true)
        detection.is_http2?.should be_false
        replayed = ReplayedIO.new(detection.list_of_early_bytes, io)
        replayed.gets.should eq "POST / HTTP/1.1"
      end

      it "answers HTTP/1.1 for the preface when h2c is off" do
        io = pipe_with(PREFACE_BYTES)
        PrefaceDetection.detect(io, false).is_http2?.should be_false
      end

      it "answers HTTP/1.1 for a connection that closes at once" do
        PrefaceDetection.detect(pipe_with(Bytes.empty), true).is_http2?.should be_false
      end
    end
  end

  describe ReplayedIO do
    it "returns the early bytes, then reads the connection, and writes through" do
      inner = IO::Memory.new
      inner.print "world"
      inner.rewind
      replayed = ReplayedIO.new("hello ".to_slice, inner)
      replayed.gets_to_end.should eq "hello world"
      replayed.print "!"
      inner.to_s.should eq "world!"
    end
  end
end
