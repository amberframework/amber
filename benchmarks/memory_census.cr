# Round 28 card AC10: a census of what a benchmark server's memory holds, so the memory each
# held connection costs can be itemized instead of inferred.
#
# Built only with `-Dbenchmark_memory_census` (see `schema_contract_http_server.cr`). On SIGUSR2
# the server collects garbage, then appends one JSON line to the census file:
#
# * `heap`: every object the collector can still reach, counted by Crystal type (the type id
#   is the first word of every class instance) with its size as the collector allocated it.
#   Blocks that carry no type id (byte buffers, array storage, closures) are counted as
#   `untyped` by size class.
# * `beryl_buffers`: the buffer sizes each live Beryl record layer and TLS socket reports.
# * `fibers`: each live fiber's stack, with its resident bytes measured by `mincore`, grouped
#   by fiber name; and on Linux every 8 MiB stack mapping in `/proc/self/smaps`, so stacks
#   held by the stack pool (no live fiber) are counted too.
# * `collector`: `GC.stats` after the collection; `malloc`: glibc's `mallinfo2` on Linux.
# * `smaps_rollup`: the process's Rss, Pss and Anonymous on Linux.
#
# The harness sends the signal at each idle level and divides the change by the connections
# held. Each line carries the label written to the request file beside the census file.
require "json"

lib LibBenchmarkCensusGC
  alias ReachableObjectCallback = (Void*, LibC::SizeT, Void*) -> Void
  alias LockedCallback = Void* -> Void*

  fun enumerate_reachable_objects_inner = GC_enumerate_reachable_objects_inner(callback : ReachableObjectCallback, client_data : Void*) : Void
  fun get_kind_and_size = GC_get_kind_and_size(object : Void*, bytesize : LibC::SizeT*) : LibC::Int
  fun call_with_alloc_lock = GC_call_with_alloc_lock(callback : LockedCallback, client_data : Void*) : Void*
end

lib LibBenchmarkCensusC
  fun mincore(address : Void*, length : LibC::SizeT, vector : UInt8*) : LibC::Int

  {% if flag?(:linux) && flag?(:gnu) %}
    struct Mallinfo2
      arena : LibC::SizeT
      ordblks : LibC::SizeT
      smblks : LibC::SizeT
      hblks : LibC::SizeT
      hblkhd : LibC::SizeT
      usmblks : LibC::SizeT
      fsmblks : LibC::SizeT
      uordblks : LibC::SizeT
      fordblks : LibC::SizeT
      keepcost : LibC::SizeT
    end

    fun mallinfo2 : Mallinfo2
  {% end %}
end

module Amber::Benchmarks::MemoryCensus
  extend self

  # Type ids above this are not looked up; they come from untyped blocks.
  LARGEST_TRACKED_TYPE_ID = 65_535
  PAGE_BYTESIZE           =  4_096
  # The collector's kind for blocks that hold no pointers (`GC_I_PTRFREE`).
  POINTER_FREE_KIND = 0

  # The counters the collector's callback fills. They live outside the collected heap and are
  # allocated before the enumeration, because the callback runs under the allocator lock and
  # must not allocate.
  struct Counters
    property object_counts : Pointer(UInt64)
    property object_bytes : Pointer(UInt64)
    property untyped_counts : Pointer(UInt64)
    property untyped_bytes : Pointer(UInt64)
    property beryl_buffer_bytes : Pointer(UInt64)
    property known_type_ids : Pointer(Bool)

    def initialize
      @object_counts = Pointer(UInt64).malloc(LARGEST_TRACKED_TYPE_ID + 1)
      @object_bytes = Pointer(UInt64).malloc(LARGEST_TRACKED_TYPE_ID + 1)
      @untyped_counts = Pointer(UInt64).malloc(64)
      @untyped_bytes = Pointer(UInt64).malloc(64)
      @beryl_buffer_bytes = Pointer(UInt64).malloc(BERYL_BUFFER_NAMES.size)
      @known_type_ids = Pointer(Bool).malloc(LARGEST_TRACKED_TYPE_ID + 1)
    end
  end

  BERYL_BUFFER_NAMES = %w(record_layers sockets read read_plaintext write_record write_scratch handshake pending_plaintext
    largest_pending_plaintext tcp_sockets tcp_in_buffers tcp_out_buffers tls_in_buffers tls_out_buffers
    io_buffers io_buffer_allocated_bytes io_buffer_resident_bytes)

  @@counters : Counters? = nil
  @@type_names : Hash(Int32, String)? = nil
  @@record_layer_type_id = -1
  @@socket_type_ids = [] of Int32
  @@tcp_socket_type_id = TCPSocket.crystal_instance_type_id
  @@response_output_type_id = HTTP::Server::Response::Output.crystal_instance_type_id
  # mincore's answer for one IO::Buffered buffer, allocated before the census (no allocation under the lock).
  @@residency_vector = Pointer(UInt8).malloc(64)

  # Installs the SIGUSR2 hook. The label for each census is read from `<path>.label` when it
  # exists, so the harness names the level it measured.
  def install(path : String) : Nil
    type_names = build_type_names
    @@type_names = type_names
    counters = Counters.new
    type_names.each_key { |id| counters.known_type_ids[id] = true if 0 <= id <= LARGEST_TRACKED_TYPE_ID }
    @@counters = counters
    {% if flag?(:benchmark_tls_beryl) %}
      @@record_layer_type_id = ::Beryl::TLS::RecordLayer.crystal_instance_type_id
      @@socket_type_ids = [::Beryl::TLS::Socket::Server.crystal_instance_type_id, ::Beryl::TLS::Socket::Client.crystal_instance_type_id]
    {% end %}
    Signal::USR2.trap do
      label_path = "#{path}.label"
      label = File.exists?(label_path) ? File.read(label_path).strip : ""
      File.open(path, "a") { |file| file.puts take(label).to_json }
    end
  end

  # Collects garbage, then counts what is left. Returns the census as a JSON-ready hash.
  def take(label : String) : Hash(String, JSON::Any::Type)
    GC.collect
    GC.collect
    counters = @@counters || raise "MemoryCensus.install has not run"
    clear(counters)
    LibBenchmarkCensusGC.call_with_alloc_lock(->(data : Void*) {
      LibBenchmarkCensusGC.enumerate_reachable_objects_inner(->(object : Void*, bytesize : LibC::SizeT, client : Void*) {
        Amber::Benchmarks::MemoryCensus.count_object(object, bytesize)
      }, Pointer(Void).null)
      Pointer(Void).null
    }, Pointer(Void).null)
    stats = GC.stats
    census = {} of String => JSON::Any::Type
    census["label"] = label
    census["unix_ms"] = Time.utc.to_unix_ms
    census["collector"] = {
      "heap_size" => JSON::Any.new(stats.heap_size.to_i64), "free_bytes" => JSON::Any.new(stats.free_bytes.to_i64),
      "unmapped_bytes" => JSON::Any.new(stats.unmapped_bytes.to_i64), "total_bytes" => JSON::Any.new(stats.total_bytes.to_i64),
    } of String => JSON::Any
    census["heap"] = heap_table(counters)
    census["beryl_buffers"] = beryl_table(counters)
    census["fibers"] = fiber_table
    census["malloc"] = malloc_table
    census["smaps_rollup"] = smaps_rollup
    census
  end

  # Called by the collector for each reachable object, under the allocator lock: no allocation.
  def count_object(object : Void*, bytesize : LibC::SizeT) : Nil
    counters = @@counters
    return unless counters
    # Byte buffers are allocated pointer-free (kind 0); their first word is data, not a type id.
    is_pointer_free = LibBenchmarkCensusGC.get_kind_and_size(object, Pointer(LibC::SizeT).null) == POINTER_FREE_KIND
    type_id = is_pointer_free ? 0 : object.as(Int32*).value
    if 0 < type_id <= LARGEST_TRACKED_TYPE_ID && counters.known_type_ids[type_id]
      counters.object_counts[type_id] += 1
      counters.object_bytes[type_id] += bytesize
      {% if flag?(:benchmark_tls_beryl) %}
        if type_id == @@record_layer_type_id
          sizes = object.as(::Beryl::TLS::RecordLayer).buffer_bytesizes
          counters.beryl_buffer_bytes[0] += 1
          counters.beryl_buffer_bytes[2] += sizes[:read]
          counters.beryl_buffer_bytes[3] += sizes[:read_plaintext]
          counters.beryl_buffer_bytes[4] += sizes[:write_record]
          counters.beryl_buffer_bytes[5] += sizes[:write_scratch]
          counters.beryl_buffer_bytes[6] += sizes[:handshake]
        elsif @@socket_type_ids.includes?(type_id)
          counters.beryl_buffer_bytes[1] += 1
          socket = object.as(::Beryl::TLS::Socket)
          pending_plaintext_bytesize = socket.buffer_bytesizes[:pending_plaintext].to_u64
          counters.beryl_buffer_bytes[7] += pending_plaintext_bytesize
          counters.beryl_buffer_bytes[8] = pending_plaintext_bytesize if pending_plaintext_bytesize > counters.beryl_buffer_bytes[8]
          counters.beryl_buffer_bytes[12] += 1 unless socket.@in_buffer.null?
          counters.beryl_buffer_bytes[13] += 1 unless socket.@out_buffer.null?
        end
      {% end %}
      if type_id == @@response_output_type_id
        output = object.as(HTTP::Server::Response::Output)
        count_io_buffer(counters, output.@in_buffer, output.@buffer_size)
        count_io_buffer(counters, output.@out_buffer, output.@buffer_size)
      end
      if type_id == @@tcp_socket_type_id
        tcp_socket = object.as(TCPSocket)
        count_io_buffer(counters, tcp_socket.@in_buffer, tcp_socket.@buffer_size)
        count_io_buffer(counters, tcp_socket.@out_buffer, tcp_socket.@buffer_size)
        counters.beryl_buffer_bytes[9] += 1
        counters.beryl_buffer_bytes[10] += 1 unless tcp_socket.@in_buffer.null?
        counters.beryl_buffer_bytes[11] += 1 unless tcp_socket.@out_buffer.null?
      end
    else
      size_class = 64 - bytesize.to_u64.leading_zeros_count
      counters.untyped_counts[size_class] += 1
      counters.untyped_bytes[size_class] += bytesize
    end
  end

  # Counts one IO::Buffered buffer (a socket's or a response's): its allocated size and its
  # resident pages, from mincore. Runs under the allocator lock: no allocation.
  def count_io_buffer(counters : Counters, buffer : UInt8*, bytesize : Int32) : Nil
    return if buffer.null? || bytesize <= 0
    counters.beryl_buffer_bytes[14] += 1
    counters.beryl_buffer_bytes[15] += bytesize
    start = buffer.address & ~(PAGE_BYTESIZE.to_u64 - 1)
    finish = buffer.address + bytesize
    page_count = ((finish - start + PAGE_BYTESIZE - 1) // PAGE_BYTESIZE).to_i
    return if page_count > 64
    return unless LibBenchmarkCensusC.mincore(Pointer(Void).new(start), finish - start, @@residency_vector) == 0
    resident_page_count = 0
    page_count.times { |index| resident_page_count += 1 if @@residency_vector[index] & 1 == 1 }
    # Pages shared with neighbors at either end count in full; that rounding is under two pages.
    counters.beryl_buffer_bytes[16] += resident_page_count * PAGE_BYTESIZE
  end

  private def clear(counters : Counters) : Nil
    counters.object_counts.clear(LARGEST_TRACKED_TYPE_ID + 1)
    counters.object_bytes.clear(LARGEST_TRACKED_TYPE_ID + 1)
    counters.untyped_counts.clear(64)
    counters.untyped_bytes.clear(64)
    counters.beryl_buffer_bytes.clear(BERYL_BUFFER_NAMES.size)
  end

  private def heap_table(counters : Counters) : Hash(String, JSON::Any)
    type_names = @@type_names || raise "MemoryCensus.install has not run"
    typed = {} of String => JSON::Any
    (1..LARGEST_TRACKED_TYPE_ID).each do |type_id|
      count = counters.object_counts[type_id]
      next if count == 0
      typed[type_names[type_id]? || "type_id_#{type_id}"] = JSON::Any.new({
        "count" => JSON::Any.new(count.to_i64), "bytes" => JSON::Any.new(counters.object_bytes[type_id].to_i64),
      } of String => JSON::Any)
    end
    untyped = {} of String => JSON::Any
    64.times do |size_class|
      count = counters.untyped_counts[size_class]
      next if count == 0
      untyped["up_to_#{1_u64 << size_class}"] = JSON::Any.new({
        "count" => JSON::Any.new(count.to_i64), "bytes" => JSON::Any.new(counters.untyped_bytes[size_class].to_i64),
      } of String => JSON::Any)
    end
    {"typed" => JSON::Any.new(typed), "untyped_by_size" => JSON::Any.new(untyped)}
  end

  private def beryl_table(counters : Counters) : Hash(String, JSON::Any)
    table = {} of String => JSON::Any
    BERYL_BUFFER_NAMES.each_with_index { |name, index| table[name] = JSON::Any.new(counters.beryl_buffer_bytes[index].to_i64) }
    table
  end

  # Resident bytes of each live fiber's stack, grouped by fiber name, and on Linux every stack
  # mapping, live or pooled.
  private def fiber_table : Hash(String, JSON::Any)
    groups = {} of String => {Int64, Int64}
    list_of_live_ranges = [] of {UInt64, UInt64}
    Fiber.each do |fiber|
      stack = fiber.@stack
      next if stack.pointer.null?
      resident = resident_bytesize(stack.pointer, stack.size)
      name = fiber.name || "unnamed"
      count, bytes = groups[name]? || {0_i64, 0_i64}
      groups[name] = {count + 1, bytes + resident}
      list_of_live_ranges << {stack.pointer.address, stack.bottom.address}
    end
    live = {} of String => JSON::Any
    groups.each do |name, (count, bytes)|
      live[name] = JSON::Any.new({"count" => JSON::Any.new(count), "resident_bytes" => JSON::Any.new(bytes)} of String => JSON::Any)
    end
    {"live_by_name" => JSON::Any.new(live), "stack_mappings" => JSON::Any.new(stack_mappings(list_of_live_ranges))}
  end

  private def resident_bytesize(pointer : Void*, bytesize : Int32) : Int64
    page_count = (bytesize + PAGE_BYTESIZE - 1) // PAGE_BYTESIZE
    vector = Bytes.new(page_count)
    return -1_i64 unless LibBenchmarkCensusC.mincore(pointer, bytesize, vector.to_unsafe) == 0
    vector.count { |page| page & 1 == 1 }.to_i64 * PAGE_BYTESIZE
  end

  # Linux: each fiber stack is its own 8 MiB mapping; Rss of those a live fiber owns and of
  # those the stack pool holds.
  private def stack_mappings(list_of_live_ranges : Array({UInt64, UInt64})) : Hash(String, JSON::Any)
    table = {"live_count" => 0_i64, "live_rss_kb" => 0_i64, "pooled_count" => 0_i64, "pooled_rss_kb" => 0_i64}
    return table.transform_values { |value| JSON::Any.new(value) } unless File.exists?("/proc/self/smaps")
    start = 0_u64
    finish = 0_u64
    is_stack = false
    File.each_line("/proc/self/smaps") do |line|
      if line =~ /\A([0-9a-f]+)-([0-9a-f]+) /
        start = $1.to_u64(16)
        finish = $2.to_u64(16)
        is_stack = finish - start >= Fiber::StackPool::STACK_SIZE - PAGE_BYTESIZE && finish - start <= Fiber::StackPool::STACK_SIZE
      elsif is_stack && line.starts_with?("Rss:")
        rss_kb = line.split[1].to_i64
        is_live = list_of_live_ranges.any? { |(low, high)| low < finish && start < high }
        prefix = is_live ? "live" : "pooled"
        table["#{prefix}_count"] += 1
        table["#{prefix}_rss_kb"] += rss_kb
      end
    end
    table.transform_values { |value| JSON::Any.new(value) }
  end

  private def malloc_table : Hash(String, JSON::Any)
    {% if flag?(:linux) && flag?(:gnu) %}
      malloc_statistics = LibBenchmarkCensusC.mallinfo2
      {"arena" => JSON::Any.new(malloc_statistics.arena.to_i64), "in_use" => JSON::Any.new(malloc_statistics.uordblks.to_i64),
       "mmapped" => JSON::Any.new(malloc_statistics.hblkhd.to_i64), "free" => JSON::Any.new(malloc_statistics.fordblks.to_i64)}
    {% else %}
      {} of String => JSON::Any
    {% end %}
  end

  private def smaps_rollup : Hash(String, JSON::Any)
    table = {} of String => JSON::Any
    return table unless File.exists?("/proc/self/smaps_rollup")
    File.each_line("/proc/self/smaps_rollup") do |line|
      key, _, rest = line.partition(':')
      next unless {"Rss", "Pss", "Anonymous", "Private_Dirty"}.includes?(key)
      table[key.downcase + "_kb"] = JSON::Any.new(rest.split.first.to_i64)
    end
    table
  end

  # Every concrete, non-generic class the program can instantiate, by its type id.
  private def build_type_names : Hash(Int32, String)
    type_names = {} of Int32 => String
    {% for type in Reference.all_subclasses %}
      {% if !type.abstract? && !type.private? && type.type_vars.empty? && !type.name.includes?("(") && type.name.split("::").all? { |part| part[0..0] =~ /[A-Z]/ } %}
        type_names[{{type}}.crystal_instance_type_id] = {{type.name.stringify}}
      {% end %}
    {% end %}
    type_names
  end
end
