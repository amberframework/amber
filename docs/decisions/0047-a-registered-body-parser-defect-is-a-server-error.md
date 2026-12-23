# 0047. A registered body parser's defect is a server error, its parse failure a 400

Date: 2026-12-15. Pull request: #2104. Issue: #2008 (with #2007 and #2009).


Changed 2026-12-23: the 400 no longer carries the parser's message, and the server's own I/O and database errors are a 500. See the last section.

## What was chosen
`ParserRegistry.parse_with_registered_parser` answers a parser's failure to parse with 400 `invalid_request_body`, as before, except for two kinds of error, which it raises as they are so `Amber::Pipe::Error` answers them as a server error and logs them:

- the stdlib classes Amber treats as a defect in the parser: `NilAssertionError`, `IndexError`, `KeyError`, `TypeCastError`, `OverflowError`, `DivisionByZeroError` and `NotImplementedError`. Code can raise `KeyError` or `IndexError` for a field the client left out (`hash["name"]`), so a parser that finds a field missing or malformed raises its own error for it, which stays a 400;
- `COSE::KeyProviderError`, which COSE decryption raises when the app's `KeyProvider#resolve` fails (a key service that is down), with the provider's error as its cause.

Every `IO::Error` from reading the body stays a 400, and so does an `IO::Error` from I/O a registered parser does on its own (a lookup in a service it calls) or from a CBOR type's `after_initialize`: by class it cannot be told apart from a body read. `RequestParseError` and `HTTP::Server::ClientError` still pass through untouched, and `Amber::Exceptions::BadRequest` (a limit) still becomes its 400.

`ParserRegistry.parse_request_once`, which wraps every other error as `SchemaDefinitionError` (answered as a 400 by the controller), raises the same two kinds as they are (`server_fault?`). That covers the JSON, form and query paths and the fallback reader too: none of them calls code that raises those classes for a client's body.

The same rule holds for Amber's own readers in this pull request: CBOR and COSE decoding raise their own `DecodeError` / `COSE::Error` for faults in the client's bytes and for an `IO::Error` while reading them, and nothing else is rewrapped; the multipart reader answers 400 for `HTTP::FormData::Error`, `MIME::Multipart::Error` and `IO::EOFError`, and for an `ArgumentError` from the stdlib header reader or `Part.new` (`size=bogus`), but raises an `ArgumentError` from the caller's block as it is.

## Why
A 400 tells the client its body is malformed and logs nothing as a server error. Turning a parser bug or a failed key service into a 400 blames the client and hides the fault from the operator (#1957 was the same shape in the request head reader). A registered parser has no error class of its own to raise: the documented example (`Mica::XML::Fields.read`) raises Mica's errors for malformed XML, so naming one "parse error" class would turn every existing XML reader's malformed-body answer into a 500. Naming the classes Amber treats as defects keeps those readers working and still separates a bug from bad input.

A body read cannot tell the client's fault from the connection's by class: the HTTP/1.1 chunked reader raises a plain `IO::Error` for malformed framing ("Invalid HTTP chunked content: invalid chunk line"), the same class a reset socket raises. Bad framing is the client's fault and must stay a 400, and a reset connection has no client left to answer, so every `IO::Error` from the body is answered as the client's. The key provider is the only other I/O in these paths, so its failure gets its own class.

## Evidence
`spec/amber/schema/server_fault_passthrough_spec.cr`: on the parent commit a parser that raises `NilAssertionError` and a COSE key provider that raises `IO::Error` each come back as a 400 parse error; on this change each is raised as the server's error, and so is each of the other six classes, while a parser's own parse error, a body with bad chunked framing (JSON, CBOR, COSE and a registered parser), an early end of the body, a truncated COSE message and malformed CBOR keep their 400 and message.

## Rejected
- Only `RequestParseError` and `BadRequest` mean "malformed": every registered parser that raises its own library's error (the documented Mica XML reader) would answer malformed bodies with 500.
- Every `IO::Error` other than `IO::EOFError` is the server's (the first draft of this pull request): a client's malformed chunked framing raises a plain `IO::Error`, so it would be answered with 500.
- Keeping every exception a 400 (the old contract): a parser bug or a dead key service is reported to the client as its fault and never logged as a server error.

## What would change it
A body parser interface with its own error type that registered parsers are required to raise for malformed input, or a body reader that raises a distinct class for a failed connection.

## Changed on 2026-12-23

The 400 used to send the message of whatever exception a registered parser raised. That text can name a host, a path or a database user. Two things changed:

- The 400 says "Malformed request body" or "The request body could not be read", and a request id. The exception goes to the log with the same id. Development still shows the message. A parser that has a text for the client, such as the line and column of a mistake, raises `RequestParseError` with it.
- An `IO::Error` counts as the client's only when reading the request body raised it. `BoundedIO` remembers that error, so it can now be told apart from the parser's own I/O, which is a 500. So are an error of a database library (`DB`, `PQ`, `PG`, `SQLite3`, `MySql` and `Grant` by the first part of the class name) and an exception caused by one of these. An `IO::EOFError` stays a 400, because a parser raises it for a body that ends early.

`parse_request_once` no longer turns an unknown exception into a 400. A failure to store an upload during a schema's multipart parse is a 500, as it already was without a schema.

`spec/amber/schema/body_fault_spec.cr` holds these cases.
