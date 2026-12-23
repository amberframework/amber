require "./multipart/part"

module Amber::Router::Parsers
  module Multipart
    # Parses a multipart body, charging *budget* (the request's own budget by
    # default). The whole body is bounded by `max_multipart_body_bytes`, each
    # part's headers by `max_part_header_bytes`, and each file by
    # `max_file_bytes` while they stream; every part counts toward
    # `max_params`, and field values are bounded by `max_value_bytes`. If any
    # limit trips, every tempfile already written is removed. Repeated
    # file names retain every tempfile until request cleanup (RFC 7578 section 4.3).
    #
    # Amber parses the body before the action runs (the CSRF pipe reads
    # `_csrf` from `params`), which drains it. So that the action can still
    # read `request.body`, a body whose declared `Content-Length` is within
    # `max_multipart_restore_bytes` (and `max_multipart_body_bytes`) is first
    # copied to a tempfile in the private upload directory, parsed from
    # there, and rewound into `request.body`. A larger body, or one without
    # `Content-Length`, is parsed as it streams and stays drained, so a large
    # upload is never copied twice.
    #
    # Returns the fields, the files, and that copy (nil when the body was not
    # copied). The caller deletes the copy when the request finishes, as
    # `Amber::Router::Params#delete_uploaded_files` does.
    def self.parse(request : HTTP::Request, budget : ParamBudget = request.param_budget) : Tuple(Types::Params, Types::Files, ::File?)
      multipart_params, _entries, files, body_copy = parse_with_entries(request, budget)
      {multipart_params, files, body_copy}
    end

    # Parses a multipart body like `.parse`, also returning every field entry
    # in arrival order as `HTTP::Params` so repeated keys such as `tags[]` are
    # preserved alongside the single-value `Types::Params` view.
    def self.parse_with_entries(request : HTTP::Request, budget : ParamBudget = request.param_budget) : Tuple(Types::Params, HTTP::Params, Types::Files, ::File?)
      body_copy = copy_body_for_restore(request, budget.limits)

      begin
        multipart_params, multipart_entries, files = parse_parts_with_entries(request, budget)
      rescue ex
        Amber::Router::File.discard(body_copy) if body_copy
        raise ex
      end

      if body_copy && request.body.same?(body_copy)
        body_copy.rewind
      end
      {multipart_params, multipart_entries, files, body_copy}
    end

    # :nodoc:
    # Parses `request.body` from where it stands, copying nothing but the
    # uploaded files, and returns the fields and the files. When a limit
    # trips, the tempfiles already written are removed.
    def self.parse_parts(request : HTTP::Request, budget : ParamBudget) : Tuple(Types::Params, Types::Files)
      multipart_params, _entries, files = parse_parts_with_entries(request, budget)
      {multipart_params, files}
    end

    # :nodoc:
    # Parses `request.body` from where it stands, returning both the collapsed
    # `Types::Params` hash and the full multi-value `HTTP::Params` entries.
    def self.parse_parts_with_entries(request : HTTP::Request, budget : ParamBudget) : Tuple(Types::Params, HTTP::Params, Types::Files)
      multipart_params = Types::Params.new
      # `HTTP::Params#add` drops an earlier empty value, so the values are
      # gathered here: `tags[]=` then `tags[]=ruby` keeps both.
      values_by_name = {} of String => Array(String)
      files = Types::Files.new
      list_of_created_files = [] of Amber::Router::File
      limits = budget.limits

      begin
        each_part(request, limits) do |upload|
          budget.admit!(upload.name)
          filename = upload.filename
          if filename.is_a?(String) && !filename.empty?
            uploaded = Amber::Router::File.new(upload: upload, max_bytes: limits.max_file_bytes)
            list_of_created_files << uploaded
            files.add_part(upload.name, uploaded)
          else
            field_value = budget.read_value(upload.body)
            multipart_params[upload.name] = field_value
            values_by_name.put_if_absent(upload.name) { [] of String } << field_value
          end
        end
      rescue ex
        delete_all(list_of_created_files)
        raise ex
      end
      {multipart_params, HTTP::Params.new(values_by_name), files}
    end

    private def self.valid_boundary?(boundary : String) : Bool
      return false unless 1 <= boundary.bytesize <= 70
      return false if boundary.ends_with?(' ')
      boundary.each_byte.all? do |byte|
        char = byte.unsafe_chr
        char.ascii_alphanumeric? || "'()+_,-./:=? ".includes?(char)
      end
    end

    # :nodoc:
    # Copies the request body to a tempfile and points the request at it,
    # when its declared `Content-Length` is within both
    # `max_multipart_restore_bytes` and `max_multipart_body_bytes`. Returns
    # nil, copying nothing, otherwise.
    #
    # At most one byte more than the declared length is copied. A body
    # longer than it declared (for example after a pipe replaced
    # `request.body`) is then parsed from the copy followed by the rest of
    # the original body, and stays drained afterwards; the copy is still
    # returned, so it is deleted with the uploads.
    def self.copy_body_for_restore(request : HTTP::Request, limits : Amber::Configuration::ParamsConfig) : ::File?
      body = request.body
      return unless body

      restore_limit = limits.max_multipart_restore_bytes
      return unless restore_limit > 0

      declared_length = request.declared_content_length
      return unless declared_length
      return if declared_length == 0
      return if declared_length > restore_limit || declared_length > limits.max_multipart_body_bytes

      body_copy = ::File.tempfile("amber-multipart-body", dir: Amber::Router::File.upload_directory)
      body_copy_identity = nil
      # The copy stops one byte past the declared length, so the bound here is
      # never reached; the wrapper tells a failed read from a failed write.
      readable_body = BoundedIO.new(body, Int64::MAX, "max_multipart_body_bytes")
      begin
        body_copy_identity = body_copy.info
        copied_length = ::IO.copy(readable_body, body_copy, declared_length + 1)
        body_copy.flush
        body_copy.rewind
      rescue ex
        Amber::Router::File.discard(body_copy, body_copy_identity)
        raise_unreadable_body(ex) if readable_body.raised?(ex)
        raise ex
      end

      if copied_length > declared_length
        request.body = ChainedReader.new([body_copy, body] of IO)
        return body_copy
      end

      request.body = body_copy
      body_copy
    end

    # Deletes every tempfile in *list_of_files*. One that cannot be deleted
    # is logged and kept for `Amber::Router::File.retry_leftover_deletions`,
    # so the caller's own error is the one raised.
    private def self.delete_all(list_of_files : Array(Amber::Router::File)) : Nil
      list_of_files.each do |uploaded_file|
        uploaded_file.delete_tempfile
      rescue ex : IO::Error
        Amber::Router::File::Log.warn(exception: ex) { "Could not delete the upload tempfile #{uploaded_file.path}; retrying later" }
        uploaded_file.defer_deletion
      end
    end

    # Yields each part of a multipart request. The body is read through a
    # `BoundedIO` capped at `max_multipart_body_bytes`, each part's boundary
    # and headers are capped at `max_part_header_bytes`, and any epilogue
    # after the closing boundary is drained within the body cap. The block
    # must consume each part's body.
    def self.each_part(request : HTTP::Request, limits : Amber::Configuration::ParamsConfig, & : Part ->) : Nil
      body = request.body
      raise Amber::Exceptions::BadRequest.new("The multipart request has no body.") unless body

      content_type = request.headers["Content-Type"]?
      boundary = content_type ? MIME::Multipart.parse_boundary(content_type) : nil
      raise Amber::Exceptions::BadRequest.new("The multipart request has no boundary in its Content-Type.") unless boundary

      # RFC 7578 section 4.1 uses the boundary grammar of RFC 2046 section 5.1.1.
      unless valid_boundary?(boundary)
        raise Amber::Exceptions::BadRequest.new("Invalid multipart boundary.")
      end

      bounded_body = BoundedIO.new(body, limits.max_multipart_body_bytes, "max_multipart_body_bytes")
      bounded_body.begin_segment(limits.max_part_header_bytes, "max_part_header_bytes")
      is_in_callers_block = false
      begin
        MIME::Multipart.parse(bounded_body, boundary) do |headers, io|
          upload = Part.new(headers, io)
          bounded_body.end_segment
          is_in_callers_block = true
          yield upload
          is_in_callers_block = false
          bounded_body.begin_segment(limits.max_part_header_bytes, "max_part_header_bytes")
        end
      rescue ex : ArgumentError
        # The stdlib header reader and `Part.new` (for `size=bogus`) raise
        # `ArgumentError` for the client's malformed headers. One the
        # caller's block raises, such as a fault while storing an upload, is
        # the server's and is raised as it is.
        raise ex if is_in_callers_block
        raise Amber::Exceptions::BadRequest.new("The multipart body is malformed: #{ex.message}")
      rescue ex : HTTP::FormData::Error | MIME::Multipart::Error | IO::EOFError
        # Malformed framing or part metadata, or a body that ends early
        # (also while the caller reads a part), is the client's error.
        raise Amber::Exceptions::BadRequest.new("The multipart body is malformed: #{ex.message}")
      rescue ex : IO::Error
        # A failure to store an upload (a full disk, a missing directory) is
        # the server's and is raised as it is.
        raise_unreadable_body(ex) if bounded_body.raised?(ex)
        raise ex
      end
      bounded_body.end_segment
      skip_epilogue(bounded_body)
    end

    private def self.skip_epilogue(bounded_body : BoundedIO) : Nil
      bounded_body.skip_to_end
    rescue ex : IO::Error
      raise_unreadable_body(ex)
    end

    private def self.raise_unreadable_body(ex : Exception) : NoReturn
      raise Amber::Exceptions::BadRequest.new(Amber::Support::RefusedBody.text_for_client(Amber::Support::RefusedBody::UNREADABLE, ex))
    end
  end
end
