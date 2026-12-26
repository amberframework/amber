# Standalone program compiled by spec/amber/adapters/memory_session_adapter_spec.cr.
# It must not compile: 2,147,483,648 is one more than Int32::MAX, and
# max_sessions is an Int32.
require "../../../src/amber/adapters/memory_session_adapter"

Amber::Adapters::MemorySessionAdapter.new(max_sessions: 2_147_483_648)
