# Standalone probe built once by
# `spec/amber/server/enable_incremental_collection_spec.cr` so incremental
# collection is exercised in a fresh process whose startup heap is not grown by
# unrelated spec files' top-level registration code.
require "log"

module Amber
  class Server
    Log = ::Log.for(self)
  end
end

require "../../../src/amber/server/grow_heap_to_starting_size"
require "../../../src/amber/server/enable_incremental_collection"

::Log.setup(:info, ::Log::IOBackend.new(STDERR, dispatcher: :sync))

# The pause target in milliseconds, and the size in MiB the heap has reached
# before incremental mode is asked for (0 leaves it as it is).
pause_target = ARGV[0].to_i
Amber::Server::GrowHeapToStartingSize.new(ARGV[1].to_i).perform
::Log.warn { "collector probe warning" }
is_incremental = Amber::Server::EnableIncrementalCollection.new(pause_target).perform
list_of_strings = Array.new(20_000) { |index| "string #{index}" }
GC.collect
STDOUT.puts "incremental=#{is_incremental} time_limit=#{LibAmberGC.get_time_limit} strings=#{list_of_strings.size}"
STDOUT.flush
