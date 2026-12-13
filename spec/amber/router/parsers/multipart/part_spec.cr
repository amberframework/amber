require "../../../../spec_helper"

module Amber::Router::Parsers::Multipart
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

      context "at the boundary: unquoted tokens (RFC 9110 section 5.6.2)" do
        it "accepts every tchar punctuation mark and both endpoints of each letter and digit range" do
          token = %q(09AZaz!#$%&'*+-.^_`|~)
          headers = HTTP::Headers{"Content-Disposition" => "form-data; name=#{token}"}
          Part.new(headers, IO::Memory.new).name.should eq token
        end
      end

      context "just past the boundary: non-token octets" do
        it "rejects adjacent separators and non-ASCII text outside quotes" do
          ["(", ")", ",", "/", ":", "@", "[", "]", "{", "}", "é"].each do |separator|
            headers = HTTP::Headers{"Content-Disposition" => "form-data; name=a#{separator}b"}
            error = expect_raises(HTTP::FormData::Error) { Part.new(headers, IO::Memory.new) }
            error.message.should eq "Invalid Content-Disposition: malformed parameter"
          end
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
    end
  end
end
