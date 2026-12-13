# frozen_string_literal: true

# Cite examples by a unique title prefix in the table below. Keep the
# dedicated spec files fully covered, including examples added later.
abort "Usage: ruby scripts/rfc_9112_boundaries.rb check|write" unless [%w[check], %w[write]].include?(ARGV)
Dir.chdir(File.expand_path("..", __dir__))
dedicated = %w[spec/amber/server/rfc_9112_spec.cr spec/amber/http2/replayed_io_spec.cr
               spec/amber/server/http1_shutdown_spec.cr spec/amber/http2/protocol_shutdown_spec.cr]
neighbors = %w[spec/amber/http_authority_spec.cr spec/amber/router/constraints/host_spec.cr spec/amber/server/request_loop_spec.cr spec/amber/server/head_response_spec.cr
               spec/amber/http2/tls_http2_spec.cr
               spec/amber/server/upgraded_connection_buffer_spec.cr spec/amber/server/connection_limit_spec.cr]
examples = {}
(dedicated + neighbors).each do |path|
  File.foreach(path).with_index(1) do |line, number|
    next unless line.match?(/^\s*it\b/)

    title = line[/^\s*it "(.+)" do\s*$/, 1]
    next if !title && neighbors.include?(path)
    abort "Expected a named example at #{path}:#{number}" unless title
    examples[[path, number]] = title
  end
end

cited = {}
template = DATA.read
template.lines.drop(2).each do |row|
  # Keep both outside delimiters. The default split discards trailing
  # empty cells, making an extra empty column look like a valid row.
  cells = row.strip.split("|", -1)
  unless cells.size == 8 && cells.first.empty? && cells.last.empty? &&
         cells[4, 3].all? { |cell| cell.match?(/\[\[.+?\]\]/) }
    abort "Each boundary cell needs a spec reference in #{row}"
  end
  abort "Missing RFC 9112 input, range or source in #{row}" if cells[1, 3].any? { |cell| cell.strip.empty? }
end
table = template.gsub(/\[\[(.+?)\]\]/) do
  prefix = Regexp.last_match(1)
  matches = examples.select { |_, title| title.start_with?(prefix) }
  abort "Expected one spec for #{prefix.inspect}, found #{matches.size}" unless matches.size == 1
  (path, number), title = matches.first
  cited[[path, number]] = true
  "[#{path}:#{number}](../#{path}#L#{number} \"#{title}\")"
end
missing = examples.reject { |key, _| cited[key] || neighbors.include?(key.first) }
abort "Missing RFC 9112 boundary rows for #{missing.values.join(', ')}" unless missing.empty?

# Count only the seven-column feature tables. The generated edge cases
# have a different header and do not add any features to the map.
def coverage_summary(document)
  counts = {"yes" => 0, "partial" => 0, "no" => 0, "n/a" => 0}
  in_features = false
  document.each_line.with_index(1) do |line, number|
    if line.start_with?("| Feature |")
      in_features = true
    elsif !line.start_with?("|")
      in_features = false
    elsif in_features && !line.start_with?("|---")
      # An escaped pipe inside a code sample belongs to the cell.
      cells = line.chomp.split(/(?<!\\)\|/, -1)
      status = cells[6].to_s.strip[/\A(?:yes|partial|no|n\/a)(?=\z|[ :,(])/]
      abort "Invalid Boundary-tested value on line #{number}" unless cells.size == 9 && status

      counts[status] += 1
    end
  end

  total = counts.values.sum
  listed = document.scan(/^- \[.+\]\(#[^ ]+\) \((\d+) rows?\)$/).sum { |match| match.first.to_i }
  abort "RFC map feature total disagrees with Contents" unless total.positive? && total == listed

  "#{total} rows: " + counts.map { |key, count| "#{count} #{key}" }.join(", ") + "."
end

path = "docs/rfc-map.md"
original = File.read(path)
opening = "<!-- BEGIN RFC 9112 boundaries -->"
closing = "<!-- END RFC 9112 boundaries -->"
region = /^#{Regexp.escape(opening)}\n.*?^#{Regexp.escape(closing)}$/m
# Check each marker before selecting a region. A second opening could
# otherwise make the replacement span unrelated prose.
unless original.scan(opening).size == 1 && original.scan(closing).size == 1 && original.match?(region)
  abort "Expected one RFC 9112 boundary table"
end
updated = original.sub(region) { "#{opening}\n#{table}#{closing}" }
summary = /^\d+ rows: \d+ yes, \d+ partial, \d+ no, \d+ n\/a\.$/
abort "Expected one RFC map counts line" unless updated.scan(summary).size == 1
counted = updated.sub(summary, coverage_summary(updated))
if ARGV.first == "write"
  File.write(path, counted)
elsif counted != updated
  abort "Stale RFC map counts. Run ruby scripts/rfc_9112_boundaries.rb write"
elsif original != updated
  abort "Stale RFC 9112 boundaries. Run ruby scripts/rfc_9112_boundaries.rb write"
end
puts "#{table.lines.size - 2} RFC 9112 rows, #{cited.size} distinct spec references"

__END__
| Input | Valid range | Source of the limit | Smallest valid | Largest valid | One step outside each, and the exact error asserted |
|---|---|---|---|---|---|
| Method and version | Token with HTTP/1.0 or 1.1 | RFC 9112 §§2.3, 3, 3.1 | GET on 1.0 [[accepts HTTP/1.0]] | M-SEARCH on 1.1 [[accepts HTTP/1.0]] | Missing method or version, G(T, 0.9 and 2.0 give 400 Bad Request and close [[refuses #{line.inspect}]] |
| Target bytes | Visible ASCII | RFC 9112 §3.2 | ! (0x21) [[accepts HTTP/1.0]] | ~ (0x7E) [[accepts HTTP/1.0]] | Empty target, NUL, 0x1F and DEL give 400 Bad Request and close [[refuses #{line.inspect}]] |
| Host count | One on HTTP/1.1, zero or one on HTTP/1.0 | RFC 9112 §3.2 | Omitted on HTTP/1.0 [[allows zero or one]] | One on HTTP/1.0 [[allows zero or one]] and HTTP/1.1 [[accepts a single name]] | Omitted on HTTP/1.1 even with an absolute target [[requires Host]], repeated or invalid on HTTP/1.0 [[refuses repeated or invalid]] or HTTP/1.1 [[rejects #{host.inspect}]] gives 400 Bad Request, close and zero calls |
| Host name and IPv6 | Registered name, IPv4 or bracketed IPv6 | RFC 3986 §3.2.2 | x [[accepts a single name]] | No separate length bound. Encoded names, IPv4 and [::1] fit the field limit [[accepts a single name]] | Empty, bad escapes, user info, path, bad brackets, bare IPv6 or zone ID give 400 Bad Request and close [[rejects #{host.inspect}]] |
| IPvFuture | Hexadecimal version, dot and nonempty address | RFC 3986 §3.2.2 | [v1.a] dispatches once [[dispatches the shortest]] | No separate upper bound. [v1.a:b] passes [[accepts a single name]] | [v1.], [v12.], [v.ab], [vg.a] [[refuses IPvFuture]] and [v.a] [[rejects #{host.inspect}]] give 400 Bad Request, close and zero calls |
| Host whitespace | Outer SP and HTAB | RFC 9112 §§3.2, 5.1 and RFC 9110 §5.6.3 | None [[accepts a single name]] | Mixed outer padding [[accepts outer SP]] | Blank, internal SP or HTAB, backspace, vertical tab, form feed, bare CR and padded duplicates give 400 Bad Request and close [[refuses #{field.inspect}]] |
| HTTPAuthority.normalized | An original authority, with its empty port omitted | RFC 3986 §§3.2.2–3.2.3 | No port or empty port [[preserves an omitted port]] and zero [[preserves ports 0]] | 65535 [[preserves ports 0]] | Returns nil for 65536 [[refuses normalization above]], missing hosts and extra delimiters [[refuses normalization for extra]]. |
| HTTPAuthority.hostname | The exact hostname without brackets or port | RFC 9110 §7.2 and RFC 3986 §3.2 | No port or empty port [[extracts DNS names and]] and zero [[extracts the hostname with ports]] | 65535 [[extracts the hostname with ports]] | Returns nil for 65536 [[returns no hostname above]], missing hosts and extra delimiters [[returns no hostname for extra]]. |
| HTTPAuthority.valid_connect_target? | A destination with an explicit TCP service port | RFC 9110 §9.3.6 and the Amber service port range | Port 1 [[accepts both endpoints for DNS]] | 65535 [[accepts both endpoints for DNS]] | Returns false for 0 or 65536 [[refuses CONNECT service ports]], missing or empty port [[requires explicit CONNECT]], extra delimiter or missing host [[refuses CONNECT extra delimiters]]. |
| Exact host constraint | One valid name, with an optional decimal port or empty delimiter | RFC 9110 §7.2 and RFC 3986 §§3.2.2–3.2.3 | No port, empty port and 0 match on direct calls [[matches a direct request]] | 65535 on DNS or bracketed IPv6 matches only the complete hostname [[matches a direct request]] | Missing field [[does not match when no host header]], two field lines [[refuses repeated Host fields]], negative, 65536, nondecimal or extra delimiter [[refuses invalid direct authority]] return false. |
| Asterisk-form | The entire target `*` requires case-sensitive OPTIONS | RFC 9112 §3.2.4 | Server-wide OPTIONS [[dispatches a server-wide OPTIONS request]] | The same single method. An ordinary path can contain an asterisk [[retains the asterisk inside]] | A missing method [[refuses an asterisk without a method]], a missing target [[refuses OPTIONS without a target]] and other methods [[refuses a server-wide asterisk for]] give 400 and close before dispatch. HEAD omits the body [[refuses a HEAD asterisk]]. |
| CONNECT authority-form | A nonempty host and a single explicit TCP destination port from 1 through 65535 | RFC 9112 §3.2.3 and RFC 9110 §9.3.6. Amber excludes port 0, reserved in the IANA service registry. | 1 on a DNS name and IPv6 [[accepts a CONNECT destination]] | 65535 on either destination [[accepts a CONNECT destination]] | A missing or empty port, 0, 65536, extra delimiter or nondecimal value [[refuses an invalid CONNECT destination]], invalid host or form [[refuses an invalid CONNECT host]] and missing HTTP/1.1 Host [[requires a Host field even]] give 400 Bad Request and close with zero dispatches. |
| Authority source | Validate the supplied field, use the absolute URI for routing | RFC 9112 §§3.2, 3.2.2 | Omitted field on HTTP/1.0 with an absolute target [[takes the last legal port]] | One matching, conflicting or padded field [[routes by the absolute]] [[matches the target path]] | Missing on HTTP/1.1 [[requires Host]], duplicate, blank on HTTP or invalid fields [[still checks the supplied]] give 400 Bad Request and close even with a valid target. Origin, asterisk and CONNECT controls retain their field [[keeps Host on origin]]. |
| Absolute URI host and port | Valid authority in an HTTP or HTTPS target | RFC 9110 §§4.2.1, 4.2.2 and RFC 3986 §3.2 | Omitted or empty URI port [[keeps the absolute target name]] [[clears a supplied port]]. Port 0 [[routes by the absolute]]. | Bracketed IPv6 with port 65535 [[takes the last legal port]] | Empty HTTP host, malformed escape, port 65536, larger overflow or a nondecimal port yields 400 Bad Request and close with zero handler calls [[refuses an invalid absolute]]. |
| Absolute URI routing | Route by the path and preserve query and URL | RFC 9112 §§3.2.2, 3.3 and RFC 3986 §4.3 | Empty HTTP path resolves to / [[keeps the absolute target name]]. A non-HTTP URI without authority uses an empty Host [[uses an empty authority]]. | Path and query on a host-constrained route [[matches the target path]]. Escaped name and path [[preserves an escaped]]. | Missing or invalid scheme, missing HTTP authority and a fragment yield 400 Bad Request and close [[refuses an invalid absolute]]. |
| Host delivered to the handler | Authority without outer SP or HTAB, including split input | RFC 9112 §§3.2, 5.1 and RFC 9110 §5.5 | Trim to x [[accepts outer SP]]. Port 0 survives a split field, the body stays intact and the next authority is independent [[keeps a split Host]]. | Exact route on 1.0 then IPv6 port 65535 on 1.1 with either deadline setting [[routes the validated Host]]. A padded 16384-byte field still reaches the handler as x [[counts every raw Host]]. | One more byte gives 431 Request Header Fields Too Large and close [[counts every raw Host]]. Missing on 1.1 [[requires Host]], blank or internal whitespace [[refuses #{field.inspect}]] gives 400 Bad Request and close. |
| Split field value | Validate through the last field line, then deliver the body unchanged | RFC 9112 §§2.2, 5.1, 6.3 | Name followed by SP and HTAB, then x [[checks split Host]] | A second HTAB before x works with or without peek [[checks split Host]] | Missing value or a leading vertical tab, form feed or bare CR gives 400 Bad Request and close [[checks split Host]]. Body bytes resembling that field survive a peek and read. The next valid request runs and the next malformed one gets a final 400 [[checks padding again]] |
| Explicit port | Omitted, empty or decimal 0–65535 | RFC 9110 §7.2, RFC 3986 §3.2.3 and #1642 | Empty and absent select the same host route [[normalizes an omitted]]. 0 [[accepts a single name]] | 65535, including leading zeros [[accepts a single name]] and IPv6 route matching [[routes an IPv6 literal]] | An extra colon after digits gives 400 and close [[refuses a colon after]]. Two colons after a host, an absent host or IPv6 port 65536 yield 400 and close [[rejects a second delimiter]]. -1, +1, 65536 and 655359 give 400 Bad Request and close [[rejects #{host.inspect}]] |
| Content-Length | Unsigned decimal, identical field lines allowed | RFC 9112 §§6.2 and 6.3, RFC 9110 §8.6, Crystal UInt64 ceiling | Omitted, zero or two lines for one byte [[accepts no length]] | 18446744073709551615 remaining before reading [[accepts UInt64]] | Empty, -1, +1, leading vertical tab, form feed or bare CR, suffix, conflicting values and 18446744073709551616 give 400 Bad Request and close [[rejects #{length.inspect}]] |
| Content-Length padding | Only outer SP and HTAB, removed before decimal conversion | RFC 9112 §5.1 and RFC 9110 §5.5 take precedence over the old trailing-space example in #1643 | Zero with padding [[charges the original]] | One with padding or repeated equivalent lines [[accepts outer padding on a decimal]]. Split lines preserve the body [[parses a split padded]]. | Empty, interior padding, vertical tab or form feed yields 400 Bad Request and close [[rejects #{length.inspect}]]. The raw header limit is 16,384 bytes. One more yields 431 Request Header Fields Too Large [[charges the original]]. |
| Padding on a split length | Each padding byte counts toward the parser cap | RFC 9112 §5.1, Crystal header accounting and max_headers_size | Split length retains its body with or without peek [[parses a split padded]] | Configured cap 28. A split line after chomp uses 19 bytes including two padding bytes and a complete Host uses 9 [[charges split length]]. | One additional padding byte gives 431 Request Header Fields Too Large and close with zero handler calls [[refuses one extra split]]. General CRLF counting on the fallback path is separate. |
| Framing fields | At most one framing scheme | RFC 9112 §§6.1, 6.3 | Neither [[accepts no length]] | Chunked alone [[consumes chunked request]] | Both orders, including malformed length after chunked, give 400 Bad Request. gzip, chunked gives 501 Not Implemented. Both close [[signals close on malformed]] |
| Request line with peek | Through 8191 bytes before CRLF | RFC 9112 §3 and Crystal MAX_REQUEST_LINE_SIZE | GET / HTTP/1.0 [[accepts HTTP/1.0]] | 8191 [[accepts the last request]] | Missing version gives 400 Bad Request [[refuses #{line.inspect}]]. 8192 gives 414 URI Too Long and close [[signals close on malformed]], including an invalid target byte [[keeps 414]] |
| Complete field lines with peek | Through 16384 bytes counting CRLF | RFC 9112 §5 and Crystal MAX_HEADERS_SIZE | No fields on 1.0 [[accepts HTTP/1.0]] | 16384 [[accepts the last request]] | Missing Host on 1.1 gives 400 Bad Request [[requires Host]]. 16385 gives 431 Request Header Fields Too Large and close [[signals close on malformed]], including invalid Host whitespace [[keeps 414]] |
| Initial method peek | Replay below five bytes, direct at five | RFC 9112 §§2.2, 5, 6.3 | No peek, split HEAD [[recognizes a split]] | Widths 1–5 accept 16384 and reuse [[accepts 16384]] | At each width, 16385 gives header-only 431 Request Header Fields Too Large [[refuses 16385]]. Missing Host gives header-only 400 Bad Request [[rejects a missing Host]]. Both close with zero calls |
| Replay prefix | Unread prefix before transport | ReplayedIO#peek | Empty prefix and transport give EOF [[reports EOF]] | Last prefix byte leaves transport at position zero [[exposes the remaining]] | Next byte comes from the transport [[exposes the remaining]]. A transport without peek returns nil, then reads E and EOF [[returns to a non-peekable]] |
| First fragment | UInt8 width within supplied bytes | FragmentedRequest and ChainedReader | Zero skips to the remaining data, EOF reads zero [[reads zero bytes]] | 255 bytes through read_utf8 [[keeps the first 255]] | Byte 256 stays in the next fragment [[keeps the first 255]]. A byte beyond the supplied input, including empty input, raises ArgumentError, “First fragment exceeds request size” [[refuses a first fragment]] |
| HEAD refusals | Exact uppercase HEAD followed by SP | RFC 9112 §6.3 item 1 | Contiguous HEAD [[ends the 400]] | Split HEAD [[recognizes a split]] | Bad length, field name or empty Host gives header-only 400 Bad Request and close [[ends the 400]]. HEADX and head keep the error body [[keeps the error body]] |
| HEAD responses | Wire method controls body suppression | RFC 9110 §9.3.2 | Buffered HEAD then GET [[sends the headers of a handler]] | Chunked HEAD [[sends a body too large]] and 503 [[sends a status the server]] | Lowercase head [[keeps the body of a lowercase]] and POST overrides by header [[sends the body of a POST with an X-HTTP]] or query [[sends the body of a POST with _method]] send bodies |
| Unread body | Reuse requires complete consumption | RFC 9112 §§9.3 and 9.6 | Absent [[accepts no length]] | Last fixed byte [[ends the connection with exactly]] or final chunk consumed [[announces closure until]] | One byte left [[ends the connection with exactly]], early EOF [[signals close after EOF]], the unread maximum [[accepts UInt64]] or a missing final read [[announces closure until]] ends reuse with close while buffered. A previous flush keeps its exact bytes [[preserves an earlier flush]]. |
| Client persistence | HTTP/1.1 default, close takes precedence | RFC 9112 §§9.3, 9.6 | No options [[keeps a connection by default]] | Mixed-case close after keep-alive survives reset [[keeps a connection by default]] | Close before keep-alive also stops dispatch after one request [[does not process another]] |
| HTTP/1.0 framing | Keep-alive plus self-delimited response | RFC 9112 §§6.3, 9.3 | Buffered or 204 [[allows a framed]] | One-byte fixed-length flush [[allows a framed]] | Omitted [[ends HTTP/1.0]] or misspelled keep-alive [[requires an exact]] and an early flush without length [[closes after an early]] send close and end reuse |
| HTTP/1.0 reset | Keep-alive must still be present at commitment | RFC 9112 §§9.3, 9.6 | Reset and restore keep-alive [[reuses HTTP/1.0 after]] | One more request dispatches when restored [[reuses HTTP/1.0 after]] | A status reset with no option sends one 400 with close and leaves the next request unread [[announces close when a status]]. A different field name preserves that nomination, drops Keep-Alive and adds close [[preserves nominated fields when]]. |
| Handler options | Whole tokens at commitment | RFC 9110 §7.6.1 and RFC 9112 §9.6 | One close [[stops after sending]] | Mixed-case lists in either order [[stops after sending]] | Replacing close with closex before flush allows reuse [[persists when close]]. Replacing a sent close after flush leaves one dispatch [[stops after sending]] |
| Forced close | One close plus field nominations | RFC 9110 §7.6.1 and RFC 9112 §9.6 | Empty members and repeated close collapse to one [[collapses repeated]] | Repeated lines preserve X-Hop, X-Tail, closex and keep-alivex [[preserves nominations]] | Client close and HTTP/1.0 EOF framing remove the keep-alive option and all Keep-Alive fields. Reuse stops despite post-flush edits [[preserves nominations]]. |
| Handler exception | Error response until headers commit | SlotResponse and RFC 9112 §9.6 | Before flush [[catches raised error]] | Headers sent [[doesn't respond with error]] | Before commitment, 500 Internal Server Error and close [[catches raised error]]. After flush, the sent 200 OK stands [[doesn't respond with error]] |
| Protocol upgrade | 101 hands off the connection, WebSocket opening body must be empty | RFC 9110 §7.8 and RFC 6455 §4.2 | Zero declared bytes reach the app [[hands it to the app]] | 101 releases the connection lease [[counts the 101 on the connection]] or pool slot [[counts the 101 on a pool]] | One declared byte in the WebSocket request gives 400 Bad Request with zero calls [[answers 400 and never calls]] |
| Processor shutdown | Reuse while the processor is running | RFC 9110 §7.6.1 and RFC 9112 §9.6 | Before processing, no bytes read or written [[leaves the first request unread]] | Two queued requests while running [[serves the queued request]] | Shutdown before an explicit flush with or without deadlines [[sends close when the handler]] or buffered close [[keeps field nominations]] sends close with X-Hop and X-Tail and removes Keep-Alive. Shutdown after flush preserves the committed bytes. Both orders leave request two unread and zero connections registered [[serves the queued request]] [[keeps field nominations]]. |
| HTTP/1 shutdown ownership | One signal per processor | HTTP1Shutdown and RequestSlotSource | False until the first close [[keeps shutdown requested]] | A repeated close stays true [[keeps shutdown requested]]. Existing and later sources see the same signal [[reaches both active sources]]. | A different processor and a source without an HTTP/1 owner remain unaffected [[keeps another processor]]. |
| Shutdown during request handling | Existing handlers finish, pending reads end | RFC 9112 §9.6, HTTP1RequestReaders and RequestHeadIO | An active handler can finish reading [[keeps the active handler]] | The first response completes before the next read blocks [[finishes an idle read]] | With and without deadlines, shutdown during a direct, stapled or replayed read skips a buffered request, leaves the writer usable and clears both registries [[finishes an idle read]]. |
| Separate input and output | Interrupt the outstanding read only | RequestLoop#process and RFC 9112 §9.6 | The first read waits with an empty writer [[wakes only the input]] | After one response, a second head waits and the independent writer retains the first response [[wakes only the input]] | Shutdown interrupts each wait, with and without deadlines, for the two-argument call and an existing IO::Stapled. Both registries drain, the writer accepts another write and no additional request runs [[wakes only the input]]. |
| HTTP/1.1 over TLS | Interrupt the connection beneath Beryl while the peer remains connected | RFC 9112 §9.6 and TCPSocketUnder | The first request gets 200 over TLS 1.3 and ALPN http/1.1 [[wakes a blocked HTTP/1.1 TLS]] | An idle TLS read waits after that response with the client still connected [[wakes a blocked HTTP/1.1 TLS]] | Processor close releases the read within the two-second test bound. One dispatch, zero reaper entries, and both underlying sockets stay open until fixture cleanup with either timeout setting [[wakes a blocked HTTP/1.1 TLS]]. |
| Server construction | Apply the configured connection deadlines | DualProtocolServer.new and ConnectionTimeouts.from_seconds | With zero timeout seconds the server has no reaper [[omits the reaper]] | The first configured second [[enables a reaper for the first]] and framework defaults [[creates a reaper for]] enable one | With no enabled setting the reaper is nil [[omits the reaper]]. The constructor introduces no new time limit. |
| Listener close | A single close per server | HTTP::Server#close and DualProtocolServer#close | Before bind [[stops a server with no listening]] | Bound with no client [[closes the listener after]] | A second close raises Exception with exactly “Can't close server, it's already closed” and leaves the server closed [[reports the exact closed-server]]. |
| Admission during shutdown | One pending entry until return or handoff | PendingProtocolReads | Empty before reading [[refuses another detection]] | An already-buffered read keeps its entry until the fiber returns. Repeated stops visit it once [[keeps a pending read registered]]. | Both a buffered result released after stopping [[keeps a pending read registered]] and a new attempt [[refuses another detection]] raise IO::Error with exactly “HTTP protocol selection has stopped”. The new attempt consumes zero bytes. |
| Protocol detection | The listener owns a pending protocol read until handoff | DualProtocolServer#close, RFC 9112 §9.6 and RFC 9113 §3.4 | No bytes yet [[releases an undecided connection]] | One prefix byte [[releases an undecided connection]], the read for the remaining 23 bytes [[stops the second preface read]] and two simultaneous waits without a reaper or limit [[releases all initial waits]] | Server close releases the blocked read and slot while the peer stays open. With and without deadlines the active handler still answers [[hands a selected request]]. |
| Listener handoff | A connection belongs to one phase at a time | DualProtocolServer and HTTP1RequestReaders | Two waiting peers, then EOF from one [[releases EOF and transfers]] | HTTP/1 takes ownership before the handler receives the request [[releases EOF and transfers]] | Closing during that handler lets it finish. On TLS before the first HTTP byte, the connection and reaper counts drop to zero with the peer still connected [[releases a negotiated TLS]]. |
| Deadline selection | Any configured timeout requires the reaper | ConnectionTimeouts#needs_reaper? | All missing or zero, no reaper [[leaves the reaper off]] | One second on the head [[starts with one second]] and each timeout alone [[enables a reaper for each]] | Disabling the last configured second returns false [[leaves the reaper off]]. The predicate adds no time limit. |
| Reader registration | One entry for the connection until return or upgrade | HTTP1RequestReaders | Empty before dispatch [[registers through dispatch]] | Registered during the handler and released at EOF [[registers through dispatch]] or before upgrade [[releases the reader before]] | A 400 response releases its entry. A closed processor leaves the next input untouched and the registry empty [[releases a refused head]]. |
| Concurrent shutdown | One entry per active connection | HTTP1RequestReaders and RFC 9112 §9.6 | No entries, then two blocked reads [[drains two blocked readers]] | Three entries with an active handler, with or without deadlines [[drains two blocked readers]] | Repeated shutdown wakes both readers with their peers open. One entry remains until the handler reads the last byte and sends close. Zero entries remain afterward [[drains two blocked readers]]. |
