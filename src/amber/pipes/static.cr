module Amber
  module Pipe
    # Serves static files from the given public directory.
    #
    # Amber keeps directory listings disabled, applies the configured static
    # response headers, and gives content-addressed files an immutable cache
    # policy. A content-addressed filename ends in a SHA-256 fragment, for
    # example `app-0123456789abcdef.css`.
    #
    # An application with its own cache policy, for example a fingerprint
    # scheme other than Amber's, overrides `#cache_control` in a subclass. The
    # hook runs only for a file this pipe serves. A `Cache-Control` that an
    # earlier handler already set on the response is kept as it is.
    #
    # A GET or HEAD whose percent-decoded path holds a NUL byte or is not
    # valid UTF-8 cannot name a file. It gets 400 with `Cache-Control:
    # no-store`, in place of any policy set earlier, and goes no further.
    #
    # ```
    # class AppStatic < Amber::Pipe::Static
    #   protected def cache_control(request_path : String) : String
    #     return IMMUTABLE_CACHE_CONTROL if Static.fingerprinted?(request_path, hex_lengths: 8..8)
    #     super
    #   end
    # end
    # ```
    class Static < HTTP::StaticFileHandler
      # How many hex digits a content-addressed filename carries after its dash.
      FINGERPRINT_HEX_LENGTHS = 16..64

      IMMUTABLE_CACHE_CONTROL  = "public, max-age=31536000, immutable"
      REVALIDATE_CACHE_CONTROL = "no-cache"
      # Sent with the 400 for a request path that cannot name a file.
      NO_STORE_CACHE_CONTROL = "no-store"

      # MIME registrations Crystal cannot consistently discover from the host
      # operating system. Keeping them here makes static responses portable
      # across macOS, Linux, and Windows.
      MIME_TYPES = {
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

      @public_dir : Path
      @headers : HTTP::Headers
      @configured_cache_control : String?

      # Sets the default behavior for static file serving to _NOT_ list the
      # directory contents. Headers from `Amber.settings.static.headers` are
      # used unless an explicit hash is supplied.
      def initialize(
        public_dir : String,
        fallthrough = false,
        directory_listing = false,
        headers : Hash(String, String)? = nil,
      )
        @public_dir = Path.new(public_dir).expand
        @headers = HTTP::Headers.new
        # A setting key may be written with `_` for `-` (`cache_control`, as
        # YAML keys and env overrides often are); it names the header with
        # `-`. Header names themselves keep `_` and `-` apart (RFC 9110
        # section 5.1), so the key is turned into the header name here.
        (headers || Amber.settings.static.headers).each do |name, value|
          @headers[name.tr("_", "-")] = value
        end
        # `#cache_control` applies the configured Cache-Control, matched in
        # any letter case.
        @configured_cache_control = @headers["Cache-Control"]?
        @headers.delete("Cache-Control")

        register_portable_mime_types
        super(public_dir, fallthrough: !!fallthrough, directory_listing: !!directory_listing)
      end

      # Serves the file the request path names. A GET or HEAD whose decoded
      # path cannot name a file gets 400 here and goes no further.
      def call(context : HTTP::Server::Context) : Nil
        # HTTP::StaticFileHandler serves files to GET and HEAD only; any other
        # method gets 405 or goes to the next handler without asset headers.
        if serves_method?(context.request.method)
          # `URI.decode` keeps a malformed escape such as `%zz` as written;
          # it does not raise.
          decoded_path = URI.decode(context.request.path)
          unless names_a_file?(decoded_path)
            refuse_unreadable_path(context)
            return
          end
          apply_asset_headers(context) if static_file?(decoded_path)
        end
        super
      end

      # Returns `true` when *decoded_path* can name a file: it is valid UTF-8
      # and holds no NUL byte. No file system accepts a NUL in a file name,
      # and Crystal's `File` and `Path` raise `ArgumentError` on one.
      private def names_a_file?(decoded_path : String) : Bool
        decoded_path.valid_encoding? && !decoded_path.includes?('\0')
      end

      # Answers 400 for a path that cannot name a file. The answer depends
      # only on the request, so no cache keeps it, whatever policy an earlier
      # handler set. Headers that earlier handlers set otherwise stay.
      private def refuse_unreadable_path(context : HTTP::Server::Context) : Nil
        response = context.response
        response.status = :bad_request
        response.headers["Cache-Control"] = NO_STORE_CACHE_CONTROL
        response.content_type = "text/plain"
        response.print "400 Bad Request\n"
      end

      private def apply_asset_headers(context : HTTP::Server::Context) : Nil
        policy_chosen_by_application = context.response.headers.has_key?("Cache-Control")
        @headers.each do |name, values|
          context.response.headers[name] = values
        end

        # A Cache-Control that an earlier handler set is the application's
        # decision and stays as it is.
        unless policy_chosen_by_application
          context.response.headers["Cache-Control"] = cache_control(context.request.path)
        end
        context.response.headers["X-Content-Type-Options"] ||= "nosniff"
        add_vary_accept_encoding(context.response.headers)
      end

      private def serves_method?(method : String) : Bool
        method == "GET" || method == "HEAD"
      end

      # *decoded_path* is the percent-decoded request path, already checked
      # by `#names_a_file?`.
      private def static_file?(decoded_path : String) : Bool
        path = Path.posix(decoded_path)
        expanded_path = path.expand("/")
        return false unless path == expanded_path

        File.file?(@public_dir.join(expanded_path.to_kind(Path::Kind.native)))
      end

      # Returns the `Cache-Control` value for a static file at *request_path*.
      #
      # A content-addressed filename (see `.fingerprinted?`) is cached as
      # immutable; any other file gets the configured static `Cache-Control`,
      # or `no-cache`. Override it in a subclass to apply another policy.
      protected def cache_control(request_path : String) : String
        if Static.fingerprinted?(request_path)
          IMMUTABLE_CACHE_CONTROL
        else
          @configured_cache_control || REVALIDATE_CACHE_CONTROL
        end
      end

      # Returns `true` when the last segment of *path* holds a dash, then a run
      # of hex digits (either case) whose length is in *hex_lengths*, then a
      # dot with at least one character after it, as in
      # `app-0123456789abcdef.css` or `app-0123456789abcdef.min.css`.
      #
      # ```
      # Amber::Pipe::Static.fingerprinted?("/assets/app-0123456789abcdef.css") # => true
      # Amber::Pipe::Static.fingerprinted?("/assets/app.css")                  # => false
      # Amber::Pipe::Static.fingerprinted?("/a/app-0123abcd.js", 8..8)         # => true
      # ```
      def self.fingerprinted?(path : String, hex_lengths : Range(Int32, Int32) = FINGERPRINT_HEX_LENGTHS) : Bool
        # A name that is not valid UTF-8 is never content-addressed output.
        return false unless path.valid_encoding?

        file_name = path.rpartition('/').last
        size = file_name.bytesize
        offset = 0
        while dash = file_name.byte_index('-', offset)
          hex_end = dash + 1
          while hex_end < size && file_name.byte_at(hex_end).unsafe_chr.hex?
            hex_end += 1
          end
          # The digits must run straight into a dot that has a character after it.
          if hex_lengths.includes?(hex_end - dash - 1) && hex_end + 1 < size && file_name.byte_at(hex_end) == '.'.ord
            return true
          end
          offset = dash + 1
        end
        false
      end

      # Returns `true` when the `Accept-Encoding` header in *headers* accepts
      # gzip. The entry for `gzip` or `x-gzip` decides when there is one;
      # otherwise `*` decides; with neither, gzip is not accepted. An entry
      # accepts when its quality (`q`) is above 0, and a quality that is not a
      # number counts as 0.
      #
      # ```
      # Amber::Pipe::Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "gzip, br"})        # => true
      # Amber::Pipe::Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "gzip;q=0, br"})    # => false
      # Amber::Pipe::Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "br, *;q=0.5"})     # => true
      # Amber::Pipe::Static.accepts_gzip?(HTTP::Headers{"Accept-Encoding" => "*, gzip;q=0.000"}) # => false
      # ```
      def self.accepts_gzip?(headers : HTTP::Headers) : Bool
        headers.has_key?("Accept-Encoding") && ContentCoding.quality(headers, "gzip") > 0.0
      end

      # The precompressed copies `Static` looks for beside a file, in its
      # order of preference: Brotli, then gzip.
      PRECOMPRESSED_EXTENSIONS = {"br" => ".br", "gzip" => ".gz"}

      # Serves the precompressed copy the request accepts best: `file.br`
      # (Brotli) or `file.gz` (gzip), when it exists and is no older than
      # the file, with q-values honored (RFC 9110, section 12.5.3), so
      # `gzip;q=0` never gets gzip. HTTP::StaticFileHandler serves only
      # `.gz`, whenever `Accept-Encoding` contains the word `gzip`.
      private def serve_file_compressed(context : HTTP::Server::Context, file_info, file_path : Path, last_modified : Time)
        coding = ContentCoding.choose(context.request.headers, PRECOMPRESSED_EXTENSIONS.keys)
        if coding
          # The chosen coding first, then any other acceptable one.
          list_of_codings = [coding] + PRECOMPRESSED_EXTENSIONS.keys.reject(coding).select do |other|
            ContentCoding.quality(context.request.headers, other) > 0.0
          end
          list_of_codings.each do |candidate|
            compressed_path = Path["#{file_path}#{PRECOMPRESSED_EXTENSIONS[candidate]}"]
            compressed_info = File.info?(compressed_path)
            next unless compressed_info && last_modified - compressed_info.modification_time < TIME_DRIFT

            context.response.headers["Content-Encoding"] = candidate
            return serve_file(context, compressed_info, compressed_path, file_path, last_modified)
          end
        end
        serve_file(context, file_info, file_path, file_path, last_modified)
      end

      # Evaluates preconditions in RFC 9110 section 13.2.2 order before
      # opening a representation. The inherited handler emits a weak ETag.
      # collar: none, HTTP::StaticFileHandler dispatches this override from #call. static_spec.cr exercises the inherited path.
      private def serve_file_with_cache(context : HTTP::Server::Context, file_info : ::File::Info, file_path : Path) : Nil
        modified = file_info.modification_time
        response = context.response
        add_cache_headers(response.headers, modified)
        tag = response.headers["ETag"]
        if precondition_failed?(context.request, tag, modified)
          response.status = :precondition_failed
        elsif not_modified?(context.request, tag, modified)
          response.status = :not_modified
        else
          serve_file_compressed(context, file_info, file_path, modified)
        end
      end

      # collar: none, Called by the inherited file dispatch. The If-Match and date cases in static_spec.cr drive both outcomes through #call.
      private def precondition_failed?(request : HTTP::Request, tag : String, modified : Time) : Bool
        if tags = request.if_match
          return !tags.any? { |candidate| candidate == "*" || (candidate == tag && !tag.starts_with?("W/")) }
        end
        return false unless value = request.headers["If-Unmodified-Since"]?
        return false unless date = HTTP.parse_time(value)
        modified.to_unix > date.to_unix
      end

      # collar: none, Called by the inherited file dispatch. static_spec.cr exercises 304 and 200 through #call.
      private def not_modified?(request : HTTP::Request, tag : String, modified : Time) : Bool
        if tags = request.if_none_match
          opaque = tag.lchop("W/")
          return tags.any? { |candidate| candidate == "*" || candidate.lchop("W/") == opaque }
        end
        return false unless value = request.headers["If-Modified-Since"]?
        return false unless date = HTTP.parse_time(value)
        modified.to_unix <= date.to_unix
      end

      # The most ranges one request may ask for (see `#serve_file`). Member
      # counters stop at `MAX_RANGES + 1`, so a `UInt8` holds every count.
      MAX_RANGES = 100_u8

      # Pass only satisfiable ranges to the standard library. Keep its 400
      # for malformed byte syntax and 416 for a fully unsatisfiable set.
      # collar: none, Called during inherited static serving. static_spec.cr drives #call for full, partial and unsatisfiable responses.
      private def serve_file(context : HTTP::Server::Context, file_info : ::File::Info, file_path : Path, original_file_path : Path, last_modified : Time) : Nil
        headers = context.request.headers
        original = headers["Range"]?
        return super unless original

        selected = applicable_range(context, original, file_info)
        with_selected_range(headers, original, selected) { super }
      end

      # Limits the temporary field to the inherited dispatch, including
      # exits caused by I/O errors.
      # collar: none, The inherited static dispatcher calls this through #serve_file. Static#call tests replacement, deletion and restoration after an I/O failure.
      private def with_selected_range(headers : HTTP::Headers, original : String, selected : String?, & : ->) : Nil
        list_of_fields = headers.get("Range").dup
        if selected
          headers["Range"] = selected unless selected == original
        else
          headers.delete("Range")
        end
        yield
      ensure
        headers["Range"] = list_of_fields if list_of_fields
      end

      # The file system can change twice in a second. This server cannot
      # certify a Last-Modified date as strong (RFC 9110 sections 8.8.2.2
      # and 13.1.5), so only an exact strong entity tag can qualify.
      # collar: none, Static#call checks exact tags, stale dates and a same-second replacement through the inherited dispatcher.
      private def matches_range_validator?(context : HTTP::Server::Context) : Bool
        return true unless value = context.request.headers["If-Range"]?
        value.starts_with?('"') && value == context.response.headers["ETag"]?
      end

      # collar: none, Reached through the inherited handler. static_spec.cr exercises mixed and wholly unsatisfiable sets through #call.
      private def applicable_range(context : HTTP::Server::Context, original : String, file_info : ::File::Info) : String?
        return unless context.request.request_line_method == "GET"
        return unless matches_range_validator?(context)
        unit, separator, bytes = original.partition('=')
        return unless unit.compare("bytes", case_insensitive: true) == 0
        return "bytes=" if separator.empty?

        file_size = file_info.size.to_u64
        normalize_byte_ranges(bytes, file_size)
      end

      # Validate every member, including those beyond the response budget.
      # Only offsets inside the file reach the inherited signed file API.
      # collar: none, Static#call exercises the 100-member and total-byte limits.
      private def normalize_byte_ranges(bytes : String, file_size : UInt64) : String?
        return empty_file_range(bytes) if file_size.zero?
        list_of_ranges = [] of Range(UInt64, UInt64)
        remaining = file_size
        count : UInt8 = 0_u8
        excessive = false
        bytes.split(',') do |member|
          token = member.strip(" \t")
          next if token.empty?
          count += 1_u8 if count <= MAX_RANGES
          range = byte_range(token, file_size)
          return "bytes=" unless range
          next if range.begin >= file_size

          length = range.end - range.begin + 1_u64
          if length > remaining || count > MAX_RANGES
            excessive = true
          else
            remaining -= length
            list_of_ranges << range
          end
        end

        return "bytes=" if count.zero?
        return if excessive || count > MAX_RANGES
        return "bytes=#{file_size}-#{file_size}" if list_of_ranges.empty?
        "bytes=" + list_of_ranges.join(',') { |range| "#{range.begin}-#{range.end}" }
      end

      # RFC 9110 §14.1.2 permits a nonzero suffix on an empty file.
      # Keep that suffix distinct from an explicit byte at offset zero.
      # collar: none, Static#call handles empty files and mixed sets in static_spec.cr.
      private def empty_file_range(bytes : String) : String?
        count : UInt8 = 0_u8
        has_suffix = false
        bytes.split(',') do |member|
          token = member.strip(" \t")
          next if token.empty?
          count += 1_u8 if count <= MAX_RANGES
          return "bytes=" unless byte_range(token, 0_u64)
          if token.starts_with?('-')
            has_suffix = true if token.each_byte.any? { |byte| '1'.ord <= byte <= '9'.ord }
          end
        end
        return "bytes=" if count.zero?
        return if count > MAX_RANGES
        has_suffix ? "bytes=-1" : "bytes=0-0"
      end

      # An out-of-file singleton marks an unsatisfiable member. Nil marks
      # malformed syntax, which invalidates the entire field.
      # collar: none, Static#call covers open, closed and suffix ranges.
      private def byte_range(member : String, size : UInt64) : Range(UInt64, UInt64)?
        first, dash, last = member.partition('-')
        return if dash.empty?
        if first.empty?
          suffix = range_position(last)
          return unless suffix
          return size..size if suffix == 0 || size == 0
          return (size - Math.min(suffix, size))..(size - 1_u64)
        end

        start = range_position(first)
        return unless start
        finish = last.empty? ? UInt64::MAX : range_position(last)
        return unless finish && finish >= start
        return size..size if start >= size
        start..Math.min(finish, size - 1_u64)
      end

      # RFC 9110 section 14.1.2 permits decimal digits only.
      # collar: none, Static#call exercises UInt64::MAX and the first overflow.
      private def range_position(text : String) : UInt64?
        return if text.empty?
        text.each_byte { |byte| return unless '0'.ord <= byte <= '9'.ord }
        text.to_u64?
      end

      private def add_vary_accept_encoding(headers : HTTP::Headers) : Nil
        if current = headers["Vary"]?
          unless current.split(',').any? { |value| value.strip.downcase == "accept-encoding" }
            headers["Vary"] = "#{current}, Accept-Encoding"
          end
        else
          headers["Vary"] = "Accept-Encoding"
        end
      end

      private def register_portable_mime_types : Nil
        MIME_TYPES.each do |extension, content_type|
          MIME.register(extension, content_type)
        end
      end
    end
  end
end
