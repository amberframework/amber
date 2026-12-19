# File Uploads

Amber V2 parses `multipart/form-data` uploads incrementally while streaming each uploaded file straight to a private tempfile on disk, under strict size and count limits.

## Handling Multipart Form Uploads

```crystal
require "amber"

class UploadsController < Amber::Controller::Base
  def create : String
    response.content_type = "text/plain"

    if upload = params.files["document"]?
      filename = upload.filename || "unnamed"
      bytes = upload.size || 0_u64
      content = upload.file.gets_to_end
      return "received #{filename} (#{bytes} bytes, read #{content.bytesize})"
    end

    all_attachments = params.files.get_all("attachments")
    "received #{all_attachments.size} attachment(s)"
  end
end

Amber::Server.configure do
  pipeline :web do
    plug Amber::Pipe::Error.new
  end

  routes :web do
    post "/uploads", UploadsController, :create
  end
end
```

Uploaded files are exposed through `params.files` (`Amber::Router::UploadedFiles`).

- **Single and multiple files:** Indexing `params.files["document"]` returns the last `Amber::Router::File` part for that field name (`spec/amber/router/uploaded_files_spec.cr:37`). Use `params.files.get_all("attachments")` to read every part submitted under the same field name in arrival order, or `params.files.each_part` to visit every uploaded file across all field names (`spec/amber/router/uploaded_files_spec.cr:21`, `spec/amber/router/uploaded_files_spec.cr:53`, `spec/amber/router/uploaded_files_spec.cr:71`).
- **Measured size:** `upload.size` reports the actual number of bytes received; any `size=` parameter sent by the client is ignored (`spec/amber/router/parsers/request_budget_spec.cr:255`).
- **Boundary validation:** The `Content-Type` header must carry a valid RFC 2046 boundary (`1` to `70` allowed characters, not ending with a space, including quoted boundaries with internal spaces: `spec/amber/router/parsers/request_budget_spec.cr:916`, `spec/amber/router/parsers/request_budget_spec.cr:1007`); a missing or invalid boundary (empty, overlong, non-ASCII, forbidden characters, or trailing space) is refused with `400 Bad Request` (`spec/amber/router/parsers/request_budget_spec.cr:924`, `spec/amber/router/parsers/request_budget_spec.cr:930`).

## Size Limits

```crystal
require "amber"

Amber::Server.configure do |settings|
  params_config = settings.params
  params_config.max_multipart_body_bytes = 134_217_728_i64
  params_config.max_file_bytes = 67_108_864_i64
  params_config.max_part_header_bytes = 16_384
  params_config.max_multipart_restore_bytes = 8_388_608_i64
  params_config.max_params = 1_000
end
```

The same keys work in `config/environments/<env>.yml` under `params:` (or through `AMBER_PARAMS_*` environment variables):

```yaml
params:
  max_multipart_body_bytes: 134217728
  max_file_bytes: 67108864
  max_part_header_bytes: 16384
  max_multipart_restore_bytes: 8388608
  max_params: 1000
```

| Setting | Default | Valid range | What it bounds | Proof |
|---|---|---|---|---|
| `params.max_multipart_body_bytes` | `134_217_728` (128 MiB) | `1..68_719_476_736` | Entire multipart body while streaming (including epilogue bytes) | `spec/amber/router/parsers/parameter_limits_one_past_spec.cr:805`, `spec/amber/router/parsers/request_budget_spec.cr:197` |
| `params.max_file_bytes` | `67_108_864` (64 MiB) | `1..1_073_741_824` | Size of one uploaded file while streaming | `spec/amber/router/parsers/parameter_limits_one_past_spec.cr:847`, `spec/amber/router/parsers/param_budget_spec.cr:362` |
| `params.max_part_header_bytes` | `16_384` (16 KiB) | `1..1_048_576` | One part's boundary line and headers | `spec/amber/router/parsers/parameter_limits_one_past_spec.cr:873`, `spec/amber/router/parsers/request_budget_spec.cr:184` |
| `params.max_params` | `1_000` | `1..1_000_000` | Combined count of uploaded files and text fields | `spec/amber/router/parsers/parameter_limits_one_past_spec.cr:513`, `spec/amber/router/parsers/param_budget_spec.cr:375` |
| `params.max_multipart_restore_bytes` | `8_388_608` (8 MiB) | `0..68_719_476_736` | Largest known-length body copied so `request.body` can be read again (`0` disables) | `spec/amber/router/parsers/parameter_limits_one_past_spec.cr:1043` |

Exceeding any limit raises `Amber::Exceptions::ParameterLimitExceeded` (`400 Bad Request`) and deletes every tempfile already created for that request (`spec/amber/router/parsers/request_budget_spec.cr:206`, `spec/amber/router/parsers/request_budget_spec.cr:244`).

## Filenames (RFC 6266 and RFC 7578)

```crystal
require "amber"
require "uuid"

class SafeUploadStorage
  def self.destination_for(upload : Amber::Router::File, directory : String) : String
    extension = Amber::Router::File.safe_extension(upload.filename)
    ::File.join(directory, "#{UUID.random}#{extension}")
  end
end

class SafeUploadsController < Amber::Controller::Base
  def create : String
    response.content_type = "text/plain"
    upload = params.files["document"]?
    return "missing" unless upload

    SafeUploadStorage.destination_for(upload, "storage/uploads")
  end
end

Amber::Server.configure do
  routes :web do
    post "/safe-uploads", SafeUploadsController, :create
  end
end
```

Treat `upload.filename` as untrusted display metadata, never as a filesystem path (RFC 7578 section 4.2, RFC 6266 section 4.3).

- **Untrusted paths stay metadata:** Even if a client sends a path such as `../../etc/passwd` as `filename`, Amber keeps it only on `upload.filename` and creates the tempfile with a generated `amber-upload*` prefix (`spec/amber/router/file_spec.cr:254`, `spec/amber/router/file_spec.cr:273`).
- **Safe extensions only:** Amber appends an extension to the tempfile only when `upload.filename` ends with a dot followed by `1` to `16` plain ASCII letters or digits, dropping empty, longer, or non-alphanumeric suffixes (`spec/amber/router/file_spec.cr:442`, `spec/amber/router/file_spec.cr:454`, `spec/amber/router/file_spec.cr:458`, `spec/amber/router/file_spec.cr:464`).
- **Disposition parsing:** Part `Content-Disposition` headers must be present, use `form-data`, and include a `name` parameter; a missing header, another disposition type, a missing `name`, or malformed part metadata answers `400 Bad Request` (`spec/amber/router/parsers/multipart_spec.cr:158`, `spec/amber/router/parsers/multipart_spec.cr:254`, `spec/amber/router/parsers/multipart_spec.cr:261`, `spec/amber/router/parsers/multipart_spec.cr:267`, `spec/amber/pipes/parameter_limits_request_spec.cr:416`).

## Streaming to Disk and Keeping Uploads

```crystal
require "amber"

class DocumentsController < Amber::Controller::Base
  def store : String
    response.content_type = "text/plain"
    upload = params.files["document"]?
    return "missing" unless upload

    # Read safely without holding the file in memory.
    byte_count = upload.open_tempfile do |io|
      buffer = Bytes.new(8_192)
      total = 0_u64
      while (read = io.read(buffer)) > 0
        total += read.to_u64
      end
      total
    end

    # Move the tempfile to permanent storage; Amber no longer deletes it.
    stored_path = upload.move_to("storage/documents/report.pdf")
    "stored #{byte_count} bytes at #{stored_path}"
  end

  def hand_off : String
    response.content_type = "text/plain"
    upload = params.files["document"]?
    return "missing" unless upload

    # Keep the tempfile in place for a background job; your code now owns cleanup.
    retained_path = upload.retain!
    "queued #{retained_path}"
  end
end

Amber::Server.configure do
  routes :web do
    post "/documents", DocumentsController, :store
    post "/documents/queue", DocumentsController, :hand_off
  end
end
```

Amber streams every uploaded file directly into a per-user temporary directory with mode `0700` (falling back to a fresh random private directory if the default path is owned by another user) (`spec/amber/router/file_spec.cr:372`, `spec/amber/router/file_spec.cr:430`, `spec/amber/router/parsers/request_budget_spec.cr:860`).

- **Automatic cleanup:** During the action you can read via `upload.file` or `upload.open_tempfile`; when the request ends, Amber closes open handles and deletes every tempfile it still owns (`spec/amber/router/file_spec.cr:287`, `spec/amber/pipes/parameter_limits_request_spec.cr:266`).
- **Permanent storage (`move_to`):** `upload.move_to(destination)` transfers ownership to your code so Amber leaves the file alone after the request (`spec/amber/router/file_spec.cr:308`, `spec/amber/pipes/parameter_limits_request_spec.cr:276`). Across filesystems, Amber copies to a temporary file beside `destination` and renames it into place atomically, leaving both files intact if the copy fails (`spec/amber/router/file_spec.cr:323`, `spec/amber/router/file_spec.cr:346`).
- **Background handoff (`retain!`):** `upload.retain!` returns the tempfile path and stops Amber from deleting it when the request ends (`spec/amber/router/file_spec.cr:405`, `spec/amber/pipes/parameter_limits_request_spec.cr:287`).
- **Identity verification:** Before reading or deleting a tempfile, Amber checks that the path still points to the file it created so a replaced path is never read or removed (`spec/amber/router/file_spec.cr:417`, `spec/amber/router/parsers/request_budget_spec.cr:731`).
