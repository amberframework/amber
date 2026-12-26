require "../../../spec_helper"
require "log/spec"

private def build_multipart_request : HTTP::Request
  headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=fhhRFLCazlkA0dX; charset=UTF-8"}
  multipart_body = ::File.read(::File.expand_path("spec/support/sample/multipart.txt")).gsub("\n", "\r\n")
  # Send Content-Length as a client does; the spool decision reads it.
  headers["Content-Length"] = multipart_body.bytesize.to_s
  HTTP::Request.new("POST", "/", headers, multipart_body)
end

private def restore_limited(request : HTTP::Request, limit : Int64) : HTTP::Request
  limits = Amber::Configuration::ParamsConfig.new
  limits.max_multipart_restore_bytes = limit
  request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
  request
end

private def disposition_request(disposition : String) : HTTP::Request
  headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=field"}
  body = "--field\r\nContent-Disposition: #{disposition}\r\n\r\npayload\r\n--field--\r\n"
  HTTP::Request.new("POST", "/", headers, body)
end

# Expects a 400 for a malformed multipart body, whose text names no detail, and
# returns the detail: the message of the exception logged under the same id.
private def reason_for_refusing(request : HTTP::Request) : String?
  reason = nil
  ::Log.capture("error", :debug) do |logs|
    error = expect_raises(Amber::Exceptions::BadRequest) { request.params.multipart_form_params }
    error.status_code.should eq 400
    id = error.message.to_s[/\AThe multipart body is malformed \(request ID ([0-9a-f]{32})\)\z/, 1]? || fail("unexpected text #{error.message.inspect}")
    logs.check(:warn, "The multipart body is malformed - Request ID: #{id}")
    reason = logs.entry.exception.try(&.message)
  end
  reason
end

module Amber::Router::Parsers
  # RFC 7578 section 4.2 and RFC 9110 section 5.6.4.
  describe Multipart do
    describe ".each_part" do
      it "retains the case and semicolon in a field name" do
        request = disposition_request(%q(Form-Data; NAME="A;B"))
        request.params.multipart_form_params["A;B"]?.should eq "payload"
      ensure
        request.try(&.delete_uploaded_files)
      end

      context "at the boundary: 16 decoded field-name bytes" do
        it "counts the decoded name after a quoted pair and semicolon" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_key_bytes = 16
          request = disposition_request(%q(Form-Data; NaMe="Abcdefghijkl\";xy"))
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          key = %q(Abcdefghijkl";xy)
          key.bytesize.should eq 16
          request.params.multipart_form_params[key]?.should eq "payload"
          request.params.files.should be_empty
        ensure
          request.try(&.delete_uploaded_files)
        end
      end

      context "just past the boundary: 17 decoded field-name bytes" do
        it "reports the exact parameter limit after decoding the same prefix" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_key_bytes = 16
          request = disposition_request(%q(Form-Data; NaMe="Abcdefghijkl\";xyz"))
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          failure = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { request.params.multipart_form_params }
          failure.status_code.should eq 400
          failure.limit_name.should eq "max_key_bytes"
          failure.message.should eq "Request parameters exceed the max_key_bytes limit of 16."
        ensure
          request.try(&.delete_uploaded_files)
        end
      end

      context "at the boundary: a filename selects a file part" do
        it "keeps the payload in the text fields for missing and empty filenames" do
          ["form-data; name=doc", %q(form-data; name=doc; FILENAME="")].each do |value|
            request = disposition_request(value)
            begin
              request.params.multipart_form_params["doc"]?.should eq "payload"
              request.params.files.should be_empty
            ensure
              request.params.delete_uploaded_files
            end
          end
        end

        it "transfers three independent dates and the original bytes to a one-character upload" do
          value = %q(form-data; name=doc; FILENAME=x; Creation-Date="Sun, 06 Nov 1994 08:49:37 GMT"; MODIFICATION-DATE="Sun, 06 Nov 1994 08:49:38 GMT"; Read-Date="Sun, 06 Nov 1994 08:49:39 GMT")
          request = disposition_request(value)
          begin
            request.params.multipart_form_params.should be_empty
            upload = request.params.files["doc"]
            upload.filename.should eq "x"
            upload.creation_time.should eq Time.utc(1994, 11, 6, 8, 49, 37)
            upload.modification_time.should eq Time.utc(1994, 11, 6, 8, 49, 38)
            upload.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
            ::File.read(upload.path).should eq "payload"
          ensure
            request.params.delete_uploaded_files
          end
        end

        it "keeps an uppercase filename parameter out of text fields" do
          request = disposition_request(%q(form-data; name=doc; FILENAME="report.txt"))
          begin
            request.params.multipart_form_params["doc"]?.should be_nil
            upload = request.params.files["doc"]
            upload.filename.should eq "report.txt"
            ::File.read(upload.path).should eq "payload"
          ensure
            request.params.delete_uploaded_files
          end
        end

        it "preserves a quoted semicolon and an escaped quote in the filename" do
          request = disposition_request(%q(form-data; name=doc; filename="a\";b.txt"))
          begin
            upload = request.params.files["doc"]
            upload.filename.should eq %q(a";b.txt)
            ::File.read(upload.path).should eq "payload"
          ensure
            request.params.delete_uploaded_files
          end
        end
      end

      context "at the boundary: a quoted filename fills the part header" do
        it "preserves the decoded filename and the complete payload at 128 bytes" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_part_header_bytes = 128
          prefix = %q(form-data; name=doc; FILENAME="a;\"b)
          envelope = "--field\r\nContent-Disposition: #{prefix}\"\r\n\r\n"
          padding = "x" * (128_u8 - envelope.bytesize.to_u8)
          value = "#{prefix}#{padding}\""
          "--field\r\nContent-Disposition: #{value}\r\n\r\n".bytesize.should eq 128
          request = disposition_request(value)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          upload = request.params.files["doc"]
          upload.filename.should eq "a;\"b#{padding}"
          ::File.read(upload.path).should eq "payload"
          request.params.multipart_form_params.should be_empty
        ensure
          request.try(&.delete_uploaded_files)
        end
      end

      context "just past the boundary: a quoted filename exceeds the part header" do
        it "rejects one extra filename byte at the configured header limit" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_part_header_bytes = 128
          prefix = %q(form-data; name=doc; FILENAME="a;\"b)
          envelope = "--field\r\nContent-Disposition: #{prefix}\"\r\n\r\n"
          padding = "x" * (129_u8 - envelope.bytesize.to_u8)
          value = "#{prefix}#{padding}\""
          "--field\r\nContent-Disposition: #{value}\r\n\r\n".bytesize.should eq 129
          request = disposition_request(value)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          failure = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { request.params.files }
          failure.status_code.should eq 400
          failure.limit_name.should eq "max_part_header_bytes"
          failure.message.should eq "Request parameters exceed the max_part_header_bytes limit of 128."
        ensure
          request.try(&.delete_uploaded_files)
        end
      end

      context "just past the boundary: missing or malformed parameters" do
        it "reports HTTP 400 when the name is missing" do
          request = disposition_request("form-data; filename=a")
          reason_for_refusing(request).should eq "Invalid Content-Disposition: no name field"
        end

        it "reports the exact public refusal for an escaped control byte" do
          ["\x08", "\x1f", "\x7f"].each do |octet|
            request = disposition_request("form-data; name=\"a\\#{octet}\"; filename=z")
            reason_for_refusing(request).should eq "Header content contains invalid character #{octet[0].inspect}"
          end
        end

        it "reports HTTP 400 when a quoted value is incomplete" do
          request = disposition_request(%q(form-data; name="a))
          reason_for_refusing(request).should eq "Invalid Content-Disposition: malformed parameter"
        end
      end

      context "an error the caller's block raises (#2009)" do
        it "raises an ArgumentError from the block as it is, not as a malformed body" do
          request = disposition_request("form-data; name=a")
          error = expect_raises(ArgumentError, "collector failed") do
            Multipart.each_part(request, Amber::Configuration::ParamsConfig.new) do |_part|
              raise ArgumentError.new("collector failed")
            end
          end
          error.should_not be_a(Amber::Exceptions::BadRequest)
        end

        it "still answers a body that ends inside a part with 400" do
          headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=field"}
          request = HTTP::Request.new("POST", "/", headers, "--field\r\nContent-Disposition: form-data; name=a\r\n\r\npay")
          reason_for_refusing(request).should eq "Failed to parse multipart message: EOF reading delimiter"
        end
      end

      context "at the boundary: a size of 18446744073709551615 (UInt64::MAX)" do
        it "reads the declared size" do
          request = disposition_request("form-data; name=a; filename=f; size=#{UInt64::MAX}")
          sizes = [] of UInt64?
          Multipart.each_part(request, Amber::Configuration::ParamsConfig.new) do |part|
            sizes << part.size
            part.body.skip_to_end
          end
          sizes.should eq [UInt64::MAX]
        end
      end

      context "just past the boundary: a size of 18446744073709551616, or outside the grammar" do
        it "answers 400 and logs the header reader's message" do
          {"18446744073709551616", "bogus"}.each do |size|
            request = disposition_request("form-data; name=a; filename=f; size=#{size}")
            reason_for_refusing(request).should eq %(Invalid UInt64: "#{size}")
          end
        end
      end

      it "traces text, a quoted filename and the next field in order with their original headers" do
        first = %q(FORM-DATA; NAME="a;b")
        second = %q(form-data; FILENAME="r\";s.txt"; NAME=doc; size=1)
        third = %q(form-data; name="")
        body = "--field\r\nContent-Disposition: #{first}\r\n\r\nx\r\n" \
               "--field\r\nContent-Disposition: #{second}\r\n\r\ny\r\n" \
               "--field\r\nContent-Disposition: #{third}\r\n\r\nz\r\n--field--\r\n"
        headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=field"}
        request = HTTP::Request.new("POST", "/", headers, body)
        trace = [] of Tuple(String, String?, String, String)
        trace.should be_empty
        Multipart.each_part(request, Amber::Configuration::ParamsConfig.new) do |part|
          trace << {part.name, part.filename, part.body.gets_to_end, part.headers["Content-Disposition"]}
          if part.filename
            part.size.should eq 1_u64
            trace.should eq [{"a;b", nil, "x", first}, {"doc", %q(r";s.txt), "y", second}]
          end
        end
        trace.should eq [{"a;b", nil, "x", first}, {"doc", %q(r";s.txt), "y", second}, {"", nil, "z", third}]
      end

      it "keeps a quoted field below the existing three-field allocation ceiling" do
        expect_allocation_under(9_216_u64, "multipart disposition with a quoted delimiter") do
          request = disposition_request(%q(Form-Data; NAME="A;B"))
          Multipart.parse_parts(request, request.param_budget)
        end
      end

      context "just past the boundary: illegal disposition or malformed attribute" do
        it "rejects a missing header with the exact HTTP 400 error" do
          headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=field"}
          request = HTTP::Request.new("POST", "/", headers, "--field\r\n\r\nx\r\n--field--\r\n")
          reason_for_refusing(request).should eq "Failed to parse form-data: Content-Disposition not found"
        end

        it "rejects other disposition types" do
          request = disposition_request("attachment; name=doc")
          reason_for_refusing(request).should eq "Invalid Content-Disposition: not form-data"
        end

        it "rejects an empty token, broken assignment, dangling escape and text after a quote" do
          ["name=", "name", "name=\"a\\", "name=\"a\"b", "name=a b", "name=x; =value"].each do |attribute|
            request = disposition_request("form-data; #{attribute}")
            reason_for_refusing(request).should eq "Invalid Content-Disposition: malformed parameter"
          end
        end
      end

      context "at the boundary: quoted numeric time zones (RFC 2183 section 2)" do
        it "preserves each upload instant across midnight and half-hour offsets" do
          value = %q(form-data; name=doc; FILENAME=x; Creation-Date="Sun, 06 Nov 1994 00:15:37 +0530"; MODIFICATION-DATE="Sat, 05 Nov 1994 23:30:38 -0330"; Read-Date="Sun, 06 Nov 1994 08:49:39 +0000")
          request = disposition_request(value)
          begin
            request.params.multipart_form_params.should be_empty
            upload = request.params.files["doc"]
            upload.creation_time.should eq Time.utc(1994, 11, 5, 18, 45, 37)
            upload.modification_time.should eq Time.utc(1994, 11, 6, 3, 0, 38)
            upload.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
            ::File.read(upload.path).should eq "payload"
          ensure
            request.params.delete_uploaded_files
          end
        end
      end

      context "just past the boundary: a date with zone offset +2600" do
        it "drops only that date and keeps the other times and the upload bytes" do
          value = %q(form-data; name=doc; filename=x; creation-date="Sun, 06 Nov 1994 08:49:37 +2600"; modification-date="Sun, 06 Nov 1994 08:49:38 +0000"; read-date="Sun, 06 Nov 1994 08:49:39 +0000")
          request = disposition_request(value)
          begin
            request.params.multipart_form_params.should be_empty
            upload = request.params.files["doc"]
            upload.creation_time.should be_nil
            upload.modification_time.should eq Time.utc(1994, 11, 6, 8, 49, 38)
            upload.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
            ::File.read(upload.path).should eq "payload"
          ensure
            request.params.delete_uploaded_files
          end
        end
      end

      context "just past the boundary: a stray character between date and time" do
        it "drops only that date and keeps the other times and the upload bytes" do
          value = %q(form-data; name=doc; filename=x; creation-date="Sun, 06 Nov 1994X08:49:37 GMT"; modification-date="Sun, 06 Nov 1994 08:49:38 +0000"; read-date="Sun, 06 Nov 1994 08:49:39 +0000")
          request = disposition_request(value)
          begin
            request.params.multipart_form_params.should be_empty
            upload = request.params.files["doc"]
            upload.creation_time.should be_nil
            upload.modification_time.should eq Time.utc(1994, 11, 6, 8, 49, 38)
            upload.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
            ::File.read(upload.path).should eq "payload"
          ensure
            request.params.delete_uploaded_files
          end
        end
      end

      context "just past the boundary: one malformed and one missing date" do
        it "drops only the bad date and keeps the other time and the upload bytes" do
          value = %q(form-data; name=doc; filename=x; creation-date="Sun, 06 Nov 1994 25:15:37 +0530"; read-date="Sun, 06 Nov 1994 08:49:39 +0000")
          request = disposition_request(value)
          begin
            request.params.multipart_form_params.should be_empty
            upload = request.params.files["doc"]
            upload.creation_time.should be_nil
            upload.modification_time.should be_nil
            upload.read_time.should eq Time.utc(1994, 11, 6, 8, 49, 39)
            ::File.read(upload.path).should eq "payload"
          ensure
            request.params.delete_uploaded_files
          end
        end
      end
    end
  end

  describe Multipart do
    describe ".parse" do
      it "leaves the request body readable when it is within the restore limit" do
        request = build_multipart_request
        original_body = request.body.as(IO).gets_to_end
        request.body = IO::Memory.new(original_body)

        params, files, body_copy = Multipart.parse(request)

        params["title"].should eq "title field"
        files["picture"].filename.should eq "index.html"
        request.body.as(IO).gets_to_end.should eq original_body
        if body_copy
          ::File.dirname(body_copy.path).should eq Amber::Router::File.upload_directory
          Amber::Router::File.discard(body_copy)
        else
          fail "the body was not copied"
        end
        files.each_value(&.delete_tempfile)
      end

      it "leaves the body drained and copies nothing above max_multipart_restore_bytes" do
        request = restore_limited(build_multipart_request, 16_i64)

        params, files, body_copy = Multipart.parse(request)

        params["title"].should eq "title field"
        body_copy.should be_nil
        request.body.as(IO).gets_to_end.should be_empty
        files.each_value(&.delete_tempfile)
      end

      it "copies nothing when max_multipart_restore_bytes is 0" do
        request = restore_limited(build_multipart_request, 0_i64)

        _params, files, body_copy = Multipart.parse(request)

        body_copy.should be_nil
        files.each_value(&.delete_tempfile)
      end

      it "copies nothing when the request has no Content-Length" do
        request = build_multipart_request
        request.headers.delete("Content-Length")

        _params, files, body_copy = Multipart.parse(request)

        body_copy.should be_nil
        files.each_value(&.delete_tempfile)
      end

      it "parses a body longer than its Content-Length from the copy and the rest of the body" do
        request = build_multipart_request
        full_body = request.body.as(IO).gets_to_end
        request.body = IO::Memory.new(full_body)
        request.headers["Content-Length"] = "10"

        params, files, body_copy = Multipart.parse(request)

        params["title"].should eq "title field"
        files["picture"].filename.should eq "index.html"
        request.body.as(IO).gets_to_end.should be_empty
        if body_copy
          ::File.exists?(body_copy.path).should be_true
          Amber::Router::File.discard(body_copy)
          ::File.exists?(body_copy.path).should be_false
        else
          fail "the first bytes were not copied"
        end
        files.each_value(&.delete_tempfile)
      end

      it "copies nothing for a Content-Length of 0" do
        request = build_multipart_request
        full_body = request.body.as(IO).gets_to_end
        request.body = IO::Memory.new(full_body)
        request.headers["Content-Length"] = "0"

        params, files, body_copy = Multipart.parse(request)

        params["title"].should eq "title field"
        body_copy.should be_nil
        files.each_value(&.delete_tempfile)
      end

      it "copies the body into the private upload directory and deletes the copy on a rejected parse" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_file_bytes = 4_i64
        request = build_multipart_request
        request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
        list_of_copies_before = Dir.glob(::File.join(Amber::Router::File.upload_directory, "amber-multipart-body*"))

        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_file_bytes/) do
          Multipart.parse(request)
        end

        Dir.glob(::File.join(Amber::Router::File.upload_directory, "amber-multipart-body*")).should eq list_of_copies_before
      end
    end

    describe ".parse_with_entries" do
      it "preserves repeated multipart field values in arrival order alongside collapsed params" do
        boundary = "B1563Entries"
        body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n" \
               "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\ncrystal\r\n" \
               "--#{boundary}--\r\n"
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

        collapsed, entries, files, body_copy = Multipart.parse_with_entries(request)
        collapsed["tags[]"].should eq("crystal")
        entries.fetch_all("tags[]").should eq(["ruby", "crystal"])
        files.should be_empty
        Amber::Router::File.discard(body_copy) if body_copy
      end

      context "at the boundary: single field entry" do
        it "returns the single entry in both collapsed params and HTTP::Params" do
          boundary = "B1563Single"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\nalice\r\n--#{boundary}--\r\n"
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

          collapsed, entries, _files, body_copy = Multipart.parse_with_entries(request)
          collapsed["name"].should eq("alice")
          entries.fetch_all("name").should eq(["alice"])
          Amber::Router::File.discard(body_copy) if body_copy
        end
      end

      context "at the boundary: an empty value before another value" do
        it "keeps the empty value in the entries and in the schema data" do
          boundary = "B1563EmptyFirst"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\n\r\n" \
                 "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n" \
                 "--#{boundary}--\r\n"
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

          request.params.fetch_all("tags[]").should eq(["", "ruby"])
          Amber::Schema::Parser::ParserRegistry.parse_request(request)["tags"].as_a.map(&.as_s).should eq(["", "ruby"])
        end
      end

      context "just past the boundary: missing boundary header" do
        it "raises Amber::Exceptions::BadRequest" do
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data"}, "body")
          expect_raises(Amber::Exceptions::BadRequest, "The multipart request has no boundary in its Content-Type.") do
            Multipart.parse_with_entries(request)
          end
        end
      end
    end
  end
end

module Amber::Router
  describe Params do
    describe "#delete_uploaded_files" do
      context "at the boundary: cleanup after one file" do
        it "releases the complete file view" do
          request = build_multipart_request
          files = request.params.files
          files.get_all("picture").size.should eq 1
          request.params.delete_uploaded_files
          files.get_all("picture").should be_empty
        end
      end

      context "just past the boundary: cleanup has already run" do
        it "leaves no stale file on a second call" do
          request = build_multipart_request
          files = request.params.files
          request.params.delete_uploaded_files
          request.params.delete_uploaded_files
          expect_raises(KeyError, %(Missing hash key: "picture")) { files["picture"] }
        end
      end

      it "deletes the uploaded file tempfiles and the body copy" do
        request = build_multipart_request
        upload_path = request.params.files["picture"].path
        body_copy_path = request.body.as(::File).path
        ::File.exists?(upload_path).should be_true
        ::File.exists?(body_copy_path).should be_true

        request.delete_uploaded_files

        ::File.exists?(upload_path).should be_false
        ::File.exists?(body_copy_path).should be_false
        request.params.files.should be_empty
      end

      it "does not parse a request whose params were never read" do
        request = build_multipart_request

        request.delete_uploaded_files

        request.body.as(IO).gets_to_end.should_not be_empty
      end
    end

    describe "#multipart_form_params" do
      it "returns all repeated multipart field values from the cached parse" do
        boundary = "B1563Params"
        body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n" \
               "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\ncrystal\r\n" \
               "--#{boundary}--\r\n"
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

        request.params.multipart_form_params.fetch_all("tags[]").should eq(["ruby", "crystal"])
        request.params.multipart_params["tags[]"].should eq("crystal")
      end

      context "at the boundary: non-multipart request" do
        it "returns an empty HTTP::Params instance" do
          request = HTTP::Request.new("GET", "/?a=1")
          request.params.multipart_form_params.empty?.should be_true
        end
      end

      context "just past the boundary: multipart body exceeding max_params" do
        it "raises ParameterLimitExceeded for max_params" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_params = 1
          boundary = "B1563MaxParams"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n" \
                 "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\ncrystal\r\n" \
                 "--#{boundary}--\r\n"
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)

          error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_params limit of 1.") do
            request.params.multipart_form_params
          end
          error.limit_name.should eq("max_params")
        end

        it "re-raises a remembered body rejection even after _method cached multipart entries" do
          boundary = "B1563Rejected"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"_method\"\r\n\r\nPUT\r\n" \
                 "--#{boundary}\r\nContent-Disposition: form-data; name=\"items[999999999]\"\r\n\r\nx\r\n" \
                 "--#{boundary}--\r\n"
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)
          request.method.should eq("PUT")

          expect_raises(Amber::Schema::RequestParseError, /max_array_index/) do
            Amber::Schema::Parser::ParserRegistry.parse_request(request)
          end

          expect_raises(Amber::Schema::RequestParseError, /max_array_index/) do
            request.params.multipart_form_params
          end
        end
      end
    end

    describe "#fetch_all" do
      it "returns all repeated values for a multipart field" do
        boundary = "B1563FetchAll"
        body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n" \
               "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\ncrystal\r\n" \
               "--#{boundary}--\r\n"
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

        request.params.fetch_all("tags[]").should eq(["ruby", "crystal"])
      end

      context "at the boundary: query param takes precedence over multipart body" do
        it "returns query values when the key is present in the query string" do
          boundary = "B1563Precedence"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"tag\"\r\n\r\nbody\r\n--#{boundary}--\r\n"
          request = HTTP::Request.new("POST", "/?tag=query1&tag=query2", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

          request.params.fetch_all("tag").should eq(["query1", "query2"])
        end
      end

      context "just past the boundary: absent multipart key or rejected cached body" do
        it "returns an empty array for an unknown key" do
          boundary = "B1563Missing"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n--#{boundary}--\r\n"
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

          request.params.fetch_all("absent").should be_empty
        end

        it "re-raises a remembered body rejection instead of serving cached multipart entries" do
          boundary = "B1563FetchRejected"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"_method\"\r\n\r\nPUT\r\n" \
                 "--#{boundary}\r\nContent-Disposition: form-data; name=\"items[999999999]\"\r\n\r\nx\r\n" \
                 "--#{boundary}--\r\n"
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)
          request.method.should eq("PUT")

          expect_raises(Amber::Schema::RequestParseError, /max_array_index/) do
            Amber::Schema::Parser::ParserRegistry.parse_request(request)
          end

          expect_raises(Amber::Schema::RequestParseError, /max_array_index/) do
            request.params.fetch_all("items[999999999]")
          end
        end
      end
    end
  end
end

# A stored file part, then a part with *second_header*, which may be empty.
private def file_then_part_request(second_header : String) : HTTP::Request
  body = "--field\r\nContent-Disposition: form-data; name=doc; filename=a.txt\r\n\r\npayload\r\n" \
         "--field\r\n#{second_header}\r\nvalue\r\n--field--\r\n"
  HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=field"}, body)
end

describe "a refused part after a stored file (RFC 7578 section 4.2)" do
  {
    "without Content-Disposition"             => {"", "Failed to parse form-data: Content-Disposition not found"},
    "without a name"                          => {"Content-Disposition: form-data\r\n", "Invalid Content-Disposition: no name field"},
    "with a size that is not a decimal count" => {"Content-Disposition: form-data; name=note; size=bogus\r\n", %(Invalid UInt64: "bogus")},
  }.each do |description, (second_header, reason)|
    it "answers 400 to a part #{description}, deletes the file and accepts the corrected body" do
      list_of_names_before = Dir.children(Amber::Router::File.upload_directory).sort!
      reason_for_refusing(file_then_part_request(second_header)).should eq reason
      Dir.children(Amber::Router::File.upload_directory).sort!.should eq list_of_names_before

      corrected = file_then_part_request("Content-Disposition: form-data; name=note\r\n")
      corrected.params.multipart_params.should eq({"note" => "value"})
      corrected.params.files["doc"].file.gets_to_end.should eq "payload"
      corrected.delete_uploaded_files
      Dir.children(Amber::Router::File.upload_directory).sort!.should eq list_of_names_before
    end
  end
end
