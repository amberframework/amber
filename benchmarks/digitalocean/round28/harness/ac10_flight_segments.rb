# Card AC10. Usage: /usr/bin/ruby ac10_flight_segments.rb tls_handshakes.pcap SERVER_PORT
# Per TLS connection seen from its SYN: the server's payload segments and bytes in its first
# flight (after the ClientHello, before the client's next payload), from tcpdump -nn -r output.
pcap, port = ARGV
conns = {}
IO.popen(["tcpdump", "-nn", "-r", pcap], err: File::NULL).each_line do |line|
  m = line.match(/IP (\S+)\.(\d+) > (\S+)\.(\d+): Flags \[([^\]]*)\].*length (\d+)/) or next
  sport, dport, flags, len = m[2], m[4], m[5], m[6].to_i
  if sport == port then client, from_server = dport, true else client, from_server = sport, false end
  if flags.include?("S") && from_server
    conns[client] = {state: :syn, segs: 0, bytes: 0}; next
  end
  c = conns[client] or next
  next if len == 0
  case c[:state]
  when :syn then c[:state] = :hello unless from_server
  when :hello
    if from_server then c[:segs] += 1; c[:bytes] += len else c[:state] = :done end
  end
end
done = conns.values.select { |c| c[:state] == :done }
hist = done.group_by { |c| c[:segs] }.transform_values(&:size).sort.to_h
bytes = done.group_by { |c| c[:bytes] }.max_by { |_, v| v.size }&.first
puts "connections=#{done.size} segments_histogram=#{hist} typical_flight_bytes=#{bytes}"
