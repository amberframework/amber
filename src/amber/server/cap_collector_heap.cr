{% unless flag?(:gc_none) %}
  lib LibAmberGC
    # Caps the collector's heap at *bytes*; 0 means no cap (bdwgc `gc.h`).
    fun set_max_heap_size = GC_set_max_heap_size(bytes : LibGC::Word)
  end
{% end %}

module Amber
  class Server
    # Caps the garbage collector's heap at the size an app sets in
    # `server.gc_max_heap_mib`, before the server takes its first request.
    #
    # A safety ceiling: once the heap is full and a collection frees too
    # little, an allocation fails and the process stops with an out of
    # memory error, so a supervisor restarts it, instead of the heap growing
    # until the kernel's out of memory killer picks a process on a small
    # machine. Set it well above the heap the app needs at its busiest.
    #
    # ```
    # Amber::Server::CapCollectorHeap.new(max_heap_mib: 320).perform # => 335_544_320
    # ```
    struct CapCollectorHeap
      BYTES_PER_MIB = 1_048_576_u64

      getter max_heap_mib : Int32

      def initialize(@max_heap_mib : Int32)
      end

      # Returns the cap in bytes, or 0 when no cap is set (the setting is 0,
      # or the program is built without a collector, `-Dgc_none`).
      def perform : UInt64
        return 0_u64 unless max_heap_mib > 0

        {% if flag?(:gc_none) %}
          0_u64
        {% else %}
          max_heap_bytes = max_heap_mib.to_u64 * BYTES_PER_MIB
          LibAmberGC.set_max_heap_size(LibGC::Word.new(max_heap_bytes))
          Log.debug { "Garbage collector heap capped at #{max_heap_mib} MiB (server.gc_max_heap_mib)" }
          max_heap_bytes
        {% end %}
      end
    end
  end
end
