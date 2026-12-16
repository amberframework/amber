# 0048. Job intervals and HTTP/2 timeouts accept at most one day

Date: 2026-12-15. Pull request: #2105. Issues: #2010, #2011.

## What was chosen
`jobs.polling_interval_seconds`, `jobs.scheduler_interval_seconds` and the five `server.http2.*_timeout_seconds` settings (preface, idle, header, ping, drain) accept values above 0 and at most 86400 seconds (one day). The bound is one constant, `Amber::Configuration::MAX_INTERVAL_SECONDS` in `src/amber/configuration/interval_limit.cr`, which `server.request_slots.trim_interval_seconds` already used as its own 86400 and now shares. Loading the settings (`validate!`) and each setter refuse a larger value with `Amber::Exceptions::ConfigurationError` and the message `<setting> must be at most 86400 seconds (one day), got <value>`. `Amber::Jobs::Configuration#polling_interval=` and `#scheduler_interval=` (a `Time::Span` set in code) apply the same bound.

## Why
Each of these values reaches `sleep`, `select ... timeout` or `Time.instant + span`. Before, the job intervals were accepted up to 2**63 seconds and the HTTP/2 timeouts had no upper bound at all. `1e300` crashed server startup with `OverflowError` in `ConnectionPolicy.new` (`1e300.seconds`), and a job interval near 9.2e18 killed the worker fiber with `OverflowError` outside its rescue (`sleep (2.0**63 - 1024).seconds` raised it), so jobs stopped while the system reported itself running. A bound that sits far below the overflow keeps every later addition safe without reasoning about how far each caller adds. One day is longer than any polling interval or connection timeout a server needs. No setting here legitimately needs longer: an HTTP/2 idle connection held for more than a day, or a job queue polled less than once a day, is better served by closing the connection or scheduling the job.

## Evidence
- `spec/amber/configuration/jobs_config_spec.cr` and `spec/amber/configuration/http2_config_spec.cr`: 86400 accepted for every setting, `86400.0.next_float` refused with the exact message, through the YAML and through the setter; these fail on the parent commit.
- `spec/amber/jobs/settings_wiring_spec.cr`: the job system started from settings at 86400 seconds runs a job and its worker and scheduler fibers end within 5 seconds of `Amber::Jobs.stop`.
- `spec/amber/http2/dual_protocol_server_spec.cr`: a connection with every timeout at 86400 answers two requests and stays open.
- The overflow reports: issues #2010 and #2011 (unverified beyond the commands they quote).

## Rejected
- The largest value that does not overflow (about 2**63 seconds less the monotonic clock's current reading): it depends on how much each caller adds to it, so each new use of a setting would need its own proof, and no real setting wants it.
- A bound per setting (for example a shorter one for the preface timeout): nothing in the issues or the code measures a better value per setting; one shared constant keeps the rule easy to state and to review.
- Rescuing `OverflowError` around the sleeps and deadline arithmetic: the configuration would still be wrong, and the error would surface far from the setting that caused it.

## What would change it
A report of an app that needs one of these intervals or timeouts longer than a day (for example a job system polled less often than daily), with the use case; then the constant rises to the largest value the callers in the report can add without overflow, and this record is replaced.
