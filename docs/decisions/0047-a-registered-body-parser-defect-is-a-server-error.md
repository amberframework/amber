# 0047. While a body is read, only a fault in the client's bytes is a 400

Date: 2026-12-15. Pull request: #2104. Issue: #2008 (with #2007 and #2009).

Changed 2026-12-23: one rule replaced the list of classes that counted as defects. The last section says what it replaced.

## What was chosen
While Amber reads a request body, the answer is 400 only for a fault known to come from the client's bytes:

- Amber's own parse and limit errors: `Amber::Schema::RequestParseError` (CBOR and COSE errors included) and `Amber::Exceptions::BadRequest`. Their messages go to the client as they are.
- A body that cannot be read: an `IO::Error` or a `Compress::*::Error` that reading the request body raised. That covers malformed chunks, a body that ends early, a lost connection and corrupt compressed bytes. The client gets "The request body could not be read" and a request id. An `IO::Error` of a file, such as Amber's own copy of an upload, is the server's.
- A syntax error of a format Amber reads: `JSON::ParseException`, `XML::Error`, `MIME::Multipart::Error`, `HTTP::FormData::Error` and every `Compress::*::Error`. The client gets "Malformed request body" or "The multipart body is malformed", and a request id. An `ArgumentError` or `InvalidByteSequenceError` that the standard library's header reader raises for the headers of a part counts too.
- `InvalidByteSequenceError` from a registered parser, when the body it was given is not UTF-8. Amber checks the whole body, the unread rest included. With a valid body, or one whose rest cannot be read, the same class is a 500.
- `Amber::Schema::MalformedBodyError`, the class a registered body parser raises to say that the body is malformed. `JSONParser.parse_string` raises it for text that is not JSON. The client gets "Malformed request body" and a request id.

Subclasses count. A cause does not, with one exception: when an exception was caused by the failure to read the body, that failure decides.

A raw NUL in a JSON body is a syntax error wherever it stands. Crystal's lexer takes it for the end of the input, so `JSONRequestObject.pull_parser`, which every JSON path uses, looks for it first.

A JSON body that is not UTF-8 is malformed too (RFC 8259 section 8.1), wherever the invalid byte stands. Every JSON path refuses it before it parses. A schema route accepted such a byte inside a string until 2026-12-24, and a `pattern` then failed on it with a 500.

The block of `Multipart.each_part` stands outside the rule: what it raises is its own and goes on unchanged, except a failed read of the body.

Everything else is a fault of the server. It is raised as it is, and `Amber::Pipe::Error` answers it with 500, the fixed text and a request id, and logs it once. That covers a key provider that fails (`COSE::KeyProviderError`), every database error, a broken schema definition, an `IO::Error` of a type's `after_initialize`, and every other exception of a registered parser. `HTTP::Server::ClientError` passes through untouched.

The rule stands in one place, `Amber::Support::RefusedBody`. JSON, forms, multipart, CBOR, COSE, schemas and registered parsers use it, with and without a `Content-Length`.

## Why
A 400 tells the client that its body is malformed. Turning a parser bug, a database that is down or a failed key service into a 400 blames the client and hides the fault from the operator (#1957 was the same shape in the request head reader).

A list of the classes that count as server faults can never be complete: an application derives its own errors from a library's. A list of the client's faults can be, because Amber knows which formats it reads. An exception that nobody planned for is then a 500 with an id, which an operator can find in the log.

A failed read cannot be told from a parser's own I/O by class: the HTTP/1.1 chunked reader raises a plain `IO::Error` for malformed framing ("Invalid HTTP chunked content: invalid chunk line"), the same class a reset socket raises. `BoundedIO` remembers the exception that reading the body raised, so the two can be told apart. A reset connection has no client left to answer, so it may share the 400 of malformed framing.

## Evidence
`spec/amber/schema/body_fault_spec.cr` holds the rule as two tables: each class with a subclass of it, against the status, the text and the log line, for a registered parser and for every way Amber reads a body. `spec/amber/router/parsers/bounded_io_spec.cr` holds the failure the reader remembers, and `spec/amber/schema/server_fault_passthrough_spec.cr` the decoders.

## Rejected
- `InvalidByteSequenceError` as one more syntax error: a parser also reads files and answers of other services, and the class does not say whose text was broken. Checking the body costs one pass over its bytes, for registered parsers only.
- Keeping every exception a 400: a parser bug or a dead key service is reported to the client as its fault and never logged as a server error.
- A list of defects (`NilAssertionError`, `KeyError` and five more) and of database libraries by the first part of the class name, with a 400 for the rest: the choice until 2026-12-23. `class ShopStoreError < DB::Error` was a 400, and so was a failed key provider inside a registered parser.
- Every `IO::Error` other than `IO::EOFError` is the server's: a client's malformed framing raises a plain `IO::Error`, so it would be answered with 500.
- Counting an exception by its cause: a database library may wrap a JSON error of its own.

## What would change it
A body reader that raises a class of its own for a failed connection would replace the failure that `BoundedIO` remembers.

## Changed on 2026-12-23

Until then a registered parser could raise any error of its library for a malformed body, and the client got its message with a 400. That text can name a host, a path or a database user. A parser now rescues its library's syntax error and raises `MalformedBodyError`, or `RequestParseError` when it has a text for the client.

These became a 500: every other exception of a registered parser, `ArgumentError` and an `IO::EOFError` of its own included; a `SchemaDefinitionError`; an `IO::Error` of a CBOR type's `after_initialize`; and a failure to store an upload during a schema's multipart parse.

These became a 400: corrupt compressed bytes, and a body without a schema that cannot be read. `JSONParser.parse_string` raised a `SchemaDefinitionError` for malformed text; it now raises `MalformedBodyError`, so a registered parser that calls it still answers 400.
