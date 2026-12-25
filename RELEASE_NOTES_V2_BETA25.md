# Amber 2.0.0-beta.25

A security release on top of [beta.24](https://github.com/amberframework/amber/releases/tag/v2.0.0-beta.24).
It keeps the same compiler, dependency pins and configuration.
Most apps change one line in `shard.yml`. Read the [upgrade notes](#upgrade-notes) first if your app
has one of these:

- a schema that inherits from another schema of your app
- a request body parser that you registered
- `link_back` to a page on another host
- code or a test that reads the message of a 500 page

## Security

This release fixes three security issues in the Amber V2 betas. We recommend every V2 app update.
All three were found by us, and all three go back to beta.1.

### Error pages showed the message of an unexpected error

**Affected:** apps on 2.0.0-beta.24 or earlier that use the `Error` pipe. Apps made by
`amber new` do.

When an action failed with an exception the app didn't rescue, the 500 page showed the exception's
message, in production too. A message from a database driver, for example, can name a host, a user
or part of a query.

Outside development, the page now shows "The server could not answer this request." and a request
id. The log has the exception with the same id. The messages of 4xx answers are sent as before,
except those that come from another library: a 400 for a request body no longer repeats them.

Amber 1.x has the same fault and no fixed version; the page below works there too.

**If you can't update yet,** give your app an error page of its own:

```crystal
class Amber::Controller::Error
  def internal_server_error
    response.content_type = "text/plain"
    "Something went wrong. Please try again."
  end
end
```

Advisory:
[GHSA-r3rw-rqm2-g7fh](https://github.com/amberframework/amber/security/advisories/GHSA-r3rw-rqm2-g7fh).

### A schema that inherits from another schema skipped its parent's checks

**Affected:** apps on 2.0.0-beta.24 or earlier with a schema class that inherits from another schema
of the app. Schemas that inherit directly from `Amber::Schema::Definition` are not affected.

The subclass started empty. It didn't know the parent's fields, required list, validators, content
types or `additional_properties` setting, so it accepted requests that the parent refuses. The typed
getters were inherited, so the app compiled without a warning.

A subclass now starts with everything its parent declares, at every depth.

**Find the classes in your app before you update.** Put this at the end of a file that loads your app
and run it once. It prints each schema that inherits from another one, with the parent's fields it
doesn't check:

```crystal
{% for schema in Amber::Schema::Definition.all_subclasses %}
  {% unless schema.superclass == Amber::Schema::Definition %}
    puts "{{schema}} < {{schema.superclass}}: not checked #{ {{schema.superclass}}.fields.keys - {{schema}}.fields.keys }"
  {% end %}
{% end %}
```

A class in the list also misses the parent's validators, content types and closed setting, even when
no field is named.

**If you can't update yet,** repeat all of the parent's declarations in each subclass. In beta.25,
repeated `validate`, `validates`, `validates_if`, `requires_together` and `requires_one_of` lines run twice and report
their error twice, so remove them after you update. Other repeated lines do no harm.

Advisory: "Amber schemas that inherit from another schema do not run the parent's checks", on the
[advisories page](https://github.com/amberframework/amber/security/advisories).

### `link_back` linked to a page on another site

**Affected:** apps on 2.0.0-beta.24 or earlier that call `link_back`.

`link_back` put the request's `Referer` header into a link without a check. A page on another site
that links to your app could choose where the "Back" link of your page leads, for example to a copy
of your sign-in page. The redirect fix in beta.24
([GHSA-2rf3-3xfm-hcvj](https://github.com/amberframework/amber/security/advisories/GHSA-2rf3-3xfm-hcvj))
did not cover this helper.

`link_back` now links only to a page on the request's own host, and to `#` otherwise.

**If you can't update yet,** replace `link_back` with `link_to` and a page you choose.

Advisory: "Amber's `link_back` links to a `Referer` on another site", on the
[advisories page](https://github.com/amberframework/amber/security/advisories).

## Added

- `link_back(allow_other_host: true)` links back to a page on another host.
- `Amber::Controller::Error#request_id` gives your own error page the id that is in the log. The
  [security guide](docs/guides/security.md#keep-error-details-in-the-log) has an example.
- `Amber::Schema::MalformedBodyError` is what a registered body parser raises for a malformed body.
- `Amber::Support::LoggedException` is documented. Its `original` is the exception that was raised.

## Changed

- While a request body is read, only a fault of the client's bytes is a 400. Any other exception, such
  as an upload that can't be stored, is a logged 500 with the fixed text.
- A body that can't be read (broken chunks, a lost connection, corrupt compressed bytes) answers 400
  "The request body could not be read" with a request id. Several of these cases answered 500.
- A JSON body with a raw NUL byte answers 400. A schema route also answers 400 for a JSON body that is
  not UTF-8.
- `redirect_back` without a `fallback_location` answers 400 for a `Referer` that the HTTP standard
  doesn't allow, such as one that is no URL. It answered 500.
- Text from a request is escaped before it reaches the error log, so a line break in it can't add a
  false log line.
- The log line for a 5xx ends with `Request ID:` and the id.
- `Amber::HTTP2::Client` raises `InvalidResponseError` for an HTTP/1.1 response whose headers it can't
  read. A connection that the server closes partway through the headers is a `ConnectionLostError`, and
  the message says what had arrived. The client now also reads `Transfer-Encoding: Chunked` in any case.
- Installing Amber downloads fewer files: 1,827 (19 MB) instead of 85,283 (610 MB), measured on
  December 23, 2026. The raw benchmark results are now an archive on the beta.24 release.

The [changelog](CHANGELOG.md) lists every change.

## Upgrade notes

### Schemas that inherit from another schema

Such a schema now refuses what its parent refuses. Look at each class that the program above prints:

- Lines that repeat the parent's fields can go. They still work.
- Remove repeated `validate`, `validates`, `validates_if`, `requires_together` and `requires_one_of` lines. They run
  twice and report their error twice.
- This holds for `response_schema` too. An answer that lacks a field the parent requires, or has a key
  that a closed parent does not know, was a 200 and is now a 500 `response_schema_mismatch`.
- Declare a field again without `required: true` if the subclass may leave it out.
- Add `additional_properties true` to a subclass that takes unknown keys under a closed parent.
- The subclass also serves the parent's content types. A `content_type` line adds to them.
- Code that read a class variable of a schema, such as `@@fields`, no longer compiles. Call the class
  method of the same name, such as `fields`.

The [schema guide](docs/guides/schema-api.md#inherit-from-another-schema) has the rules and an example.

### Error pages

- Set `AMBER_ENV` on every server that others can reach. Amber runs in development without it, and
  development pages show the exception.
- A client that read the message of a 500 now gets the fixed text and a request id. Raise
  `Amber::Exceptions::BadRequest` or `Forbidden` for a text the client should see.
- The rule covers `test` too. A spec that checked the message of a 500 checks the status, or the log
  with `Log.capture`.
- Your own `internal_server_error` works as before. If it prints `@ex.message`, show `request_id` in
  its place.
- If your app replaced the private `response_format` of `Amber::Controller::Error`, define
  `internal_server_error` as well. The 500 page no longer goes through `response_format`.
- A schema answer of 500 or above has the fixed text in `errors[0].message` and the id in
  `meta.request_id`. `code` and `field` stay.
- The text of a 400 for a malformed multipart body ends in a request id. The detail is in the log.

### Outgoing requests

- Code that rescues `ConnectionLostError` from `Amber::HTTP2::Client` for an unreadable HTTP/1.1 answer
  rescues `InvalidResponseError` as well.

### Links and redirects back

- `link_back` gives `#` for a visitor who came from another host, a subdomain included. Pass
  `allow_other_host: true` where you want a link back to other sites.
- Behind a proxy, pass the public `Host` on to Amber, because the `Referer` is compared with it.
- Give each `redirect_back` a `fallback_location`. Without one, a missing `Referer` answers 500 and a
  malformed one 400. The 400 is `Amber::Exceptions::Controller::MalformedReferer`, and a `rescue` of
  `Amber::Exceptions::Controller::Redirect` still catches it.

### Registered body parsers

This part is for apps that call `ParserRegistry.register_body_parser`. Until now an exception of the
parser's library was a 400. Now it is a 500 unless Amber knows it, so say when the body is malformed:

```crystal
require "mica/xml/fields"

Amber::Schema::Parser::ParserRegistry.register_body_parser("application/xml") do |body|
  Mica::XML::Fields.read(body)
rescue error : Mica::Error
  raise Amber::Schema::MalformedBodyError.new(error.message, cause: error)
end
```

- Rescue the syntax error of the library you use, here `Mica::Error`. The client gets "Malformed
  request body" and a request id, and the message goes to the log.
- To send a text of your own, raise `Amber::Schema::RequestParseError` with it.
- `JSON::ParseException`, `XML::Error` and the errors of `Compress::Gzip`, `Compress::Zlib` and
  `Compress::Deflate` need no rescue. `ArgumentError` and `IO::EOFError` do.
- `JSONParser.parse_string` raises `Amber::Schema::MalformedBodyError` for malformed JSON. It raised
  `Amber::Schema::SchemaDefinitionError`.

The [schema guide](docs/guides/schema-api.md#opt-in-request-body-parsers) lists every case.

### Clients and logs

- A client that sends JSON in another encoding than UTF-8, such as Latin-1, to a schema route gets a
  400. It sends UTF-8 instead.
- A log backend that looks at the class of an exception adds one line, because an exception whose
  message holds a control character is logged as a `LoggedException`:
  `exception = exception.original if exception.is_a?(Amber::Support::LoggedException)`.
  The messages of `original` are as they were raised, so escape them before you write them.

### Update the version

From beta.24, change the Amber line in `shard.yml` and update the lock:

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.25
```

```bash
minecart update amber
minecart install --frozen
```

Commit both files. From an older release, follow the
[beta.24](RELEASE_NOTES_V2_BETA24.md#upgrade-notes) and
[beta.23](RELEASE_NOTES_V2_BETA23.md#upgrade-notes) upgrade notes first.

### Apps with Grant

Move Grant to [0.32.4](https://github.com/crimson-knight/grant/releases/tag/v0.32.4) with
`version: "0.32.4"`. If your app requires `grant/adapter/sqlite/grant_engine`, read
[its notes](https://github.com/crimson-knight/grant/releases/tag/v0.32.4) before you update: Grant 0.32.4
repairs a fault in Grant's own SQLite engine that could lose saved rows when two programs, processes or
threads use one file. Stop every program that uses the file, move them all, and only then start them again.

Its commit is `1fddc9ec90276841046c1018e082a76b46e933fc`, and its checksum in `shard.lock` is
`sha256-v2:a7fc22955eb4e8995c86645d8058f112fc40fd1ddef96eaec9490744ee775672`.

## Pinned dependencies

| Dependency | Version |
|---|---|
| Crystal | `>= 1.22.0, < 2.0` |
| Beryl | 0.2.10 |
| Mica | 0.10.6 |

Beryl 0.2.10 has three published notices (two medium, one low), fixed in 0.2.14. Amber's servers do not
reach them. Outgoing TLS connections, `Amber::HTTP2::Client` and the mailer, can. The next release moves
Amber, Grant and asset_pipeline together.

`shard.lock` holds the checksum of each. Grant 0.32.4 and asset_pipeline 0.44.2 pin the same versions of
Beryl and Mica, so one app can use them all.

## Verification

```text
Tag: v2.0.0-beta.25
Commit: 2ed73c3edef6b22f0e4c5fabeaa21948f5f79c48
Tree: c5e5d98c59c0d4075a103a41ff029c3f8e754e6f
Tarball: amber-2.0.0-beta.25.tar.gz
SHA256: 860a673f72e6b91c2e384e06850f258939bc97b6c0c9e90fdff9552b8b04132e
```
