# Standalone probe for `spec/amber/server/enable_incremental_collection_spec.cr`:
# applies `server.gc_*` settings in a fresh process, with incremental mode on
# and the starting heap (MiB) named by the first argument, and reports what the
# collector ended up with.
require "log"

module Amber
  class Server
    Log = ::Log.for(self)
  end
end

require "../../../src/amber/configuration/server_config"
require "../../../src/amber/server/grow_heap_to_starting_size"
require "../../../src/amber/server/set_collector_free_space_divisor"
require "../../../src/amber/server/cap_collector_heap"
require "../../../src/amber/server/enable_incremental_collection"
require "../../../src/amber/server/apply_collector_settings"

::Log.setup(:info, ::Log::IOBackend.new(STDERR, dispatcher: :sync))

starting_heap_mib = ARGV[0].to_i
server_settings = Amber::Configuration::ServerConfig.new
server_settings.gc_incremental = true
server_settings.gc_initial_heap_mib = starting_heap_mib
Amber::Server::ApplyCollectorSettings.new(server_settings).perform

is_incremental = LibAmberGC.is_incremental_mode != 0
has_starting_heap = GC.stats.heap_size >= starting_heap_mib.to_u64 * 1_048_576
STDOUT.puts "incremental=#{is_incremental} starting_heap_reached=#{has_starting_heap}"
