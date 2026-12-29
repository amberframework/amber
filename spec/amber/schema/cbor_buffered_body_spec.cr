require "../../spec_helper"

# A request body whose place a walk can compare.
private abstract class CheckedBody < IO
  # The bytes that nobody has read or skipped.
  abstract def rest : Bytes
end

# A request body of *bytes* that shows at most *window* of them per peek. One
# that *drains* shows what is left of a window, and the next window only when
# that is used up. The others always show a full window.
private class WindowedBody < CheckedBody
  # The reads that reached the body itself.
  getter reads = 0_u32
  # The looks at the body's buffer.
  getter peeks = 0_u32

  def initialize(bytes : Bytes, @window : UInt32, @peekable : Bool = true, @drains : Bool = false)
    @bytes = bytes
    @size = bytes.size.to_u32
  end

  def rest : Bytes
    @bytes
  end

  def read(slice : Bytes) : Int32
    @reads += 1_u32
    count = {slice.size, @bytes.size, left_in_window}.min
    @bytes[0, count].copy_to(slice)
    @bytes += count
    count
  end

  def peek : Bytes?
    @peeks += 1_u32
    @bytes[0, Math.min(@bytes.size, left_in_window)] if @peekable
  end

  def skip(bytes_count : Int) : Nil
    raise IO::EOFError.new if bytes_count > @bytes.size
    @bytes += bytes_count
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("read-only")
  end

  private def left_in_window : Int32
    window = @window.to_i32
    @drains ? window - (@size.to_i32 - @bytes.size) % window : window
  end
end

# A request body behind Crystal's own buffer, of *buffer_bytes*, as a
# connection has. A read of half the buffer or more goes around it when it is empty.
private class ConnectionBody < CheckedBody
  include IO::Buffered

  def initialize(bytes : Bytes, buffer_bytes : UInt32)
    @source = IO::Memory.new(bytes)
    self.buffer_size = buffer_bytes.to_i32
  end

  # Reads them all.
  def rest : Bytes
    getb_to_end
  end

  def unbuffered_read(slice : Bytes) : Int32
    @source.read(slice)
  end

  def unbuffered_write(slice : Bytes) : NoReturn
    raise IO::Error.new("read-only")
  end

  def unbuffered_flush : Nil
  end

  def unbuffered_close : Nil
  end

  def unbuffered_rewind : NoReturn
    raise IO::Error.new("read once")
  end
end

# A body that shows its bytes and refuses to move past them, as one whose
# deadline has passed.
private class RefusingBody < WindowedBody
  def skip(bytes_count : Int) : NoReturn
    raise IO::TimeoutError.new("too late")
  end
end

private class CountedWrites < IO
  getter writes = 0_u32
  getter written = IO::Memory.new

  def read(slice : Bytes) : NoReturn
    raise IO::Error.new("write-only")
  end

  def write(slice : Bytes) : Nil
    @writes += 1_u32
    @written.write(slice)
  end
end

# Broken on purpose: leaves the body before the bytes it read.
private class ForgetfulBody < Amber::Schema::CBOR::BufferedBody
  def skip_read_bytes : Nil
    @unread = Bytes.empty
    @bytes_to_skip = 0_u32
    @holds_a_peek = false
  end
end

# Broken on purpose: takes the last byte of a peek without reading it from the body.
private class GreedyBody < Amber::Schema::CBOR::BufferedBody
  private def fill_for?(size : UInt32) : Bool
    return true unless @unread.empty?
    skip_read_bytes
    @unread = @body.peek || Bytes.empty
    !@unread.empty?
  end
end

# Broken on purpose: a read longer than the bytes in hand takes those first and
# leaves the rest of itself to a second read.
private class SplittingBody < Amber::Schema::CBOR::BufferedBody
  private def fill_for?(size : UInt32) : Bool
    @unread.empty? ? super : true
  end
end

# Broken on purpose: peeks before a longer read too, which fills a buffer that
# the read would have gone around.
private class EagerBody < Amber::Schema::CBOR::BufferedBody
  private def fill_for?(size : UInt32) : Bool
    @body.peek if @unread.empty?
    super
  end
end

private class StoppedReading < Exception
end

private RULE = "Rule: a document reads the body's bytes once each, in order, and the body then stands after the last byte read."

# Reads bodies of 0 to 5 bytes, in windows of 1 to 3 that drain or stay full,
# with every list of up to four reads, ending normally and with an error. Returns the cases, or the
# first one that breaks `RULE`.
private def walk_reads(reader : T.class) : UInt32 | String forall T
  # 0 is `read_byte`; the last size is longer than every body.
  read_sizes = {0_u32, 1_u32, 2_u32, 8_u32}
  buffer = Bytes.new(8)
  cases = 0_u32
  { {true, false}, {true, true}, {false, false} }.each do |(peekable, drains)|
    (0..5).each do |body_size|
      whole = Bytes.new(body_size) { |index| (index + 1).to_u8 }
      (1_u32..3_u32).each do |window|
        (0..4).each do |read_count|
          (read_sizes.size ** read_count).times do |choice|
            {false, true}.each do |fails|
              body = WindowedBody.new(whole, window, peekable, drains)
              seen = [] of UInt8
              ended_early = false
              begin
                reader.read(body) do |document|
                  remaining = choice
                  read_count.times do
                    size = read_sizes[remaining % read_sizes.size]
                    remaining //= read_sizes.size
                    if size == 0
                      byte = document.read_byte
                      count = byte ? 1 : 0
                      seen << byte if byte
                    else
                      count = document.read(buffer[0, size])
                      seen.concat(buffer[0, count])
                    end
                    ended_early ||= count == 0 && seen.size < body_size
                  end
                  raise StoppedReading.new if fails
                end
              rescue StoppedReading
              end
              unless !ended_early && seen == whole[0, seen.size].to_a && body.rest == whole[seen.size..]
                return "#{RULE} Body #{whole.to_a}, window #{window}, peekable #{peekable}, drains #{drains}, choice #{choice} of #{read_count} reads, fails #{fails}: read #{seen}, left #{body.rest.to_a}"
              end
              cases += 1_u32
            end
          end
        end
      end
    end
  end
  cases
end

private LIMIT_RULE = "Rule: a body with limits ends the reading with the same error, in the same read, with the same bytes read before it, and stands in the same place, as when every read reaches the body itself."

# What the reads of `walk_limits` gave: the bytes, and the read that passed a
# limit with its error.
private record LimitedReading, seen : Array(UInt8), refused_read : UInt8?, error : String?

# Reads *list_of_sizes* from *document*, each one to its end or to the end of the body.
private def read_with_limit(document : IO, list_of_sizes : Array(UInt8)) : LimitedReading
  seen = [] of UInt8
  list_of_sizes.each_with_index do |size, index|
    piece = Bytes.new(size)
    filled = 0_u8
    while filled < size
      count = size == 1 ? (document.read_byte.try { |byte| piece[0] = byte; 1_u8 } || 0_u8) : document.read(piece[filled..]).to_u8
      break if count == 0
      filled += count
    end
    seen.concat(piece[0, filled])
  rescue error : Amber::Exceptions::ParameterLimitExceeded
    return LimitedReading.new(seen, index.to_u8, error.message)
  end
  LimitedReading.new(seen, nil, nil)
end

# *body* under a total limit, and under a segment limit when there is one.
private def limited(body : IO, limit : UInt64, segment_limit : UInt32?) : Amber::Router::Parsers::BoundedIO
  bounded = Amber::Router::Parsers::BoundedIO.new(body, limit, "total")
  bounded.begin_segment(segment_limit, "segment") if segment_limit
  bounded
end

# How a body of `walk_limits` hands out its bytes.
private enum Source
  FullWindows
  DrainingWindows
  ConnectionBuffer
end

private def body_from(source : Source, bytes : Bytes, window : UInt32) : CheckedBody
  return ConnectionBody.new(bytes, window + 3) if source.connection_buffer?
  WindowedBody.new(bytes, window, drains: source.draining_windows?)
end

# Compares *reader* with a direct reading of bodies of 0 to 5 bytes under
# total limits of 0 to 5, without a segment limit and with one of 3, in
# windows of 1, 2, 3 and 5 or connection buffers of 4, 5, 6 and 8 (four is the
# smallest that a read of one byte fills), with every list of up to five reads of 1, 2 or 4
# bytes, so a read can be longer than a window. Returns the cases, or the first one that breaks `LIMIT_RULE`.
private def walk_limits(reader : T.class) : UInt32 | String forall T
  cases = 0_u32
  (0_u8..5_u8).each do |body_size|
    whole = Bytes.new(body_size.to_i32) { |index| (index + 1).to_u8 }
    (0_u64..5_u64).each do |limit|
      {nil, 3_u32}.each do |segment_limit|
        {Source::FullWindows, Source::DrainingWindows, Source::ConnectionBuffer}.each_cartesian({1_u32, 2_u32, 3_u32, 5_u32}) do |(source, window)|
          (0_u8..5_u8).each do |read_count|
            (3_u8 ** read_count).times do |choice|
              list_of_sizes = Array(UInt8).new(read_count.to_i32) { |index| 1_u8 << (choice // 3_u8 ** index % 3) }
              direct_body = body_from(source, whole, window)
              direct = read_with_limit(limited(direct_body, limit, segment_limit), list_of_sizes)
              body = body_from(source, whole, window)
              reading = nil.as(LimitedReading?)
              late_error = nil.as(String?)
              begin
                reader.read(limited(body, limit, segment_limit)) { |document| reading = read_with_limit(document, list_of_sizes) }
              rescue error : Amber::Exceptions::ParameterLimitExceeded
                late_error = "noticed only at the end: #{error.message}"
              end
              left = body.rest
              direct_left = direct_body.rest
              unless reading == direct && late_error.nil? && left == direct_left
                return "#{LIMIT_RULE} Body #{whole.to_a}, limit #{limit}, segment limit #{segment_limit.inspect}, #{source}, window #{window}, reads #{list_of_sizes}: #{reading}, left #{left.to_a}, #{late_error || "no late error"}, instead of #{direct}, left #{direct_left.to_a}"
              end
              cases += 1_u32
            end
          end
        end
      end
    end
  end
  cases
end

# A string value whose encoding, with its three-byte head, is *size* bytes.
private def text_of_encoded_size(size : UInt16) : JSON::Any
  JSON::Any.new("a" * (size - 3))
end

describe Amber::Schema::CBOR::BufferedBody do
  describe ".read" do
    it "reads every small body once and leaves it after the last byte read" do
      walk_reads(Amber::Schema::CBOR::BufferedBody).should eq 36_828_u32
    end

    it "fails the walk when the reader does not move the body" do
      walk_reads(ForgetfulBody).as?(String).to_s.should start_with(RULE)
    end

    it "ends at a body's limit exactly where direct reads end" do
      walk_limits(Amber::Schema::CBOR::BufferedBody).should eq 314_496_u32
    end

    it "fails the walk over limits when the last byte of a peek is taken like the others" do
      walk_limits(GreedyBody).as?(String).to_s.should start_with(LIMIT_RULE)
    end

    it "fails the walk over limits when a read longer than the bytes in hand is split" do
      walk_limits(SplittingBody).as?(String).to_s.should start_with(LIMIT_RULE)
    end

    it "fails the walk over limits when a longer read is peeked for" do
      walk_limits(EagerBody).as?(String).to_s.should start_with(LIMIT_RULE)
    end

    it "names the limit that direct reads name when a key goes around the body's buffer" do
      # {"": 1, "abcde": 1}: the buffer of four bytes is used up before the longer key.
      body = ConnectionBody.new(Bytes[0xa2, 0x60, 0x01, 0x65, 0x61, 0x62, 0x63, 0x64, 0x65, 0x01], 4_u32)
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the total limit of 8.") do
        Amber::Schema::CBOR.decode_object(limited(body, 8_u64, 7_u32))
      end
      body.rest.should eq Bytes[0x01]
    end

    it "moves a delimited body past its end mark" do
      connection = IO::Memory.new(Bytes[0xa0, 0x7c, 0x4e])
      Amber::Schema::CBOR.decode_object(IO::Delimited.new(connection, "|")).should eq({} of String => JSON::Any)
      connection.getb_to_end.should eq Bytes[0x4e]
    end

    it "raises what the reader raised when the body refuses to move" do
      expect_raises(StoppedReading, "stopped") do
        Amber::Schema::CBOR::BufferedBody.read(RefusingBody.new(Bytes[1, 2, 3], 3_u32)) do |document|
          document.read_byte.should eq 1_u8
          raise StoppedReading.new("stopped")
        end
      end
    end

    it "raises what the body raised when only the body fails" do
      expect_raises(IO::TimeoutError, "too late") do
        Amber::Schema::CBOR::BufferedBody.read(RefusingBody.new(Bytes[1, 2, 3], 3_u32), &.read_byte)
      end
    end

    it "names the limit that direct reads name when a key passes two limits" do
      # {"abc": 1}, whose key stands past the two bytes that a peek shows.
      document = Bytes[0xa1, 0x63, 0x61, 0x62, 0x63, 0x01]
      {4_u64, 5_u64}.each do |limit|
        body = WindowedBody.new(document, 2_u32)
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the segment limit of 3.") do
          Amber::Schema::CBOR.decode_object(limited(body, limit, 3_u32))
        end
        body.rest.should eq Bytes[0x63, 0x01]
      end
    end

    it "asks a body that cannot peek once, and then reads it directly" do
      body = WindowedBody.new(Bytes[1, 2, 3], 3_u32, peekable: false)
      Amber::Schema::CBOR::BufferedBody.read(body) { |document| {document.read_byte, document.read_byte} }.should eq({1_u8, 2_u8})
      body.peeks.should eq 1_u32
      body.reads.should eq 2_u32
      body.rest.should eq Bytes[3]
    end

    it "yields bytes in memory as they are" do
      bytes = Amber::Schema::CBOR::ByteReader.new(Bytes[1, 2])
      Amber::Schema::CBOR::BufferedBody.read(bytes, &.same?(bytes)).should be_true
    end

    context "at the boundary: an empty read, the shortest" do
      it "returns 0 and leaves the body alone" do
        body = WindowedBody.new(Bytes[1, 2], 2_u32)
        Amber::Schema::CBOR::BufferedBody.read(body, &.read(Bytes.empty)).should eq 0
        body.peeks.should eq 0_u32
        body.reads.should eq 0_u32
        body.rest.should eq Bytes[1, 2]
      end
    end

    context "at the boundary: a body as long as its own limit, 4 bytes" do
      it "raises what the reader raised" do
        body = Amber::Router::Parsers::BoundedIO.new(IO::Memory.new("abcd"), 4_u64, "max_body")
        expect_raises(StoppedReading, "stopped") do
          Amber::Schema::CBOR::BufferedBody.read(body) do |document|
            document.read_fully(Bytes.new(4))
            raise StoppedReading.new("stopped")
          end
        end
      end
    end

    context "just past the boundary: a body one byte longer than its limit" do
      it "raises the limit at the read of that byte, before the reader goes on" do
        body = Amber::Router::Parsers::BoundedIO.new(IO::Memory.new("abcd"), 3_u64, "max_body")
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_body limit of 3.") do
          Amber::Schema::CBOR::BufferedBody.read(body) do |document|
            document.read_fully(Bytes.new(4))
            raise StoppedReading.new("stopped")
          end
        end
      end
    end

    context "at the boundary: a first read of 1 byte, the longest that is peeked for" do
      it "is served from the body's buffer" do
        body = WindowedBody.new(Bytes[1, 2, 3], 3_u32)
        Amber::Schema::CBOR::BufferedBody.read(body, &.read(Bytes.new(1))).should eq 1
        body.peeks.should eq 1_u32
        body.reads.should eq 0_u32
        body.rest.should eq Bytes[2, 3]
      end
    end

    context "just past the boundary: a first read of 2 bytes" do
      it "goes to the body itself" do
        body = WindowedBody.new(Bytes[1, 2, 3], 3_u32)
        Amber::Schema::CBOR::BufferedBody.read(body, &.read(Bytes.new(2))).should eq 2
        body.peeks.should eq 0_u32
        body.reads.should eq 1_u32
        body.rest.should eq Bytes[3]
      end
    end
  end
end

describe Amber::Schema::CBOR do
  describe "#write_sized_json" do
    it "writes the bytes of the value" do
      output = CountedWrites.new
      Amber::Schema::CBOR.write_sized_json(output, JSON.parse(%({"a": 1})), 4_u32)
      output.written.to_slice.should eq Bytes[0xa1, 0x61, 0x61, 0x01]
    end

    context "at the boundary: a value of 1 encoded byte, the shortest" do
      it "reaches the response in one write" do
        output = CountedWrites.new
        Amber::Schema::CBOR.write_sized_json(output, JSON::Any.new(1_i64), 1_u32)
        output.writes.should eq 1_u32
        output.written.to_slice.should eq Bytes[0x01]
      end
    end

    context "at the boundary: a value of 1,024 encoded bytes" do
      it "reaches the response in one write" do
        {1_023_u16, 1_024_u16}.each do |size|
          value = text_of_encoded_size(size)
          output = CountedWrites.new
          Amber::Schema::CBOR.write_sized_json(output, value, Amber::Schema::CBOR.encoded_size(value).to_u32)
          output.writes.should eq 1_u32
          output.written.size.should eq size
          Amber::Schema::CBOR::Reader.new(output.written.rewind).read_json.should eq value
        end
      end
    end

    context "just past the boundary: a value of 1,025 encoded bytes" do
      it "is written piece by piece with the same bytes" do
        value = text_of_encoded_size(1_025_u16)
        output = CountedWrites.new
        Amber::Schema::CBOR.write_sized_json(output, value, 1_025_u32)
        output.writes.should_not eq 1_u32
        Amber::Schema::CBOR::Reader.new(output.written.rewind).read_json.should eq value
      end
    end

    context "just past the boundary: a size one byte shorter than the value" do
      it "raises and writes nothing" do
        { {1_i64, 0_u32}, {100_i64, 1_u32} }.each do |number, size|
          output = CountedWrites.new
          expect_raises(IO::Error, "CBOR output passed its sized buffer") do
            Amber::Schema::CBOR.write_sized_json(output, JSON::Any.new(number), size)
          end
          output.writes.should eq 0_u32
        end
      end
    end

    context "at the boundary: a size of 1,024 bytes, the largest that is compared with the value" do
      it "raises and writes nothing when the value has 1,023 or 1,025" do
        { {1_023_u16, "CBOR output did not fill its sized buffer"}, {1_025_u16, "CBOR output passed its sized buffer"} }.each do |value_size, message|
          output = CountedWrites.new
          expect_raises(IO::Error, message) do
            Amber::Schema::CBOR.write_sized_json(output, text_of_encoded_size(value_size), 1_024_u32)
          end
          output.writes.should eq 0_u32
        end
      end
    end

    context "just past the boundary: a size of 1,025 bytes" do
      it "writes the whole value, also one of 1,024 or 1,026" do
        {1_024_u16, 1_026_u16}.each do |value_size|
          value = text_of_encoded_size(value_size)
          output = CountedWrites.new
          Amber::Schema::CBOR.write_sized_json(output, value, 1_025_u32)
          plain = IO::Memory.new
          Amber::Schema::CBOR.write_json(plain, value)
          plain.size.should eq value_size
          output.written.to_slice.should eq plain.to_slice
        end
      end
    end

    context "just past the boundary: a size one byte longer than the value" do
      it "raises and writes nothing" do
        output = CountedWrites.new
        expect_raises(IO::Error, "CBOR output did not fill its sized buffer") do
          Amber::Schema::CBOR.write_sized_json(output, JSON::Any.new(1_i64), 2_u32)
        end
        output.writes.should eq 0_u32
      end
    end
  end
end
