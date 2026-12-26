# File uploads

## Receive a multipart form

```crystal
require "amber"

class UploadsController < Amber::Controller::Base
  def create : String
    response.content_type = "text/plain"
    if upload = params.files["document"]?
      return "received #{upload.filename} (#{upload.size} bytes)"
    end

    attachments = params.files.get_all("attachments")
    "received #{attachments.size} attachment(s)"
  end
end

Amber::Server.configure do |settings|
  settings.host = "127.0.0.1"
  settings.port = 3000

  pipeline :web do
    plug Amber::Pipe::Error.new
  end

  routes :web do
    post "/uploads", UploadsController, :create
  end
end

Amber::Server.start
```

Try `curl -F document=@report.txt http://127.0.0.1:3000/uploads` with a local file. To send two attachments, use `-F attachments=@a.txt -F attachments=@b.txt` in place of `-F document=@report.txt`.

In a `multipart/form-data` request, a nonempty `filename` puts the part in `params.files`. A missing or empty filename leaves it in the text fields ([spec/amber/router/parsers/multipart_spec.cr:93](../../spec/amber/router/parsers/multipart_spec.cr#L93 "transfers three independent dates and the original bytes to a one-character upload"), [spec/amber/router/parsers/multipart_spec.cr:81](../../spec/amber/router/parsers/multipart_spec.cr#L81 "keeps the payload in the text fields for missing and empty filenames"), [spec/amber/pipes/parameter_limits_request_spec.cr:266](../../spec/amber/pipes/parameter_limits_request_spec.cr#L266 "lets the action read an upload through file, then removes it when the request finishes")).

- **Repeated names.** `params.files["document"]` returns the last file for that field. `get_all` returns the files in arrival order, or an empty list for a missing field ([spec/amber/router/parsers/request_budget_spec.cr:226](../../spec/amber/router/parsers/request_budget_spec.cr#L226 "keeps both uploads until cleanup and the last one in the single-file view")). Use `each_part` to visit repeated uploads with their field name ([spec/amber/router/uploaded_files_spec.cr:71](../../spec/amber/router/uploaded_files_spec.cr#L71 "visits repeated field names in arrival order")).
- **Size.** `upload.size` counts the bytes received ([spec/amber/router/parsers/request_budget_spec.cr:255](../../spec/amber/router/parsers/request_budget_spec.cr#L255 "reports the bytes received, not the client's declared size")). The optional `size=` declaration must fit `0..UInt64::MAX`. One past the maximum or `size=bogus` gives `400 Bad Request` ([spec/amber/router/parsers/multipart_spec.cr:211](../../spec/amber/router/parsers/multipart_spec.cr#L211 "reads the declared size"), [spec/amber/router/parsers/multipart_spec.cr:223](../../spec/amber/router/parsers/multipart_spec.cr#L223 "answers 400 and logs the header reader's message"), [spec/amber/pipes/parameter_limits_request_spec.cr:416](../../spec/amber/pipes/parameter_limits_request_spec.cr#L416 "answers 400 for malformed multipart metadata")).
- **Boundary.** Use a `Content-Type` boundary of 1 to 70 allowed characters. Quote a boundary with an internal space ([spec/amber/router/parsers/request_budget_spec.cr:916](../../spec/amber/router/parsers/request_budget_spec.cr#L916 "reads one and seventy boundary characters"), [spec/amber/router/parsers/request_budget_spec.cr:1007](../../spec/amber/router/parsers/request_budget_spec.cr#L1007 "reads a field with a quoted boundary containing an internal space")). Missing, empty, overlong, non-ASCII or space-terminated boundaries and forbidden characters give `400 Bad Request` ([spec/amber/router/parsers/request_budget_spec.cr:925](../../spec/amber/router/parsers/request_budget_spec.cr#L925 "rejects a missing boundary with HTTP 400"), [spec/amber/router/parsers/request_budget_spec.cr:932](../../spec/amber/router/parsers/request_budget_spec.cr#L932 "rejects empty, overlong, non-ASCII, forbidden and space-terminated boundaries")).

## Set upload limits

```crystal
require "amber"

Amber::Server.configure do |settings|
  settings.params.max_multipart_body_bytes = 134_217_728
  settings.params.max_file_bytes = 67_108_864
  settings.params.max_part_header_bytes = 16_384
  settings.params.max_params = 1_000
  settings.params.max_multipart_restore_bytes = 8_388_608
end
```

To lower the limits, add this `params` section to your V2 environment YAML ([spec/amber/docs/uploads_guide_spec.cr:103](../../spec/amber/docs/uploads_guide_spec.cr#L103 "loads the five upload limits from the YAML example through AppConfig"), [spec/amber/configuration/params_config_spec.cr:118](../../spec/amber/configuration/params_config_spec.cr#L118 "validates the effective V2 configuration at load time")). A limit outside its range, such as `-1`, raises `Amber::Exceptions::ConfigurationError` as the YAML or its variable loads ([spec/amber/configuration/params_config_limits_spec.cr:120](../../spec/amber/configuration/params_config_limits_spec.cr#L120 "lists every refused limit at once, in one order however they are written"), [spec/amber/configuration/params_config_limits_spec.cr:217](../../spec/amber/configuration/params_config_limits_spec.cr#L217 "lists every refused limit at once and still sets the others")). For example, `AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES=0` turns off body copies ([spec/amber/configuration/params_config_spec.cr:106](../../spec/amber/configuration/params_config_spec.cr#L106 "reads AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES"), [spec/amber/router/parsers/multipart_spec.cr:381](../../spec/amber/router/parsers/multipart_spec.cr#L381 "copies nothing when max_multipart_restore_bytes is 0")).

```yaml
params:
  max_multipart_body_bytes: 65536
  max_file_bytes: 32768
  max_part_header_bytes: 4096
  max_multipart_restore_bytes: 2048
  max_params: 250
```

| Setting | Default | What it bounds | Proof |
|---|---|---|---|
| `params.max_multipart_body_bytes` | `134_217_728` (128 MiB) | Entire multipart body, including the epilogue after the closing boundary | [spec/amber/configuration/params_config_spec.cr:7](../../spec/amber/configuration/params_config_spec.cr#L7 "bounds every parameter dimension"), [spec/amber/router/parsers/parameter_limits_one_past_spec.cr:805](../../spec/amber/router/parsers/parameter_limits_one_past_spec.cr#L805 "checks the exact multipart body boundary with and without an explicit length"), [spec/amber/router/parsers/request_budget_spec.cr:197](../../spec/amber/router/parsers/request_budget_spec.cr#L197 "counts an epilogue after the closing boundary toward the body cap") |
| `params.max_file_bytes` | `67_108_864` (64 MiB) | One uploaded file | [spec/amber/configuration/params_config_spec.cr:7](../../spec/amber/configuration/params_config_spec.cr#L7 "bounds every parameter dimension"), [spec/amber/router/parsers/parameter_limits_one_past_spec.cr:847](../../spec/amber/router/parsers/parameter_limits_one_past_spec.cr#L847 "accepts a 16-byte upload and rejects a 17-byte one through Multipart.parse") |
| `params.max_part_header_bytes` | `16_384` (16 KiB) | One part's boundary line and headers | [spec/amber/configuration/params_config_spec.cr:7](../../spec/amber/configuration/params_config_spec.cr#L7 "bounds every parameter dimension"), [spec/amber/allocation_ceilings/multipart_allocation_spec.cr:96](../../spec/amber/allocation_ceilings/multipart_allocation_spec.cr#L96 "raises ParameterLimitExceeded naming max_part_header_bytes within its own ceiling"), [spec/amber/router/parsers/parameter_limits_one_past_spec.cr:873](../../spec/amber/router/parsers/parameter_limits_one_past_spec.cr#L873 "accepts a part whose boundary line and headers fill the limit and rejects one byte more") |
| `params.max_params` | `1_000` | Files and text fields counted together | [spec/amber/configuration/params_config_spec.cr:7](../../spec/amber/configuration/params_config_spec.cr#L7 "bounds every parameter dimension"), [spec/amber/router/parsers/parameter_limits_one_past_spec.cr:513](../../spec/amber/router/parsers/parameter_limits_one_past_spec.cr#L513 "accepts 3 multipart parts and rejects 4, counting files and fields together") |
| `params.max_multipart_restore_bytes` | `8_388_608` (8 MiB) | Largest declared body copied for rereading. No copy without `Content-Length` or with a threshold of `0`. | [spec/amber/configuration/params_config_spec.cr:7](../../spec/amber/configuration/params_config_spec.cr#L7 "bounds every parameter dimension"), [spec/amber/router/parsers/parameter_limits_one_past_spec.cr:1043](../../spec/amber/router/parsers/parameter_limits_one_past_spec.cr#L1043 "restores a body of exactly the limit and leaves a body one byte longer drained"), [spec/amber/router/parsers/multipart_spec.cr:390](../../spec/amber/router/parsers/multipart_spec.cr#L390 "copies nothing when the request has no Content-Length"), [spec/amber/router/parsers/multipart_spec.cr:381](../../spec/amber/router/parsers/multipart_spec.cr#L381 "copies nothing when max_multipart_restore_bytes is 0") |

Exceeding any of the first four limits raises `Amber::Exceptions::ParameterLimitExceeded` (`400 Bad Request`), as the boundary specs in those rows show. Exceeding `max_multipart_restore_bytes` raises nothing: Amber parses the form and leaves `request.body` drained ([spec/amber/router/parsers/parameter_limits_one_past_spec.cr:1043](../../spec/amber/router/parsers/parameter_limits_one_past_spec.cr#L1043 "restores a body of exactly the limit and leaves a body one byte longer drained")). On rejection Amber cleans up earlier uploads and any body copy ([spec/amber/router/parsers/request_budget_spec.cr:244](../../spec/amber/router/parsers/request_budget_spec.cr#L244 "removes every tempfile, duplicates included, when a later part is rejected"), [spec/amber/router/parsers/multipart_spec.cr:434](../../spec/amber/router/parsers/multipart_spec.cr#L434 "copies the body into the private upload directory and deletes the copy on a rejected parse")). If deletion fails, Amber can retry it ([spec/amber/router/parsers/request_budget_spec.cr:278](../../spec/amber/router/parsers/request_budget_spec.cr#L278 "keeps the limit error when deleting the tempfiles fails")).

**Routing.** Consider an unread multipart POST stream whose only override is a body field, `_method=put`. At a declared length of 8 MiB (the default restore threshold), Amber reads the field and selects PUT. One byte over or without `Content-Length`, method lookup leaves the body unread and the request stays POST ([spec/amber/router/request_method_keeps_body_spec.cr:272](../../spec/amber/router/request_method_keeps_body_spec.cr#L272 "keeps every byte of a #{bytesize}-byte #{content_type} body and reads it as #{method}"), [spec/amber/router/request_method_keeps_body_spec.cr:285](../../spec/amber/router/request_method_keeps_body_spec.cr#L285 "leaves a #{content_type} body with no Content-Length unread; the query string and the header still count")). For a 9 MiB form, `?_method=PATCH` works at the default threshold. Raising the threshold to 9 MiB also lets a body field select PATCH ([spec/amber/router/request_method_keeps_body_spec.cr:403](../../spec/amber/router/request_method_keeps_body_spec.cr#L403 "routes a 9 MiB multipart form by `_method` in the query string"), [spec/amber/router/request_method_keeps_body_spec.cr:409](../../spec/amber/router/request_method_keeps_body_spec.cr#L409 "routes a 9 MiB multipart form by its `_method` field when max_multipart_restore_bytes covers it")).

**Parsing.** A valid form declared at the threshold leaves `request.body` readable after parsing. One byte over, parsing still succeeds and drains `request.body` ([spec/amber/router/parsers/parameter_limits_one_past_spec.cr:1043](../../spec/amber/router/parsers/parameter_limits_one_past_spec.cr#L1043 "restores a body of exactly the limit and leaves a body one byte longer drained")).

## Choose a filename

Treat the supplied filename as untrusted metadata. Choose the storage directory and generate the basename yourself. See [RFC 7578 §4.2](https://www.rfc-editor.org/rfc/rfc7578.html#section-4.2) for multipart forms and [RFC 6266 §4.3](https://www.rfc-editor.org/rfc/rfc6266.html#section-4.3) for related advice on download names.

```crystal
require "amber"
require "uuid"

client_filename = "/home/somewhere/yourfile.txt"
extension = Amber::Router::File.safe_extension(client_filename)
destination = File.join("storage/documents", "#{UUID.random}#{extension}")
```

- With the path above, `upload.filename` keeps the submitted name and the tempfile has an `amber-upload` prefix and a `.txt` suffix. Even a 304-byte name produces a short tempfile name ([spec/amber/router/file_spec.cr:254](../../spec/amber/router/file_spec.cr#L254 "supports the upload of a file with a path as the filename"), [spec/amber/router/file_spec.cr:273](../../spec/amber/router/file_spec.cr#L273 "keeps the tempfile name independent of an untrusted filename")).
- `safe_extension` keeps the last extension from `File.extname` when it consists of a dot and 1 to 16 ASCII letters or digits. It returns `""` for missing, empty, longer or malformed extensions ([spec/amber/router/file_spec.cr:443](../../spec/amber/router/file_spec.cr#L443 "keeps only a plain extension"), [spec/amber/router/file_spec.cr:461](../../spec/amber/router/file_spec.cr#L461 "keeps the leading dot and the complete extension"), [spec/amber/router/file_spec.cr:468](../../spec/amber/router/file_spec.cr#L468 "drops the entire suffix")).
- Each part needs `Content-Disposition: form-data` with a `name` parameter. A missing header, another disposition, a missing name or broken parameter syntax gives `400 Bad Request` ([spec/amber/router/parsers/multipart_spec.cr:260](../../spec/amber/router/parsers/multipart_spec.cr#L260 "rejects a missing header with the exact HTTP 400 error"), [spec/amber/router/parsers/multipart_spec.cr:266](../../spec/amber/router/parsers/multipart_spec.cr#L266 "rejects other disposition types"), [spec/amber/router/parsers/multipart_spec.cr:174](../../spec/amber/router/parsers/multipart_spec.cr#L174 "reports HTTP 400 when the name is missing"), [spec/amber/router/parsers/multipart_spec.cr:271](../../spec/amber/router/parsers/multipart_spec.cr#L271 "rejects an empty token, broken assignment, dangling escape and text after a quote")).

## Stream to disk and keep an upload

Amber writes `params.files` uploads to tempfiles ([spec/amber/router/parsers/request_budget_spec.cr:226](../../spec/amber/router/parsers/request_budget_spec.cr#L226 "keeps both uploads until cleanup and the last one in the single-file view")). The router streams a 9 MiB multipart body with bounded memory, with or without a declared length ([spec/amber/router/request_method_keeps_body_spec.cr:378](../../spec/amber/router/request_method_keeps_body_spec.cr#L378 "streams a 9 MiB multipart body to the action in bounded memory")).

**Amber's temporary upload directory.** On Unix the current user owns this directory. Group and other permission bits are clear (`permissions & 0o077 == 0`). If others can access the default directory, Amber switches to a private directory and reuses it ([spec/amber/router/file_spec.cr:430](../../spec/amber/router/file_spec.cr#L430 "reuses one private upload directory owned by this user"), [spec/amber/router/file_spec.cr:372](../../spec/amber/router/file_spec.cr#L372 "uses a new private directory when the shared one is not private")).

**Application storage.** Your app controls the owner and permissions of `storage/documents`. On Unix, `Dir.mkdir_p` below requests owner-only access for new directories and leaves existing permissions unchanged ([spec/amber/docs/uploads_guide_spec.cr:128](../../spec/amber/docs/uploads_guide_spec.cr#L128 "creates a private destination on Unix and leaves existing permissions unchanged")). Check existing directories before use.

```crystal
require "amber"
require "uuid"

class DocumentsController < Amber::Controller::Base
  def store : String
    response.content_type = "text/plain"
    upload = params.files["document"]?
    return "missing" unless upload

    byte_count = upload.open_tempfile do |io|
      buffer = Bytes.new(8_192)
      total = 0_u32
      while (read = io.read(buffer)) > 0
        total += read.to_u32
      end
      total
    end

    Dir.mkdir_p("storage/documents", 0o700)
    extension = Amber::Router::File.safe_extension(upload.filename)
    destination = File.join("storage/documents", "#{UUID.random}#{extension}")
    upload.move_to(destination)
    "stored #{byte_count} bytes"
  end
end

Amber::Server.configure do
  routes :web do
    post "/documents", DocumentsController, :store
  end
end
```

- **Cleanup.** Read through `upload.file` or `upload.open_tempfile`. Request cleanup closes the handle and removes the uploads Amber still owns ([spec/amber/router/parsers/request_budget_spec.cr:720](../../spec/amber/router/parsers/request_budget_spec.cr#L720 "holds no open handle until the action calls file"), [spec/amber/router/parsers/request_budget_spec.cr:706](../../spec/amber/router/parsers/request_budget_spec.cr#L706 "deletes every upload even when closing one handle fails"), [spec/amber/pipes/parameter_limits_request_spec.cr:266](../../spec/amber/pipes/parameter_limits_request_spec.cr#L266 "lets the action read an upload through file, then removes it when the request finishes")). If the path already points to a replacement when checked, Amber refuses to open it and leaves it in place ([spec/amber/router/parsers/request_budget_spec.cr:731](../../spec/amber/router/parsers/request_budget_spec.cr#L731 "refuses to read a tempfile whose path now names another file"), [spec/amber/router/file_spec.cr:417](../../spec/amber/router/file_spec.cr#L417 "leaves a file that replaced the tempfile at its path")).
- **Move.** After `upload.move_to(destination)`, the destination belongs to your app and survives request cleanup ([spec/amber/router/file_spec.cr:308](../../spec/amber/router/file_spec.cr#L308 "moves an upload out of Amber's cleanup with move_to"), [spec/amber/pipes/parameter_limits_request_spec.cr:276](../../spec/amber/pipes/parameter_limits_request_spec.cr#L276 "keeps an upload the action moved with move_to")). Across filesystems (`EXDEV`), Amber stages the copy beside the destination and renames it when complete. A failed copy leaves the original upload and existing destination intact ([spec/amber/router/parsers/request_budget_spec.cr:362](../../spec/amber/router/parsers/request_budget_spec.cr#L362 "is deleted by a later request once the directory is writable again"), [spec/amber/router/file_spec.cr:323](../../spec/amber/router/file_spec.cr#L323 "leaves both files intact when a cross-file-system copy fails"), [spec/amber/router/file_spec.cr:346](../../spec/amber/router/file_spec.cr#L346 "renames a completed cross-file-system copy into place")).
- **Keep in place.** `upload.retain!` returns the tempfile path and hands cleanup to your app. Delete the file when you finish using it ([spec/amber/router/file_spec.cr:405](../../spec/amber/router/file_spec.cr#L405 "keeps a retained upload at its path for later use"), [spec/amber/pipes/parameter_limits_request_spec.cr:287](../../spec/amber/pipes/parameter_limits_request_spec.cr#L287 "keeps an upload the action retained for later use")).
