# Built by spec/amber/server/request_slot_pool_spec.cr with
# `-Damber_slot_guards`, then run in a child process. `slot` and `region`
# write one byte past a request slot and must die on the guard page with
# SIGSEGV or SIGBUS (design AC12, section 4): `slot` writes past the first
# slot (a per-slot guard page); `region` writes past the region's last slot
# (the end guard, present in every build). `cap COUNT` prints how many slots
# a pool asked for COUNT holds in this build.
require "../../src/amber/server/request_slot_pool"

if ARGV[0]? == "cap"
  requested_count = ARGV[1].to_u16
  STDOUT.puts "count #{Amber::Server::RequestSlotPool.new(requested_count, 4096).count}"
  exit
end

pool = Amber::Server::RequestSlotPool.new(2, 4096)
slot = ARGV[0]? == "region" ? pool.list_of_slots.last : pool.list_of_slots.first
STDOUT.puts "writing past slot #{slot.index}"
STDOUT.flush
(slot.buffer + pool.buffer_bytesize).value = 1_u8
STDOUT.puts "survived"
