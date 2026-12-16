# 0047. A registered body parser's defect is a server error, its parse failure a 400

Date: 2026-12-15. Pull request: #2104. Issue: #2008 (with #2007 and #2009).

## What was chosen
`ParserRegistry.parse_with_registered_parser` answers a parser's failure to parse with 400 `invalid_request_body`, as before, except for two kinds of error, which it raises as they are so `Amber::Pipe::Error` answers them as a server error and logs them:

- the stdlib classes that only a defect in the parser raises: `NilAssertionError`, `IndexError`, `KeyError`, `TypeCastError`, `OverflowError`, `DivisionByZeroError` and `NotImplementedError`;
- an `IO::Error` other than `IO::EOFError`, such as a reset connection while the body is read.

`RequestParseError` and `HTTP::Server::ClientError` still pass through untouched, and `Amber::Exceptions::BadRequest` (a limit) still becomes its 400. `IO::EOFError`, a body that ends early, is the client's fault and stays a 400.

`ParserRegistry.parse_request_once`, which wraps every other error as `SchemaDefinitionError` (answered as a 400 by the controller), raises the same two kinds as they are (`server_fault?`), so a CBOR or COSE body whose connection fails reaches `Amber::Pipe::Error` too.

The same rule holds for Amber's own readers in this pull request: CBOR and COSE decoding raise their own `DecodeError` / `COSE::Error` for faults in the client's bytes and nothing else is rewrapped, and the multipart reader answers 400 for `HTTP::FormData::Error`, `MIME::Multipart::Error` and `IO::EOFError`, and for an `ArgumentError` from the stdlib header reader or `Part.new` (`size=bogus`), but raises an `ArgumentError` from the caller's block as it is.

## Why
A 400 tells the client its body is malformed and logs nothing as a server error. Turning a parser bug or a failed connection into a 400 blames the client and hides the fault from the operator (#1957 was the same shape in the request head reader). A registered parser has no error class of its own to raise: the documented example (`Mica::XML::Fields.read`) raises Mica's errors for malformed XML, so naming one "parse error" class would turn every existing XML reader's malformed-body answer into a 500. Naming the classes only a defect raises keeps those readers working and still separates a bug from bad input.

## Evidence
`spec/amber/schema/server_fault_passthrough_spec.cr`: on the parent commit a parser that raises `NilAssertionError`, a body read that raises `IO::Error`, a COSE key provider that raises `IO::Error` and a CBOR body read that raises `IO::Error` each come back as a 400 parse error; on this change each is raised as it is, while a parser's own parse error, an early end of the body, a truncated COSE message and malformed CBOR keep their 400 and message.

## Rejected
- Only `RequestParseError` and `BadRequest` mean "malformed": every registered parser that raises its own library's error (the documented Mica XML reader) would answer malformed bodies with 500.
- Keeping every exception a 400 (the old contract): a parser bug or a dead connection is reported to the client as its fault and never logged as a server error.

## What would change it
A body parser interface with its own error type that registered parsers are required to raise for malformed input.
