# AC12 census: one request's allocations, by owner, from AC9's allocation trace
# (benchmarks/digitalocean/round28/AC9/allocation-trace/trace-ac9.txt.gz).
# Usage: /usr/bin/ruby census.rb trace-ac9.txt > census.md
def parse(path, cell)
  recs = []; on = false; cur = nil
  File.foreach(path) do |line|
    if line.start_with?("TRACE "); on = line.split[1] == cell; next; end
    on = false if line.start_with?("TOTAL")
    next unless on
    if line =~ /^  (\w+) (\d+)$/
      cur = {kind: $1, size: $2.to_i, frames: []}; recs << cur
    elsif cur && line =~ /in '(.*)'/
      f = $1.sub(/<.*/, ""); cur[:frames] << f unless f.start_with?("__crystal_malloc")
    end
  end
  recs
end
def nm(f); f.split("@").last.sub(/(?<=[a-z_?!=\]])(:[A-Z(~].*)$/, "").gsub(/\(.*?\)/, ""); end
# [owner, visibility, regex over the first 6 cleaned frame names]
RULES = [
  ["Probe wrapper (IO::Memory, IO::Stapled): not in the server", "n/a", /^(__crystal_main|IO::Stapled::new)/],
  ["Response object, its Headers and Output (once per connection)", "connection", /HTTP::Server::Response::new|Response::Output::new|HTTP::Headers::new < HTTP::Server::Response#initialize|Headers#initialize < HTTP::Headers::new < HTTP::Server::Response#initialize/],
  ["Response output buffer, 32 KiB (once per connection, kept while idle)", "connection", /IO::Buffered#out_buffer/],
  ["Request line strings (method, target, version)", "app-visible", /parse_request_line/],
  ["Request header storage (Headers hash, entries, names, values)", "app-visible", /HTTP::parse_header|HTTP::header_name|Headers#unsafe_add|HTTP::Headers::new < HTTP::Request::from_io|Headers#initialize < HTTP::Headers::new < HTTP::Request::from_io/],
  ["Header lookups that build arrays or lowercase copies (Headers#cast, keep_alive?, content_length)", "server-internal", /HTTP::Headers#cast|HTTP::keep_alive\?|Int#to_s < HTTP::Server::Response#content_length/],
  ["Response header added by the processor (Connection: keep-alive)", "app-visible", /HTTP::Headers#\[\]= < HTTP::Server::RequestProcessor/],
  ["Body IO (FixedLengthContent)", "app-visible", /IO::Sized::new/],
  ["Content-Type charset check (MIME::MediaType.parse?)", "server-internal", /MIME::MediaType/],
  ["HTTP::Request object", "app-visible", /HTTP::Request::new/],
  ["HTTP::Server::Context", "app-visible", /HTTP::Server::Context::new/],
  ["URI and its path string", "app-visible", /^URI/],
  ["Router result (RoutedResult)", "app-visible", /Amber::Router::RoutedResult/],
  ["Controller and its filter table", "app-visible", /Amber::Controller::Base::new|Reference::new < Amber::Controller::Base::new/],
  ["Content-Type split/downcase in enforce_schema_content_type!", "server-internal", /enforce_schema_content_type!/],
  ["Body read (ParamBudget and the body string)", "app-visible", /ParamBudget/],
  ["JSON lexer scratch (Lexer, Token, IO::Memory, StringPool)", "server-internal", /JSON::Lexer|JSON::Token::new|StringPool::new|StringPool#initialize|StringPool#rehash|JSON::Parser::new/],
  ["JSON tree (objects, arrays, keys, strings)", "app-visible", /JSON::Parser#parse_|StringPool#get|String#byte_slice/],
  ["CBOR tree (Amber::Schema::CBOR::Reader)", "app-visible", /CBOR::Reader/],
  ["Schema parse and the deep copy (parse_request, JSON::Any#clone)", "app-visible", /ParserRegistry::parse_request|JSON::Any#clone|JSONParser::extract/],
  ["Query params (URI::Params)", "app-visible", /URI::Params::parse/],
  ["merge_request_data (hash and Set of keys)", "app-visible", /merge_request_data|^Set#/],
  ["Schema Definition built per request (request and response contracts)", "server-internal", /Amber::Schema::Definition::new/],
  ["Validation data, coercion and results (LegacyResult, Validator::Context)", "server-internal", /build_validation_data|TypeCoercion|validate_field_constraints|LegacyResult|Validator::Context|^Amber::Schema::Definition#validate/],
  ["The action's own objects (benchmark controller)", "app-visible", /RequestContract#tags|ValidatedController#create/],
  ["Response encode (to_json, String::Builder, JSON::Builder)", "app-visible", /Object#to_json|String::Builder|JSON::Builder/],
]
cells = %w[P0 P1 P2]
table = {}; other = []
cells.each do |cell|
  parse(ARGV[0], cell).each do |r|
    j = r[:frames].map { |f| nm(f) }.reject { |f| f =~ /^(String::new|Pointer|Array|Hash|Slice|GC|__crystal_realloc64|IO::Memory#initialize|IO::Memory::new)/ }.first(6).join(" < ")
    rule = RULES.find { |o| j =~ o[2] }
    unless rule
      other << [cell, r[:size], j]; rule = ["Other", "?", nil]
    end
    t = (table[[rule[0], rule[1]]] ||= {}); v = (t[cell] ||= [0, 0]); v[0] += 1; v[1] += r[:size]
  end
end
puts "| Owner | Who can hold it | " + cells.map { |c| "#{c} count | #{c} bytes" }.join(" | ") + " |"
puts "|---|---|" + cells.map { "---:|---:" }.join("|") + "|"
keys = RULES.map { |o| [o[0], o[1]] } + [["Other", "?"]]
keys.each do |k|
  next unless table[k]
  puts "| #{k[0]} | #{k[1]} | " + cells.map { |c| v = table[k][c] || [0, 0]; "#{v[0]} | #{v[1]}" }.join(" | ") + " |"
end
%w[connection app-visible server-internal].each do |vis|
  sums = cells.map { |c| table.select { |k, _| k[1] == vis }.values.map { |h| h[c] || [0, 0] }.transpose.map(&:sum) rescue [0, 0] }
  puts "| **Total #{vis}** | | " + sums.map { |s| s = [0, 0] if s.empty?; "**#{s[0]}** | **#{s[1]}**" }.join(" | ") + " |"
end
STDERR.puts "UNMATCHED:"; other.each { |o| STDERR.puts o.inspect }
