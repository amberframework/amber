
# ---- AC9 allocation tracer (appended to the benchmark server without its run block) ----

class DiscardingIO < IO
  def read(slice : Bytes)
    0
  end

  def write(slice : Bytes) : Nil
  end
end

Amber::Schema::COSE.configure(Amber::Benchmarks::SchemaContractHTTP::KEY_PROVIDER)
Amber::Benchmarks::SchemaContractHTTP.install_routes(1_000)
pipeline = Amber::Pipe::Pipeline.new
pipeline.prepare_pipelines
processor = HTTP::Server::RequestProcessor.new(pipeline)

payload = Amber::Benchmarks::SchemaContractHTTP::PAYLOAD
bodies = {
  "P0" => {"GET", "/bench/filler/0/1", nil, Bytes.empty},
  "P1" => {"POST", "/bench/validated", "application/json", payload.to_json.to_slice},
  "P2" => {"POST", "/bench/validated", "application/cbor", Amber::Schema::CBOR.encode(payload)},
}

requests = bodies.transform_values do |(verb, path, media_type, body)|
  head = String.build do |io|
    io << verb << ' ' << path << " HTTP/1.1\r\nHost: 10.0.0.2:41021\r\nUser-Agent: oha/1.14.0\r\nAccept-Encoding: gzip, compress, deflate, br\r\n"
    if media_type
      io << "Content-Type: " << media_type << "\r\nAccept: " << media_type << "\r\nContent-Length: " << body.size << "\r\n"
    else
      io << "Accept: */*\r\n"
    end
    io << "\r\n"
  end
  bytes = Bytes.new(head.bytesize + body.size)
  head.to_slice.copy_to(bytes)
  body.copy_to(bytes + head.bytesize)
  bytes
end

output = DiscardingIO.new
batch = 20_000
rounds = (ARGV[0]? || "10").to_i
names = (ARGV[1]? || "P0 P1 P2").split
names.each do |name|
  single = requests[name]
  stream = Bytes.new(single.size * batch)
  batch.times { |index| single.copy_to(stream + index * single.size) }
  processor.process(IO::Memory.new(stream, false), output) # warm up one keep-alive connection's worth
  started = Time.monotonic
  cpu_started = Process.times
  rounds.times { processor.process(IO::Memory.new(stream, false), output) }
  cpu = Process.times
  elapsed = Time.monotonic - started
  total = rounds * batch
  cpu_ns = ((cpu.utime + cpu.stime) - (cpu_started.utime + cpu_started.stime)) * 1e9 / total
  puts "#{name} #{(elapsed.total_nanoseconds / total).round(1)} ns/req wall #{cpu_ns.round(1)} ns/req cpu"
end
