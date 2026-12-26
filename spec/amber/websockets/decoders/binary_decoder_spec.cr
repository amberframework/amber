require "../../../spec_helper"

# The frame of *fields* as the format describes it: the field count, then
# each key and value behind its length, in Base64.
private def binary_frame(fields : Hash(String, String)) : String
  io = IO::Memory.new
  io.write_bytes(fields.size.to_u32, IO::ByteFormat::BigEndian)
  fields.each do |pair|
    pair.each do |text|
      io.write_bytes(text.bytesize.to_u32, IO::ByteFormat::BigEndian)
      io << text
    end
  end
  Base64.strict_encode(io.to_slice)
end

module Amber
  describe Amber::WebSockets::Decoders::BinaryDecoder do
    describe "#encode and #decode" do
      it "reads the event, topic and payload of a frame" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        original = {"event" => "message", "topic" => "room:1", "payload" => "hello"}

        decoded = decoder.decode(binary_frame(original))

        decoded.event.should eq "message"
        decoded.topic.should eq "room:1"
        decoded.payload_as(String).should eq "hello"
      end

      it "keeps other fields as strings and leaves the payload null without one" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        decoded = decoder.decode(binary_frame({"event" => "message", "topic" => "room:1", "key" => "", "greeting" => "hello world"}))

        decoded.payload.raw.should be_nil
        decoded.json_unmapped.should eq({"key" => JSON::Any.new(""), "greeting" => JSON::Any.new("hello world")})
      end

      it "round-trips a Message through encode and decode" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        message = WebSockets::Message.parse(%|{"event":"message","topic":"room:1","payload":"hello","ref":"7"}|)

        decoder.decode(decoder.encode(message)).to_json.should eq message.to_json
      end
    end

    describe "#decode: event and topic" do
      it "reads event and topic into the Message" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        decoded = decoder.decode(binary_frame({"topic" => "room:1", "event" => "join"}))
        {decoded.event, decoded.topic}.should eq({"join", "room:1"})
      end

      context "at the boundary: the smallest message" do
        it "accepts an empty event and topic" do
          decoded = WebSockets::Decoders::BinaryDecoder.new.decode(binary_frame({"event" => "", "topic" => ""}))
          decoded.event.should eq ""
          decoded.topic.should eq ""
        end
      end

      context "just past the boundary: a frame without event or topic" do
        {"event", "topic"}.each do |field|
          it "refuses a frame without #{field} with DecoderError" do
            decoder = WebSockets::Decoders::BinaryDecoder.new
            fields = {"event" => "message", "topic" => "room:1"}
            fields.delete(field)
            raw = binary_frame(fields)
            error = expect_raises(WebSockets::Decoders::DecoderError, %(Failed to decode binary message: missing "#{field}")) do
              decoder.decode(raw)
            end
            error.raw_message.should eq raw
          end
        end

        it "refuses an empty frame with DecoderError" do
          expect_raises(WebSockets::Decoders::DecoderError, "Failed to decode binary message: End of file reached") do
            WebSockets::Decoders::BinaryDecoder.new.decode("")
          end
        end
      end
    end

    describe "#decode" do
      it "raises DecoderError for invalid Base64" do
        decoder = WebSockets::Decoders::BinaryDecoder.new

        expect_raises(WebSockets::Decoders::DecoderError, /Failed to decode binary/) do
          decoder.decode("!!!not-base64!!!")
        end
      end

      it "raises DecoderError for truncated binary data" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        # Create data that is too short (just 2 bytes instead of 4 for the field count)
        truncated = Base64.strict_encode(Bytes[0, 1])

        expect_raises(WebSockets::Decoders::DecoderError, /Failed to decode binary/) do
          decoder.decode(truncated)
        end
      end
    end

    describe "#decode with hostile length prefixes" do
      it "rejects a length prefix larger than the message without allocating it" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        # One field whose key claims 4 GiB - 1 bytes but carries none.
        hostile = Base64.strict_encode(Bytes[0, 0, 0, 1, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0])

        allocated = bytes_allocated_by do
          expect_raises(WebSockets::Decoders::DecoderError, /length prefix/) do
            decoder.decode(hostile)
          end
        end
        allocated.should be < 1_048_576_u64
      end

      it "rejects a field count the message cannot hold" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        hostile = Base64.strict_encode(Bytes[0xFF, 0xFF, 0xFF, 0xFF])

        expect_raises(WebSockets::Decoders::DecoderError, /field count/) do
          decoder.decode(hostile)
        end
      end
    end

    describe "#decode with hostile frames" do
      it "rejects a huge Base64 frame before decoding it" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        huge_frame = "AAAA" + "A" * 8_000_000

        allocated = bytes_allocated_by do
          expect_raises(WebSockets::Decoders::DecoderError, /frame exceeds/) do
            decoder.decode(huge_frame)
          end
        end
        allocated.should be < 1_048_576_u64
      end

      it "rejects trailing bytes after the declared fields" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        message = Base64.decode(binary_frame({"event" => "message"}))
        padded = Bytes.new(message.size + 4)
        message.copy_to(padded)

        expect_raises(WebSockets::Decoders::DecoderError, /trailing bytes/) do
          decoder.decode(Base64.strict_encode(padded))
        end
      end

      it "checks the decoded frame size exactly" do
        # Two fields, "event" and "topic", with empty values: 30 bytes.
        frame = binary_frame({"event" => "", "topic" => ""})
        Base64.decode(frame).size.should eq 30

        WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 30).decode(frame).event.should eq ""
        expect_raises(WebSockets::Decoders::DecoderError, /frame exceeds 29 bytes/) do
          WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 29).decode(frame)
        end
      end

      it "honors a smaller max_frame_bytes" do
        decoder = WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 8)
        encoded = binary_frame({"event" => "message"})

        expect_raises(WebSockets::Decoders::DecoderError, /frame exceeds/) do
          decoder.decode(encoded)
        end
      end
    end

    describe "#encode" do
      it "writes a Message's event, topic, payload and other fields as strings" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        message = WebSockets::Message.parse(%|{"event":"test","topic":"room:1","payload":"value","data":"x"}|)

        decoder.encode(message).should eq binary_frame({"event" => "test", "topic" => "room:1", "payload" => "value", "data" => "x"})
      end

      context "at the boundary: a Message without a payload" do
        it "leaves the payload out" do
          decoder = WebSockets::Decoders::BinaryDecoder.new
          decoder.encode(WebSockets::Message.new("test", "room:1")).should eq binary_frame({"event" => "test", "topic" => "room:1"})
        end
      end

      context "just past the boundary: a frame larger than max_frame_bytes" do
        it "encodes it, and decode refuses it with FrameTooLargeError" do
          decoder = WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 29)
          encoded = decoder.encode(WebSockets::Message.new("", ""))
          expect_raises(WebSockets::Decoders::FrameTooLargeError, "Failed to decode binary message: frame exceeds 29 bytes") do
            decoder.decode(encoded)
          end
        end
      end
    end

    describe "#content_type" do
      it "returns application/octet-stream" do
        decoder = WebSockets::Decoders::BinaryDecoder.new
        decoder.content_type.should eq "application/octet-stream"
      end
    end
  end
end
