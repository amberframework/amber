require "../../spec_helper"

# Bytes allocated per SMTP reply read by the mailer, against a ceiling.
#
# RFC 5321 section 4.5.3.1.5 sets a reply line at 512 octets but asks a
# client to accept longer ones, and sets no number of lines. The reader,
# `SMTPAdapter#read_response` in `src/amber/mailer/smtp_adapter.cr`, reads
# each line with `IO#gets` bounded by `REPLY_LINE_MAX_BYTES` (4,096 bytes,
# CRLF included) and refuses a reply of more than `REPLY_MAX_LINES` (256)
# lines. It keeps every line of the reply, so a reply at both limits holds
# a mebibyte of text and allocates about 4 MB to read. Every reply here is
# followed by 2 MiB of further replies, so a reader that takes in all it can
# see before it checks a limit, even once, allocates for those bytes too and
# fails its ceiling.
# Each ceiling is the highest value measured over 50 runs on the Mac Studio
# on 2026-12-15, on crystal-alpha 1.22.3 and on Crystal 1.22.1, whichever
# was higher, plus 25 to 40 percent, rounded up to a multiple of 1 KiB
# (docs/decisions/0004-allocation-ceilings-are-measured-plus-a-quarter.md).

# Measured ranges: crystal-alpha 1.22.3 first, Crystal 1.22.1 second.
private SMTP_LINE_LIMIT_CEILING    =    26_624_u64 # 20,731 to 20,898; 20,789 to 20,956
private SMTP_LINE_REFUSED_CEILING  =     8_192_u64 # 5,807 to 6,034; 5,803 to 6,034
private SMTP_LINES_LIMIT_CEILING   = 5_505_024_u64 # 4,202,821 to 4,203,089; 4,202,815 to 4,203,025
private SMTP_LINES_REFUSED_CEILING = 5_505_024_u64 # 4,212,230 to 4,212,681; 4,212,446 to 4,212,671

private LINE_REFUSAL  = "SMTP reply line is longer than 4096 bytes"
private LINES_REFUSAL = "SMTP reply has more than 256 lines"

# The next replies waiting on the connection after the one being read: 2 MiB,
# more than the headroom of the largest ceiling here, so one copy of them
# fails every ceiling.
private NEXT_REPLY = ("250-#{"n" * 1_018}\r\n" * 2_047) + "250 #{"n" * 1_018}\r\n"

# Exposes the production reader to these specs; it is private to delivery.
class Amber::Mailer::SMTPAdapter
  def read_response_for_spec(io : IO, expected_code : UInt16) : String
    read_response(io, expected_code: expected_code)
  end
end

# One reply line of code 250 taking *line_bytesize* bytes, CRLF included;
# *separator* is `-` when more lines follow and a space on the last one.
private def reply_line_of(line_bytesize : UInt16, separator : Char) : String
  "250#{separator}#{"x" * (line_bytesize - "250 \r\n".bytesize)}\r\n"
end

# A reply of *line_count* lines, each *line_bytesize* bytes, CRLF included.
private def reply_of(line_count : UInt16, line_bytesize : UInt16) : String
  reply_line_of(line_bytesize, '-') * (line_count - 1_u16) + reply_line_of(line_bytesize, ' ')
end

# *reply* as it arrives: followed by `NEXT_REPLY`.
private def wire_of(reply : String) : String
  reply + NEXT_REPLY
end

# Reads the first reply on *wire* as the mailer reads a 250 reply from the
# server.
private def read_reply(adapter : Amber::Mailer::SMTPAdapter, wire : String) : String
  adapter.read_response_for_spec(IO::Memory.new(wire), 250_u16)
end

# Reads the first reply on *wire*, expecting `SMTPError` with exactly
# *message*.
private def expect_reply_refusal(adapter : Amber::Mailer::SMTPAdapter, wire : String, message : String) : Nil
  error = expect_raises(Amber::Mailer::SMTPError, message) { read_reply(adapter, wire) }
  error.class.should eq Amber::Mailer::SMTPError
  error.message.should eq message
end

private def line_limit : UInt16
  Amber::Mailer::SMTPAdapter::REPLY_LINE_MAX_BYTES.to_u16
end

private def lines_limit : UInt16
  Amber::Mailer::SMTPAdapter::REPLY_MAX_LINES
end

describe "SMTP reply allocation ceilings" do
  adapter = Amber::Mailer::SMTPAdapter.new

  describe "reply line" do
    context "at the boundary: one line of REPLY_LINE_MAX_BYTES bytes, CRLF included" do
      it "is read within its ceiling" do
        reply = reply_of(1_u16, line_limit)
        reply.bytesize.should eq line_limit
        wire = wire_of(reply)
        read_reply(adapter, wire).should eq reply.chomp + "\n"

        expect_allocation_under(SMTP_LINE_LIMIT_CEILING, "SMTP reply, one #{line_limit}-byte line") do
          read_reply(adapter, wire)
        end
      end
    end

    context "just past the boundary: one byte longer" do
      it "is refused within its ceiling" do
        wire = wire_of(reply_of(1_u16, line_limit + 1))
        expect_reply_refusal(adapter, wire, LINE_REFUSAL)

        expect_allocation_under(SMTP_LINE_REFUSED_CEILING, "SMTP reply, one #{line_limit + 1}-byte line refused") do
          expect_raises(Amber::Mailer::SMTPError, LINE_REFUSAL) { read_reply(adapter, wire) }
        end
      end
    end
  end

  describe "reply lines" do
    context "at the boundary: REPLY_MAX_LINES lines, each REPLY_LINE_MAX_BYTES bytes" do
      it "is read within its ceiling" do
        wire = wire_of(reply_of(lines_limit, line_limit))
        read_reply(adapter, wire).count('\n').should eq lines_limit

        expect_allocation_under(SMTP_LINES_LIMIT_CEILING, "SMTP reply, #{lines_limit} lines of #{line_limit} bytes") do
          read_reply(adapter, wire)
        end
      end
    end

    context "just past the boundary: one line more" do
      it "is refused within its ceiling" do
        wire = wire_of(reply_of(lines_limit + 1_u16, line_limit))
        expect_reply_refusal(adapter, wire, LINES_REFUSAL)

        expect_allocation_under(SMTP_LINES_REFUSED_CEILING, "SMTP reply, #{lines_limit + 1_u16} lines of #{line_limit} bytes refused") do
          expect_raises(Amber::Mailer::SMTPError, LINES_REFUSAL) { read_reply(adapter, wire) }
        end
      end
    end
  end
end
