# 0055. server.max_connections is a UInt32 from 0 to Int32::MAX

Date: 2026-12-16. Pull request: the one that closes #2115. Issue: #2115.

## What was chosen
- The setting itself is a `UInt32`: `ServerConfig#max_connections`, `ServerConfig::DEFAULT_MAX_CONNECTIONS` (`0_u32`) and every method that carries the limit afterward (`ConnectionLimit#max_connections` and `.new`, `Server.effective_max_connections`, `.fit_connections_to`, `.connections_fitting`, `.build_request_slot_pool`, `.describe_connection_settings`, `RequestSlotPool.count_for`). No `>= 0` check remains on it.
- The largest accepted value is `Int32::MAX` (2147483647), named `ServerConfig::LARGEST_MAX_CONNECTIONS`.
- One method, `ServerConfig.max_connections_within_range(Int64) : UInt32`, decides the range. The YAML converter (`ServerConfig::MaxConnectionsConverter`), the `AMBER_SERVER_MAX_CONNECTIONS` override and `check_connection_settings!` all read through it. A value outside 0 to 2147483647 is refused with `Amber::Exceptions::ConfigurationError` and exactly `server.max_connections must be between 0 (no limit) and 2147483647, got <value>`.
- `ConnectionLimit.new` refuses 0 and anything past `Int32::MAX` with `ArgumentError` `max_connections must be between 1 and 2147483647, got <value>`.

## Why
- The value can never be negative. A signed type let a negative limit be written and made every layer check for one (Seth's typing standard, 2026-12-12: unsigned, smallest width that fits). The smallest unsigned type that holds 2147483647 is `UInt32`.
- Making only the chain after validation unsigned would keep a signed public setting next to an unsigned internal one, and a conversion where they meet. Making the setting itself unsigned removes that conversion.
- The largest value is bounded, not the whole `UInt32` range:
  - `ConnectionLimit` holds one buffered `Channel(Nil)` value per open connection, and `Channel.new` takes an `Int32` capacity. Past `Int32::MAX` the channel cannot be built.
  - No server can hold more connections than open files. Linux caps `RLIMIT_NOFILE` at `fs.nr_open`, whose largest setting is 2147483584. macOS caps it at `kern.maxfilesperproc`, an `int`. So no kernel Amber runs on gives a process more than `Int32::MAX` descriptors.
- Reading the YAML value as an `Int64` first, through a converter, gives a negative or too large value the setting's own message. With a plain `UInt32` field, YAML `-1` would fail as `Can't read UInt32` with no setting name.
- `ConnectionReaper#under_pressure?` already widens both sides to `Int64` before multiplying (#2103). It is unchanged, and a spec at 2147483647 pins it.

## Evidence
- `spec/amber/configuration/server_config_spec.cr`: 0, 1 and 2147483647 load from YAML and validate. YAML `-1` and `2147483648` are refused with the exact message. A `2147483648_u32` set in code is refused by `validate!` and `check_connection_settings!`.
- `spec/amber/configuration/env_override_spec.cr`: `AMBER_SERVER_MAX_CONNECTIONS` `0` and `2147483647` are applied; `-1` and `2147483648` are refused with the exact message.
- `spec/amber/server/connection_limit_spec.cr`: `ConnectionLimit.new` takes 1 and 2147483647 and refuses 0 and 2147483648 with the exact message; `under_pressure?` and `connections_fitting` answer at 2147483647.

## Rejected
- `UInt32` only after validation, with an `Int32` setting: keeps the signed public type the issue asks to remove.
- The whole `UInt32` range: the slot channel cannot hold past `Int32::MAX`, and no kernel gives a process that many files, so values past it could only be refused later or lowered silently.
- `UInt64`: wider than any accepted value.
- A plain `UInt32` field without a converter: YAML `-1` would be refused with a type error that does not name the setting.

## What would change it
- A connection limit that counts slots without a `Channel` (an atomic counter and a wait queue), together with a kernel that allows more than 2147483647 open files per process.

## Cost
- Code that sets `max_connections` from an `Int32` variable must convert it (`value.to_u32`). Integer literals still work, because Crystal casts a literal to the parameter's type.
- A non-number in `AMBER_SERVER_MAX_CONNECTIONS` raises `Amber::Exceptions::ConfigurationError` `AMBER_SERVER_MAX_CONNECTIONS must be a whole number between 0 and 2147483647, got "<value>"` (#2152; before that, `ArgumentError` `Invalid Int64: <value>`).
