{% unless flag?(:gc_none) %}
  lib LibAmberGC
    # Turns on incremental and generational collection (bdwgc `gc.h`).
    fun enable_incremental = GC_enable_incremental
    fun is_incremental_mode = GC_is_incremental_mode : LibC::Int
    # Which pages incremental mode write-protects to track changes
    # (GC_PROTECTS_* bits; 0 when the kernel's dirty bits serve).
    fun incremental_protection_needs = GC_incremental_protection_needs : LibC::Int
    # How long, in ms, one step of an incremental collection aims to take;
    # 999999 (GC_TIME_UNLIMITED) keeps collections whole but generational.
    fun set_time_limit = GC_set_time_limit(milliseconds : LibC::ULong)
    fun get_time_limit = GC_get_time_limit : LibC::ULong
  end
{% end %}

module Amber
  class Server
    # Turns on the garbage collector's incremental, generational mode when an
    # app sets `server.gc_incremental`, before the server takes its first
    # request, with the pause target from `server.gc_pause_target_ms`.
    #
    # Generational collection marks mostly the objects that changed since
    # the last collection, so most collections stop the program for less time
    # than a full one. With a pause target, a collection is also split into
    # steps of about that many milliseconds between allocations. To learn
    # what changed, the collector reads the kernel's soft-dirty page bits
    # where it can (Linux on x86-64) and otherwise write-protects the pages
    # of objects that hold pointers. Crystal reads from sockets and files
    # into pointer-free buffers, which are never protected.
    #
    # ```
    # Amber::Server::EnableIncrementalCollection.new(pause_target_ms: 5).perform # => true
    # ```
    struct EnableIncrementalCollection
      getter pause_target_ms : Int32

      def initialize(@pause_target_ms : Int32 = 0)
      end

      # Turns on incremental, generational collection and applies
      # `pause_target_ms` (when positive) if the collector enters incremental
      # mode.
      #
      # Returns `true` when the collector is running incrementally afterward,
      # and `false` otherwise:
      #
      # * in a program built without a collector (`-Dgc_none`),
      # * on macOS, where Mach-exception write tracking spins in Crystal's
      #   first collection (logs a warning),
      # * on Linux and other targets when Boehm GC itself declines incremental
      #   mode — for example when `GC_DISABLE_INCREMENTAL` is set, leak
      #   detection is active, or (in bdwgc 8.2.12 with
      #   `COUNT_PROTECTED_REGIONS`) the collector heap already holds at least
      #   32,768 pages (128 MiB on 4 KiB pages) before `GC_enable_incremental`
      #   is called. When Boehm GC declines, `#perform` leaves the collector's
      #   pause target unchanged, logs a warning with the current heap size,
      #   and returns `false`.
      #
      # Call `#perform` early in startup, before large heap allocations or
      # `GrowHeapToStartingSize`. A pause target of 0 keeps the collector's own
      # target (unlimited: whole, generational collections, or what
      # `GC_PAUSE_TIME_TARGET` set).
      def perform : Bool
        {% if flag?(:gc_none) %}
          false
        {% elsif flag?(:darwin) %}
          # On macOS the collector learns of page writes through Mach
          # exceptions, and a Crystal program in this mode spun in its first
          # collection (Round 28, AC11); the setting is for Linux servers.
          Log.warn { "server.gc_incremental is ignored on macOS; the collector stays in its default mode" }
          false
        {% else %}
          LibAmberGC.enable_incremental
          is_incremental = LibAmberGC.is_incremental_mode != 0
          if is_incremental
            LibAmberGC.set_time_limit(LibC::ULong.new(pause_target_ms)) if pause_target_ms > 0
            Log.debug { "Garbage collector incremental: true, pause target #{LibAmberGC.get_time_limit} ms, page protection #{LibAmberGC.incremental_protection_needs}" }
          else
            Log.warn { "server.gc_incremental did not turn on incremental collection; the collector stayed in stop-the-world mode (heap size #{GC.stats.heap_size} bytes)" }
          end
          is_incremental
        {% end %}
      end
    end
  end
end
