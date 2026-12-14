require "../../../../spec_helper"

module Amber::Router::Parsers::Multipart
  struct Part
    # Exercises the part scanner separately from the HTTP header reader,
    # which also validates each field before handing it to the part.
    def check_parameters_for_spec(text : String) : Nil
      each_parameter(text) { |_key, _value| }
    end
  end

  describe Part do
    describe ".new" do
      it "reads metadata without advancing the stream" do
        headers = HTTP::Headers{"Content-Disposition" => %q(Form-Data; NAME="a;b"; FILENAME="A\";B"; size=1)}
        body = IO::Memory.new("x")
        part = Part.new(headers, body)
        part.name.should eq "a;b"
        part.filename.should eq %q(A";B)
        part.size.should eq 1_u64
        body.pos.should eq 0
        part.body.gets_to_end.should eq "x"
      end

      context "at the boundary: MIME tokens (RFC 2045 section 5.1)" do
        it "accepts every MIME token punctuation mark and both endpoints of each letter and digit range" do
          token = %q(09AZaz!#$%&'*+-.^_`{|}~)
          headers = HTTP::Headers{"Content-Disposition" => "form-data; name=#{token}"}
          Part.new(headers, IO::Memory.new).name.should eq token
        end
      end

      context "just past the boundary: non-token octets" do
        it "rejects adjacent separators and non-ASCII text outside quotes" do
          ["(", ")", ",", "/", ":", "@", "[", "]", "<", ">", "?", "=", "é"].each do |separator|
            headers = HTTP::Headers{"Content-Disposition" => "form-data; name=a#{separator}b"}
            error = expect_raises(HTTP::FormData::Error) { Part.new(headers, IO::Memory.new) }
            error.message.should eq "Invalid Content-Disposition: malformed parameter"
          end
        end
      end

      it "copies escaped bytes and resumes at the next parameter" do
        disposition = %q(form-data; name="a\é"; FILENAME="\é;z"; size=1)
        headers = HTTP::Headers{"Content-Disposition" => disposition}
        part = Part.new(headers, IO::Memory.new("x"))
        part.name.should eq "aé"
        part.filename.should eq "é;z"
        part.size.should eq 1_u64
        part.body.gets_to_end.should eq "x"
      end

      it "preserves the final byte of a quoted pair at the octet boundary" do
        disposition = "form-data; name=\"x\\\xff\"; filename=next"
        part = Part.new(HTTP::Headers{"Content-Disposition" => disposition}, IO::Memory.new)
        part.name.to_slice.should eq Bytes[120, 255]
        part.filename.should eq "next"
      end

      context "at the boundary: escaped MIME parameter bytes" do
        it "retains accepted octets and resumes with the next parameter" do
          ["\t", " ", "~", "\x80", "\xff"].each do |octet|
            value = "form-data; name=\"a\\#{octet}\"; filename=z"
            part = Part.new(HTTP::Headers{"Content-Disposition" => value}, IO::Memory.new)
            part.name.to_slice.should eq "a#{octet}".to_slice
            part.filename.should eq "z"
          end
        end
      end

      context "just past the boundary: escaped control bytes" do
        it "rejects the byte below HTAB, the byte below space and DEL" do
          ["\x08", "\x1f", "\x7f"].each do |octet|
            headers = HTTP::Headers{"Content-Disposition" => "form-data; name=doc"}
            part = Part.new(headers, IO::Memory.new)
            failure = expect_raises(HTTP::FormData::Error) do
              part.check_parameters_for_spec("name=\"a\\#{octet}\"; filename=z")
            end
            failure.message.should eq "Invalid Content-Disposition: malformed parameter"
          end
        end
      end

      it "keeps missing, empty and one-character filenames distinct" do
        headers = HTTP::Headers{"Content-Disposition" => "form-data; name=doc"}
        Part.new(headers, IO::Memory.new).filename.should be_nil
        headers["Content-Disposition"] = %q(form-data; name=doc; FILENAME="")
        Part.new(headers, IO::Memory.new).filename.should eq ""
        headers["Content-Disposition"] = "form-data; name=doc; FILENAME=x"
        Part.new(headers, IO::Memory.new).filename.should eq "x"
      end

      it "keeps absent and malformed dates unset" do
        ["", "; creation-date=bad; modification-date=bad; read-date=bad"].each do |dates|
          headers = HTTP::Headers{"Content-Disposition" => "form-data; name=doc#{dates}"}
          part = Part.new(headers, IO::Memory.new)
          part.creation_time.should be_nil
          part.modification_time.should be_nil
          part.read_time.should be_nil
        end
      end

      context "at the boundary: absent size and the UInt64 endpoints" do
        it "keeps an omitted size distinct from zero" do
          headers = HTTP::Headers{"Content-Disposition" => "form-data; name=x"}
          Part.new(headers, IO::Memory.new).size.should be_nil
          headers["Content-Disposition"] = "form-data; name=x; size=0"
          Part.new(headers, IO::Memory.new).size.should eq 0_u64
          headers["Content-Disposition"] = "form-data; name=x; size=18446744073709551615"
          Part.new(headers, IO::Memory.new).size.should eq UInt64::MAX
        end
      end

      context "just past the boundary: missing name, invalid bytes or size outside UInt64" do
        it "requires a name even when a filename is present" do
          headers = HTTP::Headers{"Content-Disposition" => "form-data; filename=x"}
          error = expect_raises(HTTP::FormData::Error) { Part.new(headers, IO::Memory.new) }
          error.message.should eq "Invalid Content-Disposition: no name field"
        end

        it "rejects a decimal size below zero or one above the maximum" do
          ["-1", "18446744073709551616"].each do |size|
            headers = HTTP::Headers{"Content-Disposition" => "form-data; name=x; size=#{size}"}
            error = expect_raises(ArgumentError) { Part.new(headers, IO::Memory.new) }
            error.message.should eq %(Invalid UInt64: "#{size}")
          end
        end
      end

      context "just past the boundary: one malformed disposition date (RFC 2183 section 2)" do
        it "leaves only the malformed creation date unset" do
          value = %q(form-data; name=doc; creation-date="bad"; modification-date="Sun, 06 Nov 1994 08:49:38 +0000"; read-date="Sun, 06 Nov 1994 08:49:39 +0000")
          part = Part.new(HTTP::Headers{"Content-Disposition" => value}, IO::Memory.new)
          part.creation_time.should be_nil
          part.modification_time.should eq Time.utc(1994, 11, 6, 8, 49, 38)
          part.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
        end

        it "leaves only the malformed modification date unset" do
          value = %q(form-data; name=doc; creation-date="Sun, 06 Nov 1994 08:49:37 +0000"; modification-date="bad"; read-date="Sun, 06 Nov 1994 08:49:39 +0000")
          part = Part.new(HTTP::Headers{"Content-Disposition" => value}, IO::Memory.new)
          part.creation_time.should eq Time.utc(1994, 11, 6, 8, 49, 37)
          part.modification_time.should be_nil
          part.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
        end

        it "leaves only the malformed read date unset" do
          value = %q(form-data; name=doc; creation-date="Sun, 06 Nov 1994 08:49:37 +0000"; modification-date="Sun, 06 Nov 1994 08:49:38 +0000"; read-date="bad")
          part = Part.new(HTTP::Headers{"Content-Disposition" => value}, IO::Memory.new)
          part.creation_time.should eq Time.utc(1994, 11, 6, 8, 49, 37)
          part.modification_time.should eq Time.utc(1994, 11, 6, 8, 49, 38)
          part.read_time.should be_nil
        end

        it "at the boundary: keeps a date with the largest zone offset, +2559" do
          value = %q(form-data; name=doc; creation-date="Sun, 06 Nov 1994 08:49:37 +2559"; modification-date="Sun, 06 Nov 1994 08:49:38 +0000"; read-date="Sun, 06 Nov 1994 08:49:39 +0000")
          part = Part.new(HTTP::Headers{"Content-Disposition" => value}, IO::Memory.new)
          part.creation_time.should eq Time.utc(1994, 11, 5, 6, 50, 37)
          part.modification_time.should eq Time.utc(1994, 11, 6, 8, 49, 38)
          part.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
        end

        {
          {"the out-of-range zone offset +2600", "Sun, 06 Nov 1994 08:49:37 +2600"},
          {"the out-of-range zone offset -2500", "Sun, 06 Nov 1994 08:49:37 -2500"},
          {"a stray character between date and time", "Sun, 06 Nov 1994X08:49:37 GMT"},
          {"a five-digit year", "Sun, 06 Nov 19940 08:49:37 GMT"},
        }.each do |label, date|
          it "leaves only a date with #{label} unset" do
            value = %(form-data; name=doc; creation-date="#{date}"; modification-date="Sun, 06 Nov 1994 08:49:38 +0000"; read-date="Sun, 06 Nov 1994 08:49:39 +0000")
            part = Part.new(HTTP::Headers{"Content-Disposition" => value}, IO::Memory.new)
            part.creation_time.should be_nil
            part.modification_time.should eq Time.utc(1994, 11, 6, 8, 49, 38)
            part.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
          end
        end

        it "leaves only a date with an out-of-range hour unset" do
          value = %q(form-data; name=doc; creation-date="Sun, 06 Nov 1994 25:15:37 +0530"; modification-date="Sun, 06 Nov 1994 08:49:38 +0000"; read-date="Sun, 06 Nov 1994 08:49:39 +0000")
          part = Part.new(HTTP::Headers{"Content-Disposition" => value}, IO::Memory.new)
          part.creation_time.should be_nil
          part.modification_time.should eq Time.utc(1994, 11, 6, 8, 49, 38)
          part.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
        end
      end
    end
  end
end
