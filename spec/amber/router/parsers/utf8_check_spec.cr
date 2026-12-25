require "../../../spec_helper"

# The first and the last character of each length, and those beside the
# surrogates.
private LIST_OF_CHARACTERS = {
  "a plain character"          => "a",
  "a NUL"                      => "\0",
  "the last of one byte"       => "\u007F",
  "the first of two bytes"     => "\u0080",
  "the last of two bytes"      => "\u07FF",
  "the first of three bytes"   => "\u0800",
  "the last before E1"         => "\u0FFF",
  "the last before surrogates" => "\uD7FF",
  "the first after surrogates" => "\uE000",
  "the last of three bytes"    => "\uFFFF",
  "the first of four bytes"    => "\u{10000}",
  "the last before F1"         => "\u{3FFFF}",
  "the last before F4"         => "\u{FFFFF}",
  "the last code point"        => "\u{10FFFF}",
}

# One step outside the ranges of RFC 3629 section 4.
private LIST_OF_BROKEN_BYTES = {
  "a continuation byte alone"       => Bytes[0x80],
  "the highest continuation byte"   => Bytes[0xBF],
  "an overlong lead of two bytes"   => Bytes[0xC1, 0xBF],
  "two bytes, then a low byte"      => Bytes[0xC2, 0x7F],
  "two bytes, then a high byte"     => Bytes[0xC2, 0xC0],
  "an overlong form of three bytes" => Bytes[0xE0, 0x9F, 0xBF],
  "a low third byte"                => Bytes[0xE1, 0x80, 0x7F],
  "the first surrogate"             => Bytes[0xED, 0xA0, 0x80],
  "an overlong form of four bytes"  => Bytes[0xF0, 0x8F, 0xBF, 0xBF],
  "a high fourth byte"              => Bytes[0xF1, 0x80, 0x80, 0xC0],
  "a code point past the last"      => Bytes[0xF4, 0x90, 0x80, 0x80],
  "a lead byte past the last"       => Bytes[0xF5, 0x80, 0x80, 0x80],
  "the highest byte"                => Bytes[0xFF],
}

private def check_after(*list_of_reads : Bytes) : Amber::Router::Parsers::UTF8Check
  check = Amber::Router::Parsers::UTF8Check.new
  list_of_reads.each { |bytes| check.feed(bytes) }
  check
end

describe Amber::Router::Parsers::UTF8Check do
  it "takes a stream without bytes as valid" do
    Amber::Router::Parsers::UTF8Check.new.valid?.should be_true
    check_after(Bytes.empty).valid?.should be_true
  end

  LIST_OF_CHARACTERS.each do |description, character|
    it "accepts #{description}, wherever a read cuts it, and is not valid while a byte is missing" do
      bytes = "#{character}#{character}".to_slice
      (0..bytes.size).each do |length|
        check = check_after(bytes[0, length])
        check.broken?.should be_false
        check.valid?.should eq(length % character.bytesize == 0)
        check.feed(bytes[length..])
        check.valid?.should be_true
      end
    end
  end

  LIST_OF_BROKEN_BYTES.each do |description, bytes|
    it "refuses #{description}, wherever a read cuts it, and stays broken" do
      (0..bytes.size).each do |length|
        check = check_after(bytes[0, length], bytes[length..])
        check.broken?.should be_true
        check.feed("a".to_slice)
        check.valid?.should be_false
      end
    end
  end

  it "gives the answer of the standard library for every pair of bytes, alone and inside a character of four bytes" do
    (0x00..0xFF).each do |first|
      (0x00..0xFF).each do |second|
        {Bytes[first, second], Bytes[first, second, 0x80, 0x80], Bytes[0xF1, first, second, 0x80]}.each do |bytes|
          if check_after(bytes).valid? != Unicode.valid?(bytes)
            fail "differs from Unicode.valid? for #{bytes.inspect}"
          end
        end
      end
    end
  end
end
