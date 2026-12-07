require "../../spec_helper"

# Decodes quoted-printable the way a mail client does (RFC 2045, 6.7), so a
# spec can check that what was encoded reads back as the original text.
private def decode_quoted_printable(encoded : String) : String
  without_soft_breaks = encoded.gsub("=\r\n", "")
  bytes = without_soft_breaks.to_slice
  io = IO::Memory.new
  position = 0
  while position < bytes.size
    byte = bytes[position]
    if byte == 0x3D_u8
      io.write_byte(without_soft_breaks.byte_slice(position + 1, 2).to_u8(16))
      position += 3
    else
      io.write_byte(byte)
      position += 1
    end
  end
  io.to_s
end

describe Amber::Mailer::QuotedPrintable do
  it "writes an equals sign as =3D" do
    encoded = Amber::Mailer::QuotedPrintable.encode("https://example.com/reset?token=4142&id=20")

    encoded.should eq("https://example.com/reset?token=3D4142&id=3D20")
  end

  it "writes bytes outside printable ASCII as hexadecimal" do
    Amber::Mailer::QuotedPrintable.encode("café").should eq("caf=C3=A9")
    Amber::Mailer::QuotedPrintable.encode("a\u0000b").should eq("a=00b")
  end

  it "writes every line break as CRLF" do
    Amber::Mailer::QuotedPrintable.encode("one\ntwo\rthree\r\nfour").should eq("one\r\ntwo\r\nthree\r\nfour")
  end

  it "writes a space or tab at the end of a line as hexadecimal" do
    Amber::Mailer::QuotedPrintable.encode("ends with space \nends with tab\t").should eq("ends with space=20\r\nends with tab=09")
  end

  it "keeps every encoded line within 76 characters" do
    text = ("word=é " * 40) + "\n" + ("x" * 200) + "\n" + ("y" * 76) + "\n" + ("z" * 75)

    encoded = Amber::Mailer::QuotedPrintable.encode(text)

    encoded.split("\r\n").each { |line| line.size.should be <= 76 }
    decode_quoted_printable(encoded).should eq(text.gsub("\n", "\r\n"))
  end

  it "reads back as the original text" do
    text = "Reset: https://example.com/r?token=abc=def&x=1\r\n.leading dot\r\n\tTabs\t and  spaces \r\nUnicode \u{1F600} done"

    decode_quoted_printable(Amber::Mailer::QuotedPrintable.encode(text)).should eq(text)
  end
end
