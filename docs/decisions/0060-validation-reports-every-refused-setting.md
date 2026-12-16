# 0060. Each settings section reports every refused setting at once; a single refusal keeps its own message

Date: 2026-12-16. Pull request: #2154. Issue: #2150.

## What was chosen
`ServerConfig#validate!` (with `check_connection_settings!`, `ServerConfig.check_unix_socket!` and `SSLConfig#validate!`), `SessionConfig#validate!`, `JobsConfig#validate!` and `MailerConfig#validate!` check every setting before raising. They collect each refusal as an `Amber::Exceptions::ConfigurationError` and pass the list to `ConfigurationError.raise_collected`: no refusal raises nothing, one refusal is raised as it is (its message and `list_of_errors` unchanged), and two or more are raised as one error whose `list_of_errors` holds every message in check order and whose message is the usual "Configuration errors:" list. A nested check that raises on its own (`ssl.validate!`, `http2.validate!`, `request_slots.validate!`, `check_unix_socket!`, `max_connections_within_range`) is wrapped in `ConfigurationError.collect`, which adds its refusal to the list. `AppConfig#validate!` is unchanged: it already collects across sections and always raises the list form.

## Why
`AppConfig#validate!` exists so a person sees every bad setting in one boot, and its spec says "collects multiple validation errors". Sections that stopped at their first refusal broke that: a short `secret_key_base` next to a bad `port` went unreported until the port was fixed. Five sections (`HTTP2Config`, `ParamsConfig`, `RequestSlotsConfig`, `SecurityHeadersConfig`, `WebSocketsConfig`) already collected, so collecting everywhere makes the sections agree.

Keeping a single refusal as it is matters because `check_connection_settings!` and `check_unix_socket!` also run at server start (`Amber::Server`, `BuildHTTPServer`), and specs, logs and people read those one-line messages. A one-item list would have changed every one of them to "Configuration errors:\n  - ...".

## Evidence
- `spec/amber/configuration/validation_collects_every_refusal_spec.cr`: one refusal per section keeps its exact message; two or more per section are listed in order; refusals from the server, connection, TLS, HTTP/2 and production checks are listed together.
- `spec/amber/configuration/app_config_spec.cr` "collects multiple validation errors" asserts the whole three-error message, which fails on the parent commit (it lacked the `server.secret_key_base` error).

## Rejected
- Fixing only the example (drop the short secret from it): leaves the defect, and the example's name describes the behavior people expect.
- Always raising the list form, even for one refusal: changes every one-line message the server start checks print, for no gain.
- Collecting plain strings instead of `ConfigurationError` objects: loses the nested section's own one-refusal message and its `list_of_errors`.

## What would change it
A check whose later refusals only make sense once an earlier one passes (a dependent setting) would need to stop at that earlier refusal; none of today's checks are dependent in that way.
