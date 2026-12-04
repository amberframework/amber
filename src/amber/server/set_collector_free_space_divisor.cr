{% unless flag?(:gc_none) %}
  lib LibAmberGC
    # Sets how far the heap grows before the collector runs again: by about
    # heap size / *value* (bdwgc `gc.h`; the collector's default is 3).
    fun set_free_space_divisor = GC_set_free_space_divisor(value : LibGC::Word)
    fun get_free_space_divisor = GC_get_free_space_divisor : LibGC::Word
  end
{% end %}

module Amber
  class Server
    # Sets the garbage collector's free space divisor to the value an app
    # sets in `server.gc_free_space_divisor`, before the server takes its
    # first request.
    #
    # Boehm GC collects once the program has allocated about heap size /
    # divisor since the last collection. The default divisor, 3, collects
    # when a third of the heap is free; 1 lets the heap grow to about twice
    # the live data first. On a game relay that cut collections by 60% and
    # p99 delivery latency by 19% to 61%, for 12 to 25 MiB more resident
    # memory (Round 28, AC5).
    #
    # ```
    # Amber::Server::SetCollectorFreeSpaceDivisor.new(free_space_divisor: 1).perform
    # ```
    struct SetCollectorFreeSpaceDivisor
      getter free_space_divisor : Int32

      def initialize(@free_space_divisor : Int32)
      end

      # Returns the divisor the collector runs with afterward. A divisor of 0
      # changes nothing, so the collector keeps its own value or the one
      # `GC_FREE_SPACE_DIVISOR` set; a program built without a collector
      # (`-Dgc_none`) returns 0.
      def perform : Int32
        {% if flag?(:gc_none) %}
          0
        {% else %}
          LibAmberGC.set_free_space_divisor(LibGC::Word.new(free_space_divisor)) if free_space_divisor > 0
          LibAmberGC.get_free_space_divisor.to_i32
        {% end %}
      end
    end
  end
end
