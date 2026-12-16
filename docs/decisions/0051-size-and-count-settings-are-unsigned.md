# 0051. Size and count settings and getters are unsigned, with a written bound

Date: 2026-12-16. Pull request: (this pull request). Issue: #2024.

## What was chosen
The eight public settings and getters #2024 lists take the smallest unsigned type that holds their bound:
- `server.http2.initial_window_size`, `connection_window_size` and `max_header_list_bytes` are `UInt32?`. Each accepts at most `Amber::Configuration::HTTP2Config::LARGEST_BYTE_COUNT` (2147483647). The windows start from 1 and 65535 as before; `max_header_list_bytes` starts from 1.
- `Amber::Configuration::CredentialsDirectory#maximum_file_size` and `#maximum_total_size` are `UInt32`, from 0 to `LARGEST_ALLOWED_SIZE` (2147483647) as before.
- `Amber::Assets::Entry#bytes` is `UInt64`, at most `Entry::LARGEST_BYTES` (`Int64::MAX`).
- `Amber::Adapters::MemorySessionAdapter#size`, `Amber::Adapters::PubSubAdapter#subscriber_count` and `Amber::Adapters::MemoryPubSubAdapter#subscriber_count(topic)` return `UInt32`.

The `server.http2` YAML loader and the `AMBER_SERVER_HTTP2_*` variables read each byte count by that source's own integer rules: the YAML as YAML reads every integer setting (digit separators, `0x`, and a leading `0` for octal), the environment as plain decimal like the other `AMBER_SERVER_HTTP2_*` variables. They refuse anything that is not a whole number in the range (a negative value, one past the bound, one no `Int64` holds, or text that is not a number) with `Amber::Exceptions::ConfigurationError` "server.http2.<setting> must be between <smallest> and 2147483647, got <text as written>" as the settings load. `validate!` gives the same message for a value set in code.

## Why
A signed type accepts a negative size without a word, and its width says nothing about the bound (rule `amber-review/unsigned-smallest-width`, #2000). Before, the YAML loader turned `initial_window_size: 2147483648` into a `YAML::ParseException` that did not name the setting, and `max_header_list_bytes` had no upper bound beyond what an `Int32` holds. 2147483647 is the largest flow-control window RFC 9113 section 6.9.1 allows, and the largest size `Mica::HTTP2::ConnectionLimits` takes (it holds `Int32`), so every accepted value reaches Mica unchanged. `UInt32` is the smallest unsigned type that holds it. An asset's size is a file size, which `File::Info#size` reports as an `Int64`, so its bound is `Int64::MAX` and its type `UInt64`. The session and subscriber counts come from a `Hash` or `Array` size, which is at most `Int32::MAX`.

## Evidence
- `spec/amber/configuration/http2_config_spec.cr`: each of the three byte counts is read at its smallest value and at 2147483647. It is refused one below its smallest value, at 2147483648, at -1 and at 9223372036854775808, with the exact message, through the YAML and through the environment. `validate!` refuses each of the three one step outside its range when it is set in code. These examples fail on the parent commit.
- `spec/amber/configuration/credentials_directory_spec.cr`: caps of 0 and 2147483647 are accepted; 2147483648 raises `ArgumentError`.
- `spec/amber/assets_spec.cr`: a manifest with `bytes` of 9223372036854775807 loads, and 9223372036854775808 or -1 raises `Amber::Assets::InvalidManifest`.
- `spec/amber/adapters/memory_session_adapter_spec.cr` and `memory_pubsub_adapter_spec.cr`: the counts are `UInt32` at 0, at the session cap and one past it.

## Rejected
- `UInt16` or a smaller bound for `max_header_list_bytes` (for example 16 MiB): nothing in the issue or the code measures a better bound, and it would refuse values that load today. 2147483647 keeps every value that loaded before.
- Keeping the signed types and checking for negatives only: the bound would still be missing from the signature, which is what the rule asks for.
- Converting the sibling settings `max_concurrent_streams`, `header_table_size`, `max_streams_per_connection` and `session.max_memory_sessions` here: #2024 does not list them; its Scope leaves the rest to be fixed as they are touched.

## What would change it
A Mica release whose `ConnectionLimits` takes unsigned sizes, or a measured reason for a smaller header list bound; then `LARGEST_BYTE_COUNT` follows Mica, and this record is replaced.
