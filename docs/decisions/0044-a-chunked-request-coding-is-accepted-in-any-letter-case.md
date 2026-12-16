# 0044. A chunked request coding is accepted in any letter case

Date: 2026-12-15. Pull request: #2102. Issue: #1979.

## What was chosen
An HTTP/1 request whose Transfer-Encoding field value is `chunked` in any letter case (`Chunked`, `CHUNKED`, `cHuNkEd`, with or without outer SP and HTAB) is read as a chunked body, as lowercase `chunked` always was. `Amber::Server::RequestHeadIO` gives such a field line the lowercase name in a private copy before Crystal's parser reads it, so the handler sees `Transfer-Encoding: chunked`. Every other value is left to Crystal, which answers 501 Not Implemented and closes: `gzip`, `identity`, an empty value, `chunked;x=1`, a longer or shorter name (`Chunkedx`, `chunke`), and any list (`Chunked, gzip`, `gzip, Chunked`, two `chunked` lines). `CHUNKED` next to a Content-Length is refused with 400, as `chunked` is.

## Why
RFC 9112 section 7 says "All transfer-coding names are case-insensitive", so `Chunked` names the chunked coding. Crystal's parser compares the joined value with `chunked` byte for byte (stdlib `src/http/common.cr:40-49`) and answers 501 for any other spelling, which refuses a conforming request (#1644, then #1979). Accepting it is also the framing an intermediary that follows the RFC uses for the same bytes, so Amber and that intermediary agree on where the body ends. The response side already compares coding names in any case (`SlotResponse#transfer_coding_framing`, through `Amber::Support::FieldList.same_token?`).

The trade weighed: a front end that ignores an odd-case Transfer-Encoding and sends no Content-Length would forward the bytes as a request with no body, and Amber now reads a chunked body there, where it answered 501 and closed before. RFC 9112 sections 6.1 and 7 put that misreading on the front end, and common proxies compare the coding name in any case. A front end that ignores the odd-case coding but frames by a Content-Length still gets the connection closed, because Amber refuses Transfer-Encoding with Content-Length (400). The field name is compared in any case too (RFC 9110 section 5.1).

Only the exact single name is rewritten. Anything else still reaches Crystal unchanged, so the 501 refusals and the Content-Length conflict refusal stay where they were, and no list parsing is added to the request head.

## Evidence
`spec/amber/server/rfc_9112_spec.cr` "RFC 9112 §§6.1 and 7 request Transfer-Encoding": `chunked`, `Chunked`, `CHUNKED` and ` \tcHuNkEd\t ` each decode `abc`, dispatch once, show `chunked` to the handler and keep the connection for the next request; on the parent commit the three capitalized forms answer 501 (pull request Testing section). The eight refused values answer exactly 501 with close and zero calls on both commits.

## Rejected
- Keeping 501 for `Chunked` and `CHUNKED`, and documenting it: a server may refuse a coding it does not implement, but `Chunked` is the chunked coding, which Amber implements; the refusal would be a conformance defect kept on purpose.
- Lowercasing every Transfer-Encoding value: it would turn `GZIP, Chunked` into `gzip, chunked`, which Crystal still refuses, so it changes nothing for those values while rewriting more of the client's bytes.
- Parsing the request's Transfer-Encoding list in Amber (with `Amber::Support::FieldList`) to accept codings Crystal refuses: Amber decodes no request coding other than chunked, so every such list ends in 501 either way.

## What would change it
Amber decoding a request transfer coding other than chunked (then the list is parsed in Amber), or a Crystal release whose parser compares the name in any case (then the rewrite is removed for that release).
