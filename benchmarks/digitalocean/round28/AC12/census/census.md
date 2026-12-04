| Owner | Who can hold it | P0 count | P0 bytes | P1 count | P1 bytes | P2 count | P2 bytes |
|---|---|---:|---:|---:|---:|---:|---:|
| Probe wrapper (IO::Memory, IO::Stapled): not in the server | n/a | 2 | 168 | 2 | 168 | 2 | 168 |
| Response object, its Headers and Output (once per connection) | connection | 3 | 336 | 3 | 336 | 3 | 336 |
| Response output buffer, 32 KiB (once per connection, kept while idle) | connection | 1 | 32768 | 1 | 32768 | 1 | 32768 |
| Request line strings (method, target, version) | app-visible | 1 | 30 | 1 | 29 | 1 | 29 |
| Request header storage (Headers hash, entries, names, values) | app-visible | 7 | 277 | 10 | 527 | 10 | 527 |
| Header lookups that build arrays or lowercase copies (Headers#cast, keep_alive?, content_length) | server-internal | 11 | 188 | 13 | 222 | 13 | 222 |
| Response header added by the processor (Connection: keep-alive) | app-visible | 1 | 96 | 1 | 96 | 1 | 96 |
| Body IO (FixedLengthContent) | app-visible | 0 | 0 | 1 | 96 | 1 | 96 |
| Content-Type charset check (MIME::MediaType.parse?) | server-internal | 0 | 0 | 3 | 141 | 3 | 141 |
| HTTP::Request object | app-visible | 1 | 272 | 1 | 272 | 1 | 272 |
| HTTP::Server::Context | app-visible | 1 | 216 | 1 | 216 | 1 | 216 |
| URI and its path string | app-visible | 2 | 110 | 3 | 165 | 3 | 165 |
| Router result (RoutedResult) | app-visible | 1 | 184 | 1 | 184 | 1 | 184 |
| Controller and its filter table | app-visible | 0 | 0 | 3 | 136 | 3 | 136 |
| Content-Type split/downcase in enforce_schema_content_type! | server-internal | 0 | 0 | 4 | 106 | 4 | 106 |
| Body read (ParamBudget and the body string) | app-visible | 0 | 0 | 2 | 294 | 1 | 24 |
| JSON lexer scratch (Lexer, Token, IO::Memory, StringPool) | server-internal | 0 | 0 | 27 | 1183 | 0 | 0 |
| JSON tree (objects, arrays, keys, strings) | app-visible | 0 | 0 | 6 | 531 | 1 | 19 |
| CBOR tree (Amber::Schema::CBOR::Reader) | app-visible | 0 | 0 | 0 | 0 | 21 | 1027 |
| Schema parse and the deep copy (parse_request, JSON::Any#clone) | app-visible | 0 | 0 | 5 | 440 | 4 | 384 |
| merge_request_data (hash and Set of keys) | app-visible | 0 | 0 | 8 | 800 | 8 | 800 |
| Schema Definition built per request (request and response contracts) | server-internal | 0 | 0 | 8 | 368 | 8 | 368 |
| Validation data, coercion and results (LegacyResult, Validator::Context) | server-internal | 0 | 0 | 26 | 1552 | 26 | 1552 |
| The action's own objects (benchmark controller) | app-visible | 0 | 0 | 10 | 874 | 5 | 488 |
| Response encode (to_json, String::Builder, JSON::Builder) | app-visible | 0 | 0 | 5 | 496 | 0 | 0 |
| **Total connection** | | **4** | **33104** | **4** | **33104** | **4** | **33104** |
| **Total app-visible** | | **14** | **1185** | **58** | **5156** | **62** | **4463** |
| **Total server-internal** | | **11** | **188** | **81** | **3572** | **54** | **2389** |
