
# ---- AC9 allocation tracer (appended to the benchmark server without its run block) ----
module AllocationTrace
  class_property? enabled = false
  class_property? inside = false
  class_getter list_of_records = [] of {String, UInt64, Exception::CallStack}

  def self.record(kind : String, size : UInt64) : Nil
    return unless enabled?
    return if inside?
    self.inside = true
    frames = Exception::CallStack.new
    list_of_records << {kind, size, frames}
    self.inside = false
  end
end

module GC
  def self.malloc(size : LibC::SizeT) : Void*
    AllocationTrace.record("malloc", size.to_u64)
    previous_def
  end

  def self.malloc_atomic(size : LibC::SizeT) : Void*
    AllocationTrace.record("atomic", size.to_u64)
    previous_def
  end

  def self.realloc(ptr : Void*, size : LibC::SizeT) : Void*
    AllocationTrace.record("realloc", size.to_u64)
    previous_def
  end
end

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
mode = ARGV[0]? || "trace"
requests.each do |name, bytes|
  2_000.times { processor.process(IO::Memory.new(bytes, false), output) }
  before = GC.stats.total_bytes
  count = 20_000
  count.times { processor.process(IO::Memory.new(bytes, false), output) }
  after = GC.stats.total_bytes
  puts "TOTAL #{name} #{((after - before).to_f / count).round(1)} bytes/request (process() per request, includes one IO::Memory wrapper)"
  next unless mode == "trace"
  AllocationTrace.list_of_records.clear
  AllocationTrace.enabled = true
  processor.process(IO::Memory.new(bytes, false), output)
  AllocationTrace.enabled = false
  records = AllocationTrace.list_of_records.dup
  puts "TRACE #{name} #{records.size} allocations, #{records.sum(&.[1])} bytes"
  records.each do |(kind, size, frames)|
    lines = frames.printable_backtrace rescue ["?"]
    useful = lines.reject { |line| line.includes?("alloc_trace") || line.includes?("src/gc") || line.includes?("GC::") || line.includes?("AllocationTrace") || line.includes?("CallStack") }
    puts "  #{kind} #{size}"
    useful.first(10).each { |line| puts "      #{line}" }
  end
end
