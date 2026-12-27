module Amber
  class Server
    # Applies every `server.gc_*` setting to the garbage collector, before
    # the server takes its first request: the starting heap
    # (`gc_initial_heap_mib`), the free space divisor
    # (`gc_free_space_divisor`), the heap ceiling (`gc_max_heap_mib`), and
    # incremental collection with its pause target (`gc_incremental`,
    # `gc_pause_target_ms`). A pause target set while `gc_incremental` is
    # off does nothing, and a warning says so.
    #
    # `Server#start` runs it. A program that binds its own listeners instead
    # of calling `start` runs it too, so the settings hold on every path.
    #
    # ```
    # Amber::Server::ApplyCollectorSettings.new(Amber.settings.server).perform
    # ```
    struct ApplyCollectorSettings
      getter server_settings : Configuration::ServerConfig

      def initialize(@server_settings : Configuration::ServerConfig)
      end

      def perform : Nil
        SetCollectorFreeSpaceDivisor.new(server_settings.gc_free_space_divisor).perform
        # Turn on incremental mode before expanding the starting heap: bdwgc
        # 8.2.12 checks its 32,768-page mprotect limit at the top of
        # `GC_dirty_init` before trying Linux soft-dirty bits, so growing the
        # heap to 128 MiB first would prevent incremental mode from starting.
        if server_settings.gc_incremental?
          EnableIncrementalCollection.new(server_settings.gc_pause_target_ms).perform
        elsif server_settings.gc_pause_target_ms > 0
          Log.warn { "server.gc_pause_target_ms (#{server_settings.gc_pause_target_ms}) does nothing while server.gc_incremental is off" }
        end
        GrowHeapToStartingSize.new(server_settings.gc_initial_heap_mib).perform
        CapCollectorHeap.new(server_settings.gc_max_heap_mib).perform
      end
    end
  end
end
