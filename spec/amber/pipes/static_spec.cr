require "../../spec_helper"
require "../../support/helpers/router_helper"

include RouterHelper

module Amber
  module Pipe
    TEST_PUBLIC_PATH = "spec/support/sample/public"

    # Exposes the temporary field at the same point as the inherited handler.
    private class InspectRange < Static
      def observe(headers : HTTP::Headers, selected : String?, & : ->) : Nil
        with_selected_range(headers, headers["Range"], selected) { yield }
      end
    end

    # An application handler ahead of the static pipe that marks every
    # response private.
    class PrivateResponses
      include HTTP::Handler

      def call(context : HTTP::Server::Context) : Nil
        context.response.headers["Cache-Control"] = "private, no-store"
        call_next(context)
      end
    end

    # Stands in for the controller that answers a path with no static file.
    class DynamicAnswer
      include HTTP::Handler

      def call(context : HTTP::Server::Context) : Nil
        context.response.print "dynamic"
      end
    end

    # A static pipe whose fingerprints are 8 hex characters, so it supplies
    # its own cache policy through the `cache_control` hook.
    class StaticWithShortFingerprints < Static
      protected def cache_control(request_path : String) : String
        if Static.fingerprinted?(request_path, hex_lengths: 8..8)
          IMMUTABLE_CACHE_CONTROL
        else
          "public, max-age=60"
        end
      end
    end

    describe "Cache-Control when none is configured" do
      it "is no-cache for a file with no content hash in its name" do
        static = Static.new PUBLIC_PATH, headers: {} of String => String
        request = HTTP::Request.new("GET", "/index.html")

        response = create_request_and_return_io(static, request)

        response.status_code.should eq 200
        response.headers["Cache-Control"].should eq "no-cache"
      end
    end

    describe ".accepts_gzip?" do
      it "accepts gzip or x-gzip named with a quality above 0" do
        ["gzip", "gzip, deflate, br", "br;q=1, gzip;q=0.001", "x-gzip", "GZIP;Q=1"].each do |value|
          Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => value}).should be_true
        end
      end

      it "refuses gzip named with quality 0 or a quality that is not a number" do
        ["gzip;q=0", "gzip; q=0.0", "gzip;q=0.000, br", "gzip;q=abc", "gzip;q=-1"].each do |value|
          Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => value}).should be_false
        end
      end

      it "lets a gzip entry override the * entry" do
        Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "*, gzip;q=0"}).should be_false
        Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "*;q=0, gzip"}).should be_true
      end

      it "falls back to * when gzip is not named" do
        Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "br, *;q=0.5"}).should be_true
        Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "br, *;q=0"}).should be_false
      end

      it "refuses gzip when the header is missing or names other codings only" do
        Static.accepts_gzip?(HTTP::Headers.new).should be_false
        Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "br, deflate"}).should be_false
      end
    end

    describe ".fingerprinted?" do
      it "accepts 16 to 64 hex digits of either case between a dash and a dot" do
        Static.fingerprinted?("/assets/app-#{"a" * 16}.css").should be_true
        Static.fingerprinted?("/assets/app-#{"A" * 64}.css").should be_true
        Static.fingerprinted?("/assets/app-#{"0123456789abcdef"}.min.css").should be_true
      end

      it "rejects a hex run shorter than 16 or longer than 64" do
        Static.fingerprinted?("/assets/app-#{"a" * 15}.css").should be_false
        Static.fingerprinted?("/assets/app-#{"a" * 65}.css").should be_false
      end

      it "needs at least one character after the dot, in the last segment" do
        Static.fingerprinted?("/assets/app-#{"a" * 16}.").should be_false
        Static.fingerprinted?("/assets-#{"a" * 16}.d/app.css").should be_false
      end

      it "finds a later dash when an earlier one starts no fingerprint" do
        Static.fingerprinted?("/assets/my-app-#{"a" * 16}.css").should be_true
      end

      it "rejects a path that is not valid UTF-8" do
        path = String.new("/app-0123456789abcdef.".to_slice + Bytes[0xFF])
        Static.fingerprinted?(path).should be_false
      end

      it "takes the hex lengths a subclass asks for" do
        Static.fingerprinted?("/a-0123abcd.js", hex_lengths: 8..8).should be_true
        Static.fingerprinted?("/a-0123abcd9.js", hex_lengths: 8..8).should be_false
      end
    end

    describe Static do
      it "renders html" do
        request = HTTP::Request.new("GET", "/index.html")
        static = Static.new PUBLIC_PATH

        response = create_request_and_return_io(static, request)

        response.body.should eq "<head></head><body>Hello World!</body>\n"
      end

      it "returns Not Found when file doesn't exist" do
        request = HTTP::Request.new("GET", "/not_found.html")
        static = Static.new PUBLIC_PATH

        response = create_request_and_return_io(static, request)

        response.body.should eq "404 Not Found\n"
      end

      it "delivers index.html if path ends with /" do
        request = HTTP::Request.new("GET", "/index.html")
        static = Static.new PUBLIC_PATH

        response = create_request_and_return_io(static, request)

        response.body.should eq "<head></head><body>Hello World!</body>\n"
      end

      # Note: This test will fail on older systems that still expect "application/javascript" to be valid content-type, but this is deprecated
      it "serves the correct content type for serve file" do
        %w[png svg css js].each do |ext|
          file = File.expand_path(TEST_PUBLIC_PATH) + "/fake.#{ext}"
          File.write(file, "")
          request = HTTP::Request.new("GET", "/fake.#{ext}")
          static = Static.new PUBLIC_PATH
          response = create_request_and_return_io(static, request)
          response.headers["content-type"].should contain(Amber::Support::MimeTypes.mime_type(ext))
          File.delete(file)
        end
      end

      it "returns Not Found when directory_listing is disabled" do
        request = HTTP::Request.new("GET", "/dist/")
        static_true = Static.new PUBLIC_PATH, directory_listing: true
        static_false = Static.new PUBLIC_PATH # Listing is off by default in Amber

        response_true = create_request_and_return_io(static_true, request)
        response_false = create_request_and_return_io(static_false, request)

        response_true.body.should match(/index.html/)
        response_false.status_code.should eq 404
      end

      it "sets default response headers" do
        request = HTTP::Request.new("GET", "/index.html")
        static = Static.new PUBLIC_PATH

        response = create_request_and_return_io(static, request)

        response.headers["Accept-Ranges"].should eq "bytes"
        response.headers["Cache-Control"].should eq "no-store"
        response.headers["X-Content-Type-Options"].should eq "nosniff"
        response.headers["Vary"].should eq "Accept-Encoding"
      end

      it "applies explicit configured headers to static files" do
        request = HTTP::Request.new("GET", "/index.html")
        static = Static.new PUBLIC_PATH, headers: {
          "Cache-Control" => "private, max-age=60",
          "X-Asset-Test"  => "configured",
        }

        response = create_request_and_return_io(static, request)

        response.headers["Cache-Control"].should eq "private, max-age=60"
        response.headers["X-Asset-Test"].should eq "configured"
      end

      it "uses immutable caching for fingerprinted assets" do
        filename = "app-0123456789abcdef.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        File.write(file, "body {}")

        begin
          request = HTTP::Request.new("GET", "/#{filename}")
          static = Static.new PUBLIC_PATH, headers: {"Cache-Control" => "private"}
          response = create_request_and_return_io(static, request)

          response.headers["Cache-Control"].should eq Static::IMMUTABLE_CACHE_CONTROL
        ensure
          File.delete?(file)
        end
      end

      it "keeps a Cache-Control that an earlier handler set" do
        filename = "app-0123456789abcdef.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        File.write(file, "body {}")

        begin
          {"Cache-Control", "cache-control", "Cache_Control"}.each do |configured_name|
            earlier_handler = PrivateResponses.new
            earlier_handler.next = Static.new PUBLIC_PATH, headers: {configured_name => "public, max-age=60"}

            response = create_request_and_return_io(earlier_handler, HTTP::Request.new("GET", "/#{filename}"))

            response.headers.get("Cache-Control").should eq ["private, no-store"]
            response.headers["X-Content-Type-Options"].should eq "nosniff"
          end
        ensure
          File.delete?(file)
        end
      end

      it "applies a configured Cache-Control spelled in any case or with underscores" do
        static = Static.new PUBLIC_PATH, headers: {"cache_control" => "private, max-age=60"}

        response = create_request_and_return_io(static, HTTP::Request.new("GET", "/index.html"))

        response.headers.get("Cache-Control").should eq ["private, max-age=60"]
      end

      it "attaches no asset headers to a method other than GET or HEAD" do
        filename = "app-0123456789abcdef.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        File.write(file, "body {}")

        begin
          refused = create_request_and_return_io(Static.new(PUBLIC_PATH), HTTP::Request.new("POST", "/#{filename}"))
          refused.status_code.should eq 405
          refused.headers["Cache-Control"]?.should be_nil

          static = Static.new PUBLIC_PATH, fallthrough: true
          static.next = DynamicAnswer.new
          passed_on = create_request_and_return_io(static, HTTP::Request.new("POST", "/#{filename}"))
          passed_on.body.should eq "dynamic"
          passed_on.headers["Cache-Control"]?.should be_nil
          passed_on.headers["X-Content-Type-Options"]?.should be_nil
        ensure
          File.delete?(file)
        end
      end

      it "leaves Cache-Control to the next handler when no file matches" do
        static = StaticWithShortFingerprints.new PUBLIC_PATH, fallthrough: true
        static.next = DynamicAnswer.new

        response = create_request_and_return_io(static, HTTP::Request.new("GET", "/account-0123abcd.css"))

        response.body.should eq "dynamic"
        response.headers["Cache-Control"]?.should be_nil
      end

      it "lets a subclass supply its cache policy through #cache_control" do
        filename = "app-0123abcd.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        File.write(file, "body {}")

        begin
          static = StaticWithShortFingerprints.new PUBLIC_PATH, headers: {"Cache-Control" => "no-store"}

          fingerprinted = create_request_and_return_io(static, HTTP::Request.new("GET", "/#{filename}"))
          fingerprinted.headers["Cache-Control"].should eq Static::IMMUTABLE_CACHE_CONTROL

          plain = create_request_and_return_io(static, HTTP::Request.new("GET", "/index.html"))
          plain.headers["Cache-Control"].should eq "public, max-age=60"
        ensure
          File.delete?(file)
        end
      end

      it "serves portable image, font, manifest, and source-map MIME types" do
        expected_types = {
          "avif"        => "image/avif",
          "cjs"         => "text/javascript; charset=utf-8",
          "json"        => "application/json; charset=utf-8",
          "woff"        => "font/woff",
          "woff2"       => "font/woff2",
          "wasm"        => "application/wasm",
          "webmanifest" => "application/manifest+json; charset=utf-8",
          "map"         => "application/json; charset=utf-8",
        }

        expected_types.each do |extension, expected_type|
          unless {"cjs", "json", "map", "wasm", "webmanifest"}.includes?(extension)
            Amber::Support::MimeTypes.mime_type(extension).should eq expected_type
          end
          file = File.join(File.expand_path(TEST_PUBLIC_PATH), "portable.#{extension}")
          File.write(file, "fixture")

          begin
            request = HTTP::Request.new("GET", "/portable.#{extension}")
            response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
            response.headers["Content-Type"].should eq expected_type
          ensure
            File.delete?(file)
          end
        end
      end

      it "does not attach asset caching headers to a missing file" do
        request = HTTP::Request.new("GET", "/missing-0123456789abcdef.css")
        response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)

        response.status_code.should eq 404
        response.headers["Cache-Control"]?.should be_nil
      end

      it "keeps conditional requests working with immutable headers" do
        filename = "conditional-0123456789abcdef.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        File.write(file, "body { color: black; }")

        begin
          initial = create_request_and_return_io(
            Static.new(PUBLIC_PATH),
            HTTP::Request.new("GET", "/#{filename}")
          )
          headers = HTTP::Headers{"If-None-Match" => initial.headers["Etag"]}
          cached = create_request_and_return_io(
            Static.new(PUBLIC_PATH),
            HTTP::Request.new("GET", "/#{filename}", headers)
          )

          cached.status_code.should eq 304
          cached.headers["Cache-Control"].should eq Static::IMMUTABLE_CACHE_CONTROL
        ensure
          File.delete?(file)
        end
      end

      it "keeps byte ranges working for fingerprinted binary assets" do
        filename = "sample-0123456789abcdef.wasm"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        File.write(file, "0123456789")

        begin
          request = HTTP::Request.new(
            "GET",
            "/#{filename}",
            HTTP::Headers{"Range" => "bytes=2-5"}
          )
          response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)

          response.status_code.should eq 206
          response.body.should eq "2345"
          response.headers["Content-Range"].should eq "bytes 2-5/10"
          response.headers["Cache-Control"].should eq Static::IMMUTABLE_CACHE_CONTROL
        ensure
          File.delete?(file)
        end
      end

      describe "#call" do
        it "serves the selected file through the inherited dispatch" do
          request = HTTP::Request.new("GET", "/index.html")
          response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
          response.status_code.should eq 200
          response.headers["ETag"]?.should_not be_nil
        end

        context "at the boundary: a matching precondition" do
          it "serves the first byte" do
            headers = HTTP::Headers{"If-Match" => "*", "Range" => "bytes=0-0"}
            request = HTTP::Request.new("GET", "/index.html", headers)
            response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
            response.status_code.should eq 206
            response.body.bytesize.should eq 1
            request.headers["Range"].should eq "bytes=0-0"
          end
        end

        context "just past the boundary: a stale precondition" do
          it "refuses the request before applying Range" do
            headers = HTTP::Headers{"If-Match" => %("other"), "Range" => "bytes=0-0"}
            request = HTTP::Request.new("GET", "/index.html", headers)
            response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
            response.status_code.should eq 412
            response.headers["Content-Range"]?.should be_nil
            response.body.should eq ""
          end
        end
      end

      describe "static preconditions and validators" do
        fetch = ->(headers : HTTP::Headers) do
          filename = "rfc-9110-validators.txt"
          file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
          File.write(file, "0123456789")
          begin
            File.touch(file, Time.utc(2026, 1, 1, 12, 0, 0))
            create_request_and_return_io(Static.new(PUBLIC_PATH), HTTP::Request.new("GET", "/#{filename}", headers))
          ensure
            File.delete?(file)
          end
        end

        it "evaluates If-Match before dates and If-None-Match (RFC 9110 sections 13.1.1 and 13.2.2)" do
          entity = fetch.call(HTTP::Headers.new).headers["Etag"]
          ["not-a-tag", entity, %("other")].each do |other|
            refused = fetch.call(HTTP::Headers{"If-Match" => other, "If-None-Match" => "*"})
            refused.status_code.should eq 412
            refused.body.should eq ""
          end
          old = "Thu, 01 Jan 2026 11:59:59 GMT"
          fetch.call(HTTP::Headers{"If-Match" => "*", "If-Unmodified-Since" => old}).status_code.should eq 200
        end

        it "checks unmodified dates at whole seconds and ignores invalid dates (RFC 9110 section 13.1.4)" do
          fetch.call(HTTP::Headers{"If-Unmodified-Since" => "Thu, 01 Jan 2026 12:00:00 GMT"}).status_code.should eq 200
          fetch.call(HTTP::Headers{"If-Unmodified-Since" => "Thu, 01 Jan 2026 11:59:59 GMT"}).status_code.should eq 412
          fetch.call(HTTP::Headers{"If-Unmodified-Since" => "yesterday"}).status_code.should eq 200
        end

        it "compares weak and strong tags by opaque value (RFC 9110 section 13.1.2)" do
          entity = fetch.call(HTTP::Headers.new).headers["Etag"]
          strong = entity.lchop("W/")
          fetch.call(HTTP::Headers{"If-None-Match" => strong}).status_code.should eq 304
          fetch.call(HTTP::Headers{"If-None-Match" => %("other", #{entity})}).status_code.should eq 304
          fetch.call(HTTP::Headers{"If-None-Match" => %("other"), "If-Modified-Since" => "Sun, 11 Jan 2026 12:00:00 GMT"}).status_code.should eq 200
        end

        it "compares If-Modified-Since at the exact second (RFC 9110 section 13.1.3)" do
          ["Thu, 01 Jan 2026 12:00:00 GMT", "Sun, 11 Jan 2026 12:00:00 GMT"].each do |date|
            fetch.call(HTTP::Headers{"If-Modified-Since" => date}).status_code.should eq 304
          end
          ["yesterday", "Thu, 01 Jan 2026 11:59:59 GMT", "Thu, 01 Jan 2026 11:59:58 GMT"].each do |date|
            response = fetch.call(HTTP::Headers{"If-Modified-Since" => date})
            response.status_code.should eq 200
            response.body.should eq "0123456789"
          end
        end

        it "ignores a date when two revisions share one second (RFC 9110 sections 8.8.2.2 and 13.1.5)" do
          filename = "same-second-validator.txt"
          file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
          timestamp = Time.utc(2026, 1, 1, 12, 0, 0)
          begin
            File.write(file, "before")
            File.touch(file, timestamp)
            first = create_request_and_return_io(Static.new(PUBLIC_PATH), HTTP::Request.new("GET", "/#{filename}"))
            first.body.should eq "before"
            File.write(file, "second")
            File.touch(file, timestamp)
            headers = HTTP::Headers{"Range" => "bytes=0-0", "If-Range" => first.headers["Last-Modified"]}
            request = HTTP::Request.new("GET", "/#{filename}", headers)
            whole = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
            whole.status_code.should eq 200
            whole.headers["Content-Range"]?.should be_nil
            whole.body.should eq "second"
            request.headers["Range"].should eq "bytes=0-0"
          ensure
            File.delete?(file)
          end
        end

        it "requires a strong validator for If-Range (RFC 9110 section 13.1.5)" do
          first = fetch.call(HTTP::Headers.new)
          ["Thu, 01 Jan 2026 11:59:59 GMT", "Sun, 11 Jan 2026 12:00:00 GMT", first.headers["Last-Modified"], first.headers["Etag"], %("other"), "bad"].each do |validator|
            whole = fetch.call(HTTP::Headers{"Range" => "bytes=0-0", "If-Range" => validator})
            whole.status_code.should eq 200
            whole.headers["Content-Range"]?.should be_nil
            whole.body.should eq "0123456789"
          end
        end
      end

      it "accepts precompressed copies less than ten milliseconds older (RFC 9110 section 8.4)" do
        filename = "rfc-9110-freshness.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        compressed = "#{file}.gz"
        now = Time.utc(2026, 1, 1, 12, 0, 0)
        begin
          File.write(file, "identity")
          File.write(compressed, "compressed")
          File.touch(file, now)
          [-1, 0, 9, 10].each do |age|
            File.touch(compressed, now - age.milliseconds)
            request = HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Accept-Encoding" => "gzip"})
            response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
            response.status_code.should eq 200
            if age < 10
              response.headers["Content-Encoding"].should eq "gzip"
              response.body.should eq "compressed"
            else
              response.headers["Content-Encoding"]?.should be_nil
              response.body.should eq "identity"
            end
          end
        ensure
          File.delete?(compressed)
          File.delete?(file)
        end
      end

      describe "with several byte ranges" do
        filename = "several-ranges.bin"
        content = "0123456789" * 100

        respond_to_range = ->(range : String) do
          file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
          File.write(file, content)
          begin
            create_request_and_return_io(Static.new(PUBLIC_PATH), HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Range" => range}))
          ensure
            File.delete?(file)
          end
        end

        it "classifies open starts at the file API and UInt64 boundaries" do
          ["9223372036854775807", "9223372036854775808", "18446744073709551615"].each do |offset|
            refused = respond_to_range.call("bytes=#{offset}-")
            refused.status_code.should eq 416
            refused.headers["Content-Range"].should eq "bytes */1000"
          end
          respond_to_range.call("bytes=18446744073709551616-").status_code.should eq 400
        end

        it "serves a positive suffix of an empty representation and rejects only unusable sets" do
          file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
          File.write(file, "")
          begin
            ["-1", "0-0,-1", "-0,-1"].each do |members|
              request = HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Range" => "bytes=#{members}"})
              response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
              response.status_code.should eq 200
              response.headers["Content-Range"]?.should be_nil
              response.body.should eq ""
              request.headers["Range"].should eq "bytes=#{members}"
            end
            ["-0", "0-", "0-0"].each do |member|
              request = HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Range" => "bytes=#{member}"})
              response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
              response.status_code.should eq 416
              response.headers["Content-Range"]?.should eq "bytes */0"
              response.body.should eq ""
            end
          ensure
            File.delete?(file)
          end
        end

        it "counts actual members across empty entries and horizontal whitespace" do
          mixed = respond_to_range.call("bytes=0-0,\t, \t2-2")
          mixed.status_code.should eq 206
          mixed.body.should contain "Content-Range: bytes 0-0/1000"
          mixed.body.should contain "Content-Range: bytes 2-2/1000"
          single = respond_to_range.call("bytes=,0-0,,")
          single.status_code.should eq 206
          single.body.should eq "0"
          empty = respond_to_range.call("bytes=,\t,")
          empty.status_code.should eq 400
          empty.headers["Content-Range"]?.should be_nil
          hundred = Array.new(Static::MAX_RANGES, "0-0").join(',')
          respond_to_range.call("bytes=,#{hundred},").status_code.should eq 206
          respond_to_range.call("bytes=,#{hundred},0-0").status_code.should eq 200
        end

        it "normalizes large closed offsets, ends and suffix lengths without signed overflow" do
          ["9223372036854775807", "9223372036854775808", "18446744073709551615"].each do |edge|
            single = respond_to_range.call("bytes=#{edge}-#{edge},0-0")
            single.status_code.should eq 206
            single.headers["Content-Range"].should eq "bytes 0-0/1000"
            single.body.should eq "0"
            ["0-#{edge}", "-#{edge}"].each do |member|
              full = respond_to_range.call("bytes=#{member}")
              full.status_code.should eq 206
              full.headers["Content-Range"].should eq "bytes 0-999/1000"
              full.body.should eq content
            end
          end
          zero = respond_to_range.call("bytes=-0,0-0")
          zero.status_code.should eq 206
          zero.body.should eq "0"
          respond_to_range.call("bytes=-0").status_code.should eq 416
          above = "18446744073709551616"
          ["#{above}-#{above},0-0", "0-#{above}", "-#{above}"].each do |member|
            respond_to_range.call("bytes=#{member}").status_code.should eq 400
          end
        end

        it "restores both original field lines after normal and exceptional dispatch" do
          static = InspectRange.new(PUBLIC_PATH)
          original = ["bytes=1000-1001", "0-0"]
          headers = HTTP::Headers.new
          headers["Range"] = original.dup
          ["bytes=0-0", nil].each do |selected|
            headers.get?("Range").should eq original
            static.observe(headers, selected) { headers["Range"]?.should eq selected }
            headers.get?("Range").should eq original
            failure = expect_raises(IO::Error) do
              static.observe(headers, selected) do
                headers["Range"]?.should eq selected
                raise IO::Error.new("write interrupted")
              end
            end
            failure.message.should eq "write interrupted"
            headers.get?("Range").should eq original
          end
        end

        {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
          it "ignores Range on static HEAD and restores it after dispatch" do
            file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
            File.write(file, content)
            begin
              static = Static.new(PUBLIC_PATH)
              full = create_request_and_return_io(static, HTTP::Request.new("GET", "/#{filename}"))
              full.status_code.should eq 200
              full.body.should eq content
              handler = HTTP::Handler::HandlerProc.new do |context|
                context.request.headers.get?("Range").should eq ["bytes=0-0"]
                static.call(context)
                context.request.headers.get?("Range").should eq ["bytes=0-0"]
              end
              raw = "HEAD /#{filename} HTTP/1.1\r\nHost: x\r\nRange: bytes=0-0\r\nConnection: close\r\n\r\n"
              output = IO::Memory.new
              Amber::Server::RequestLoop.new(handler).process(IO::Memory.new(raw), output)
              headers, divider, bytes = output.to_s.partition("\r\n\r\n")
              divider.should eq "\r\n\r\n"
              headers.should start_with "HTTP/1.1 200"
              headers.should contain "Content-Length: #{full.headers["Content-Length"]}"
              headers.should contain "Content-Type: #{full.headers["Content-Type"]}"
              headers.should_not contain "Content-Range:"
              bytes.should eq ""
            ensure
              File.delete?(file)
            end
          end
        {% end %}

        it "restores the original header when the file write raises" do
          static = InspectRange.new(PUBLIC_PATH)
          original = "bytes=1000-1001,0-0"
          headers = HTTP::Headers{"Range" => original}
          ["bytes=0-0", nil].each do |selected|
            headers["Range"].should eq original
            failure = expect_raises(IO::Error) do
              static.observe(headers, selected) do
                headers["Range"]?.should eq selected
                raise IO::Error.new("file write failed")
              end
            end
            failure.message.should eq "file write failed"
            headers["Range"].should eq original
          end
        end

        it "restores the original request after selection or deletion" do
          file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
          File.write(file, content)
          begin
            ["bytes=1000-1001,0-0", "items=0-0"].each do |range|
              request = HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Range" => range})
              request.headers["Range"].should eq range
              response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
              if range.starts_with?("bytes=")
                response.status_code.should eq 206
                response.body.should eq "0"
              else
                response.status_code.should eq 200
                response.body.should eq content
              end
              request.headers["Range"].should eq range
            end
          ensure
            File.delete?(file)
          end
        end

        it "serves a satisfiable member and rejects an entirely unsatisfiable set (RFC 9110 section 14.2)" do
          response = respond_to_range.call("bytes=1000-1001,0-0")
          response.status_code.should eq 206
          response.headers["Content-Range"].should eq "bytes 0-0/1000"
          response.body.should eq "0"
          open_ended = respond_to_range.call("bytes=1234-,0-1")
          open_ended.status_code.should eq 206
          open_ended.body.should eq "01"
          refused = respond_to_range.call("bytes=1000-1001,2000-2001")
          refused.status_code.should eq 416
          refused.headers["Content-Range"].should eq "bytes */1000"
          respond_to_range.call("bytes=").status_code.should eq 400
          missing_equals = respond_to_range.call("bytes")
          missing_equals.status_code.should eq 400
          missing_equals.headers["Content-Range"]?.should be_nil
        end

        it "ignores unrecognized units (RFC 9110 section 14.2)" do
          whole = respond_to_range.call("items=1-2")
          whole.status_code.should eq 200
          whole.body.should eq content
        end

        it "sends each of a few ranges, overlapping ones included" do
          {"bytes=0-3,10-13" => 2, "bytes=0-9, 5-14, -4" => 3, "bytes=0-499,500-" => 2}.each do |range, part_count|
            response = respond_to_range.call(range)
            response.status_code.should eq 206
            response.headers["Content-Type"].should start_with "multipart/byterange"
            response.body.scan("Content-Range: bytes ").size.should eq part_count
          end
        end

        it "sends as many ranges as MAX_RANGES, and the whole file for more" do
          Static::MAX_RANGES.should eq 100_u8
          Static::MAX_RANGES.should be_a UInt8
          response = respond_to_range.call("bytes=" + Array.new(Static::MAX_RANGES, "0-0").join(','))
          response.status_code.should eq 206
          response.body.scan("Content-Range: bytes ").size.should eq Static::MAX_RANGES

          response = respond_to_range.call("bytes=" + Array.new(Static::MAX_RANGES + 1, "0-0").join(','))
          response.status_code.should eq 200
          response.body.should eq content
        end

        it "sends the whole file for member counts past UInt8::MAX and still reads every member" do
          [UInt8::MAX.to_u16 + 1_u16, 300_u16].each do |members|
            response = respond_to_range.call("bytes=" + Array.new(members, "0-0").join(','))
            response.status_code.should eq 200
            response.body.should eq content
            respond_to_range.call("bytes=" + Array.new(members, "0-0").join(',') + ",x").status_code.should eq 400
          end
        end

        it "applies MAX_RANGES to an empty file: 0 members answer 400, 100 answer 416, 101 and 300 the empty file" do
          file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
          File.write(file, "")
          begin
            empty_file_response = ->(members : UInt16, tail : String) do
              request = HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Range" => "bytes=" + Array.new(members, "0-0").join(',') + tail})
              create_request_and_return_io(Static.new(PUBLIC_PATH), request)
            end
            no_members = empty_file_response.call(0_u16, ",\t,")
            no_members.status_code.should eq 400
            no_members.headers["Content-Range"]?.should be_nil
            at_limit = empty_file_response.call(Static::MAX_RANGES.to_u16, "")
            at_limit.status_code.should eq 416
            at_limit.headers["Content-Range"]?.should eq "bytes */0"
            [Static::MAX_RANGES.to_u16 + 1_u16, 300_u16].each do |members|
              past_limit = empty_file_response.call(members, "")
              past_limit.status_code.should eq 200
              past_limit.headers["Content-Range"]?.should be_nil
              past_limit.body.should eq ""
              empty_file_response.call(members, ",x").status_code.should eq 400
            end
          ensure
            File.delete?(file)
          end
        end

        it "sends the whole file once for ranges that cover more bytes than it has" do
          {"bytes=0-,0-", "bytes=0-,0-,0-", "bytes=0-999,-1", "bytes=0-9223372036854775807,0-9223372036854775807"}.each do |range|
            response = respond_to_range.call(range)
            response.status_code.should eq 200
            response.body.should eq content
          end
        end

        it "still answers 416 for a range past the end and 400 for one it cannot read" do
          respond_to_range.call("bytes=1000-,1001-").status_code.should eq 416
          respond_to_range.call("bytes=0-,0-,1000-").status_code.should eq 200
          respond_to_range.call("bytes=0-,0-,x").status_code.should eq 400
        end

        it "ignores an unknown unit but refuses malformed byte syntax, however many commas" do
          long = (["0-0"] * (Static::MAX_RANGES + 5)).join(',')
          respond_to_range.call("items=#{long}").status_code.should eq 200
          respond_to_range.call("bytes=#{long},x").status_code.should eq 400
        end

        it "serves one open range from zero without If-Range and restores the request" do
          file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
          File.write(file, content)
          begin
            request = HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Range" => "bytes=0-"})
            request.headers["Range"].should eq "bytes=0-"
            response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)
            response.status_code.should eq 206
            response.headers["Content-Range"].should eq "bytes 0-999/1000"
            response.body.should eq content
            request.headers["Range"].should eq "bytes=0-"
          ensure
            File.delete?(file)
          end
        end
      end

      it "serves precompressed files and varies on content encoding" do
        filename = "compressed-0123456789abcdef.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        gzip_file = "#{file}.gz"
        File.write(file, "body { color: black; }")
        File.write(gzip_file, "precompressed-fixture")

        begin
          request = HTTP::Request.new(
            "GET",
            "/#{filename}",
            HTTP::Headers{"Accept-Encoding" => "gzip"}
          )
          response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)

          response.headers["Content-Encoding"].should eq "gzip"
          response.headers["Vary"].should contain "Accept-Encoding"
          response.headers["Content-Type"].should contain "text/css"
        ensure
          File.delete?(gzip_file)
          File.delete?(file)
        end
      end

      it "serves the precompressed copy the request accepts best: Brotli, then gzip" do
        filename = "both-0123456789abcdef.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        File.write(file, "body { color: black; }")
        File.write("#{file}.gz", "gzip-fixture")
        File.write("#{file}.br", "brotli-fixture")

        begin
          {
            "br, gzip"         => {"br", "brotli-fixture"},
            "gzip, br;q=0.5"   => {"gzip", "gzip-fixture"},
            "br;q=0, gzip"     => {"gzip", "gzip-fixture"},
            "br"               => {"br", "brotli-fixture"},
            "br;q=0, gzip;q=0" => {nil, "body { color: black; }"},
          }.each do |accept_encoding, (coding, body)|
            request = HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Accept-Encoding" => accept_encoding})
            response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)

            response.headers["Content-Encoding"]?.should eq coding
            response.body.should eq body
            response.headers["Content-Type"].should contain "text/css"
          end
        ensure
          File.delete?("#{file}.br")
          File.delete?("#{file}.gz")
          File.delete?(file)
        end
      end

      it "serves the identity file when Accept-Encoding refuses gzip with q=0" do
        filename = "refused-0123456789abcdef.css"
        file = File.join(File.expand_path(TEST_PUBLIC_PATH), filename)
        gzip_file = "#{file}.gz"
        File.write(file, "body { color: black; }")
        File.write(gzip_file, "precompressed-fixture")

        begin
          ["gzip;q=0", "gzip; q=0.000, br", "*, gzip;q=0", "*;q=0", "gzip;q=invalid", "br"].each do |accept_encoding|
            request = HTTP::Request.new(
              "GET",
              "/#{filename}",
              HTTP::Headers{"Accept-Encoding" => accept_encoding}
            )
            response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)

            response.headers["Content-Encoding"]?.should be_nil
            response.body.should eq "body { color: black; }"
            response.headers["Vary"].should contain "Accept-Encoding"
          end

          accepted = create_request_and_return_io(
            Static.new(PUBLIC_PATH),
            HTTP::Request.new("GET", "/#{filename}", HTTP::Headers{"Accept-Encoding" => "br, gzip;q=0.5"})
          )
          accepted.headers["Content-Encoding"].should eq "gzip"
          accepted.body.should eq "precompressed-fixture"
        ensure
          File.delete?(gzip_file)
          File.delete?(file)
        end
      end

      it "does not treat a traversal request as an asset" do
        request = HTTP::Request.new("GET", "/%2e%2e/shard.yml")
        response = create_request_and_return_io(Static.new(PUBLIC_PATH), request)

        response.status_code.should eq 302
        response.headers["Cache-Control"]?.should be_nil
      end

      it "lists the directory when directory_listing is enabled" do
        request = HTTP::Request.new("GET", "/test")
        static_true = Static.new PUBLIC_PATH, directory_listing: true

        response_true = create_request_and_return_io(static_true, request)
        response_true.headers["Location"].should eq "/test/"

        response_true.status_code.should eq 302
      end
    end
  end
end

module Amber
  module Pipe
    describe Static do
      describe ".new" do
        it "sends a configured header under its own name" do
          static = Static.new PUBLIC_PATH, headers: {"X-Served-By" => "amber"}
          response = create_request_and_return_io(static, HTTP::Request.new("GET", "/index.html"))
          response.headers["X-Served-By"].should eq "amber"
        end

        context "at the boundary: a setting key written with `_` for `-`" do
          it "sends the header named with `-`" do
            static = Static.new PUBLIC_PATH, headers: {"x_served_by" => "amber"}
            response = create_request_and_return_io(static, HTTP::Request.new("GET", "/index.html"))
            response.headers["X-Served-By"].should eq "amber"
          end
        end

        context "just past the boundary: the header on the wire" do
          it "never sends the underscored key as a header name (RFC 9110 section 5.1 keeps `_` and `-` apart)" do
            static = Static.new PUBLIC_PATH, headers: {"x_served_by" => "amber"}
            response = create_request_and_return_io(static, HTTP::Request.new("GET", "/index.html"))
            response.headers["x_served_by"]?.should be_nil
            response.headers.has_key?("x_served_by").should_not be_true
          end
        end
      end
    end
  end
end

module Amber
  module Pipe
    # An application handler ahead of the static pipe that marks every
    # response cacheable by shared caches and sets a security header.
    class PublicResponses
      include HTTP::Handler

      def call(context : HTTP::Server::Context) : Nil
        context.response.headers["Cache-Control"] = "public, max-age=3600"
        context.response.headers["X-Frame-Options"] = "DENY"
        call_next(context)
      end
    end

    # Answers 500 for an exception a later handler raises, as HTTP::Server
    # and Amber::Pipe::Error both do, so a spec sees the status a client
    # would get.
    class AnswerRaisedErrorWith500
      include HTTP::Handler

      def call(context : HTTP::Server::Context) : Nil
        call_next(context)
      rescue ArgumentError
        context.response.respond_with_status(:internal_server_error)
      end
    end

    # Sends *path* through a 500-on-error handler, an application handler
    # that marks the response public, and the static pipe.
    def self.static_through_error_pipe(method : String, path : String, fallthrough : Bool = false) : HTTP::Client::Response
      static = Static.new(PUBLIC_PATH, fallthrough: fallthrough)
      static.next = DynamicAnswer.new
      public_responses = PublicResponses.new
      public_responses.next = static
      error = AnswerRaisedErrorWith500.new
      error.next = public_responses
      request = HTTP::Request.new(method, "/")
      # Assigned after `new`, which refuses a bare NUL; an earlier handler
      # that rewrites the path can still put one here.
      request.path = path
      create_request_and_return_io(error, request)
    end

    describe Static do
      describe "#call" do
        context "at the boundary: a path that decodes to a file name" do
          it "serves /app.js" do
            file = File.join(File.expand_path(TEST_PUBLIC_PATH), "app.js")
            File.write(file, "export {}")
            begin
              response = Pipe.static_through_error_pipe("GET", "/app.js")

              response.status_code.should eq 200
              response.body.should eq "export {}"
            ensure
              File.delete?(file)
            end
          end

          it "looks up /app.js%2500 as the file named app.js%00" do
            file = File.join(File.expand_path(TEST_PUBLIC_PATH), "app.js%00")
            File.write(file, "literal")
            begin
              found = Pipe.static_through_error_pipe("GET", "/app.js%2500")
              found.status_code.should eq 200
              found.body.should eq "literal"
            ensure
              File.delete?(file)
            end

            # With no such file, the request goes on to the next handler.
            missing = Pipe.static_through_error_pipe("GET", "/app.js%2500")
            missing.status_code.should eq 200
            missing.body.should eq "dynamic"
          end

          it "serves file names holding two-byte and four-byte UTF-8 characters" do
            public_dir = File.expand_path(TEST_PUBLIC_PATH)
            {"caf\u00E9.txt" => "/caf%C3%A9.txt", "app-\u{1F600}.txt" => "/app-%F0%9F%98%80.txt"}.each do |name, path|
              file = File.join(public_dir, name)
              File.write(file, "unicode")
              begin
                response = Pipe.static_through_error_pipe("GET", path)

                response.status_code.should eq 200
                response.body.should eq "unicode"
              ensure
                File.delete?(file)
              end
            end
          end

          it "accepts U+10FFFF, the largest code point, and looks it up" do
            # No file is made: APFS refuses this name. With no such file the
            # request goes on to the next handler.
            response = Pipe.static_through_error_pipe("GET", "/%F4%8F%BF%BF")

            response.status_code.should eq 200
            response.body.should eq "dynamic"
          end

          it "keeps a malformed escape such as /%zz as written and passes it on" do
            response = Pipe.static_through_error_pipe("GET", "/%zz")

            response.status_code.should eq 200
            response.body.should eq "dynamic"
          end
        end

        context "just past the boundary: a decoded NUL byte" do
          {"/app.js%00", "/%00", "/app.js\0"}.each do |path|
            it "answers 400 with no-store to #{path.inspect}, never 500, and keeps earlier headers" do
              response = Pipe.static_through_error_pipe("GET", path)

              response.status_code.should eq 400
              response.body.should eq "400 Bad Request\n"
              response.headers.get?("Cache-Control").should eq ["no-store"]
              response.headers["X-Frame-Options"].should eq "DENY"
            end
          end

          it "answers 400 to HEAD and does not pass the request on when fallthrough is set" do
            Pipe.static_through_error_pipe("HEAD", "/app.js%00").status_code.should eq 400

            response = Pipe.static_through_error_pipe("GET", "/app.js%00", fallthrough: true)
            response.status_code.should eq 400
            response.body.should_not eq "dynamic"
          end
        end

        context "just past the boundary: a path that is not valid UTF-8 once decoded" do
          {"/%C0%80" => "an overlong NUL", "/%F4%90%80%80" => "a code point past U+10FFFF"}.each do |path, what|
            it "answers 400 with no-store to #{path}, #{what}" do
              response = Pipe.static_through_error_pipe("GET", path)

              response.status_code.should eq 400
              response.headers.get?("Cache-Control").should eq ["no-store"]
            end
          end
        end

        it "leaves a method other than GET or HEAD to the standard handler" do
          Pipe.static_through_error_pipe("POST", "/app.js%00").status_code.should eq 405
          Pipe.static_through_error_pipe("POST", "/app.js%00", fallthrough: true).body.should eq "dynamic"
        end
      end
    end
  end
end

describe "RFC 3986 dot segments in the static pipe" do
  it "confines literal, escaped and embedded dots to the public directory" do
    root = File.tempname("amber-static", "")
    Dir.mkdir(root)
    begin
      public_path = File.join(root, "public")
      Dir.mkdir(public_path)
      File.write(File.join(root, "admin"), "outside-marker")
      File.write(File.join(public_path, "admin"), "inside-marker")
      pipe = Amber::Pipe::Static.new(public_path)
      create_request_and_return_io(pipe, HTTP::Request.new("GET", "/admin")).body.should eq "inside-marker"
      {"/./admin", "/a/../admin", "/%2e/admin", "/%2E%2E/admin", "/.%2e/admin", "/admin/.", "/admin/..",
       "/v1.2/notes", "/..notes", "/../admin"}.each do |path|
        response = create_request_and_return_io(pipe, HTTP::Request.new("GET", path))
        response.body.should_not contain("outside-marker"), path
      end
      create_request_and_return_io(pipe, HTTP::Request.new("GET", "/admin")).body.should eq "inside-marker"
    ensure
      FileUtils.rm_r(root)
    end
  end
end

# Yields an empty public directory that is deleted afterwards.
private def with_public_directory(& : String ->) : Nil
  directory = File.tempname("amber-static", "")
  Dir.mkdir(directory)
  begin
    yield directory
  ensure
    FileUtils.rm_r(directory)
  end
end

private def answer_static(public_directory : String, path : String, headers : HTTP::Headers = HTTP::Headers.new,
                          method : String = "GET", fallthrough : Bool = false) : HTTP::Client::Response
  pipe = Amber::Pipe::Static.new(public_directory, fallthrough: fallthrough, headers: {"Cache-Control" => "public, max-age=60"})
  pipe.next = Amber::Pipe::DynamicAnswer.new
  create_request_and_return_io(pipe, HTTP::Request.new(method, path, headers))
end

# Writes `page.txt` with a gzip copy one minute newer and a Brotli copy two
# minutes newer. The original file's time makes the entity tag.
private def write_page_with_copies(public_directory : String) : Nil
  {"page.txt" => "identity", "page.txt.gz" => "gzip copy", "page.txt.br" => "brotli copy"}.each_with_index do |(name, content), minute|
    file = File.join(public_directory, name)
    File.write(file, content)
    File.touch(file, Time.utc(2026, 1, 1, 12, minute, 0))
  end
end

private LIST_OF_STATIC_CODINGS = {
  "identity" => {nil, "identity"},
  "gzip"     => {"gzip", "gzip copy"},
  "br"       => {"br", "brotli copy"},
}

describe "the methods a static file answers (RFC 9110 section 15.5.6)" do
  {false, true}.each do |fallthrough|
    it "serves the file to GET and HEAD with the same status and fields when fallthrough is #{fallthrough}" do
      with_public_directory do |public_directory|
        write_page_with_copies(public_directory)
        get, head = {"GET", "HEAD"}.map { |method| answer_static(public_directory, "/page.txt", method: method, fallthrough: fallthrough) }
        head.status_code.should eq 200
        head.headers.should eq get.headers
        get.status_code.should eq 200
        get.headers["Content-Length"].should eq "8"
        get.headers["Content-Type"].should eq "text/plain; charset=utf-8"
        get.headers["Allow"]?.should be_nil
        get.body.should eq "identity"
      end
    end
  end

  it "refuses POST with 405 and Allow: GET, HEAD by default" do
    with_public_directory do |public_directory|
      write_page_with_copies(public_directory)
      pipe = Amber::Pipe::Static.new(public_directory)
      pipe.next = Amber::Pipe::DynamicAnswer.new
      response = create_request_and_return_io(pipe, HTTP::Request.new("POST", "/page.txt"))
      response.status_code.should eq 405
      response.headers.get?("Allow").should eq ["GET, HEAD"]
      response.body.should eq ""
    end
  end

  it "passes POST to the next handler when fallthrough is true" do
    with_public_directory do |public_directory|
      write_page_with_copies(public_directory)
      response = answer_static(public_directory, "/page.txt", method: "POST", fallthrough: true)
      response.status_code.should eq 200
      response.headers["Allow"]?.should be_nil
      response.body.should eq "dynamic"
    end
  end
end

describe "the entity tag of a static file and its compressed copies (RFC 9110 sections 8.8.3 and 13.1.2)" do
  file_tag = %(W/"1767268800")
  tag_one_second_later = %(W/"1767268801")

  LIST_OF_STATIC_CODINGS.each do |accept_encoding, (coding, body)|
    context "with Accept-Encoding: #{accept_encoding}" do
      {
        "the file without If-None-Match"      => {nil, 200},
        "304 for If-None-Match: *"            => {"*", 304},
        "304 for the tag"                     => {file_tag, 304},
        "the file for a tag one second later" => {tag_one_second_later, 200},
      }.each do |outcome, (if_none_match, status_code)|
        it "sends #{outcome}, with the weak tag of the original file" do
          with_public_directory do |public_directory|
            write_page_with_copies(public_directory)
            headers = HTTP::Headers{"Accept-Encoding" => accept_encoding}
            headers["If-None-Match"] = if_none_match if if_none_match
            response = answer_static(public_directory, "/page.txt", headers)
            response.status_code.should eq status_code
            response.headers.get?("ETag").should eq [file_tag]
            response.headers.get?("Cache-Control").should eq ["public, max-age=60"]
            response.headers["Content-Encoding"]?.should eq(status_code == 200 ? coding : nil)
            response.body.should eq(status_code == 200 ? body : "")
          end
        end
      end
    end
  end
end

describe "the media type of a static file (RFC 9110 section 8.3)" do
  list_of_media_types = {
    ".avif"        => "image/avif",
    ".cjs"         => "text/javascript; charset=utf-8",
    ".csv"         => "text/csv; charset=utf-8",
    ".css"         => "text/css; charset=utf-8",
    ".eot"         => "application/vnd.ms-fontobject",
    ".gif"         => "image/gif",
    ".htm"         => "text/html; charset=utf-8",
    ".html"        => "text/html; charset=utf-8",
    ".ico"         => "image/x-icon",
    ".jpeg"        => "image/jpeg",
    ".jpg"         => "image/jpeg",
    ".js"          => "text/javascript; charset=utf-8",
    ".json"        => "application/json; charset=utf-8",
    ".map"         => "application/json; charset=utf-8",
    ".mjs"         => "text/javascript; charset=utf-8",
    ".mp3"         => "audio/mpeg",
    ".mp4"         => "video/mp4",
    ".ogg"         => "audio/ogg",
    ".otf"         => "font/otf",
    ".pdf"         => "application/pdf",
    ".png"         => "image/png",
    ".svg"         => "image/svg+xml",
    ".ttf"         => "font/ttf",
    ".txt"         => "text/plain; charset=utf-8",
    ".wasm"        => "application/wasm",
    ".wav"         => "audio/wav",
    ".webm"        => "video/webm",
    ".webmanifest" => "application/manifest+json; charset=utf-8",
    ".webp"        => "image/webp",
    ".woff"        => "font/woff",
    ".woff2"       => "font/woff2",
    ".xml"         => "application/xml; charset=utf-8",
    ".zip"         => "application/zip",
  }

  it "covers every extension the pipe registers" do
    list_of_media_types.keys.should eq Amber::Pipe::Static::MIME_TYPES.keys
  end

  list_of_media_types.each do |extension, media_type|
    it "serves #{extension} as #{media_type} with nosniff" do
      with_public_directory do |public_directory|
        File.write(File.join(public_directory, "sample#{extension}"), "fixture")
        response = answer_static(public_directory, "/sample#{extension}")
        response.status_code.should eq 200
        response.headers.get?("Content-Type").should eq [media_type]
        response.headers.get?("X-Content-Type-Options").should eq ["nosniff"]
      end
    end
  end

  it "serves an extension it does not know as application/octet-stream with nosniff" do
    with_public_directory do |public_directory|
      File.write(File.join(public_directory, "sample.amber-unknown"), "fixture")
      response = answer_static(public_directory, "/sample.amber-unknown")
      response.status_code.should eq 200
      response.headers.get?("Content-Type").should eq ["application/octet-stream"]
      response.headers.get?("X-Content-Type-Options").should eq ["nosniff"]
      response.body.should eq "fixture"
    end
  end

  it "answers 404 for a missing file, or leaves it to the next handler without nosniff" do
    with_public_directory do |public_directory|
      pipe = Amber::Pipe::Static.new(public_directory)
      missing = create_request_and_return_io(pipe, HTTP::Request.new("GET", "/sample.amber-unknown"))
      missing.status_code.should eq 404
      missing.headers["X-Content-Type-Options"]?.should be_nil

      passed_on = answer_static(public_directory, "/sample.amber-unknown")
      passed_on.body.should eq "dynamic"
      passed_on.headers["X-Content-Type-Options"]?.should be_nil
    end
  end
end

# Sets `Vary` before the static pipe runs, as an earlier pipe does.
private class EarlierVary
  include HTTP::Handler

  def initialize(@vary : String)
  end

  def call(context : HTTP::Server::Context) : Nil
    context.response.headers["Vary"] = @vary
    call_next(context)
  end
end

describe "Vary on a static file (RFC 9110 section 12.5.5)" do
  LIST_OF_STATIC_CODINGS.each do |accept_encoding, (coding, body)|
    {
      nil                       => ["accept-encoding"],
      "Origin"                  => ["origin", "accept-encoding"],
      "Origin, aCCept-enCODing" => ["origin", "accept-encoding"],
    }.each do |earlier_vary, list_of_names|
      it "names Accept-Encoding once for #{accept_encoding} after #{earlier_vary || "no earlier Vary"}" do
        with_public_directory do |public_directory|
          write_page_with_copies(public_directory)
          pipe = Amber::Pipe::Static.new(public_directory)
          first_handler = pipe
          if earlier_vary
            first_handler = EarlierVary.new(earlier_vary)
            first_handler.next = pipe
          end
          request = HTTP::Request.new("GET", "/page.txt", HTTP::Headers{"Accept-Encoding" => accept_encoding})
          response = create_request_and_return_io(first_handler, request)
          response.headers["Content-Encoding"]?.should eq coding
          response.body.should eq body
          response.headers.get("Vary").flat_map(&.split(',')).map(&.strip.downcase).should eq list_of_names
        end
      end
    end
  end
end
