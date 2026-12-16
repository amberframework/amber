# 0064. A missing environment file stops startup outside development and test

Date: 2026-12-16. Pull request: #2228. Issue: #2128.

## What was chosen
When neither `<env>.yml` nor `.<env>.enc` exists in the configuration directory:

- In `development` and `test`, the first `Amber.settings` lookup logs one WARN naming both paths and uses the default settings, as #1954 made it. The warning now names the encrypted path too: `Environment file missing for development at <dir>/development.yml or <dir>/.development.enc. Using default settings.`
- In every other environment, the first `Amber.settings` lookup raises `Amber::Exceptions::EnvironmentFileMissing`, a subclass of `Amber::Exceptions::ConfigurationError`, and nothing is cached. Its message names the environment and both absolute paths: `Environment file missing for production: Amber looked for <dir>/production.yml and <dir>/.production.enc. Outside development and test Amber does not start on default settings; add one of these files, or set AMBER_ROOT to the application's root directory.` The error also carries `environment`, `yml_path` and `enc_path`.
- `Amber.env = <env>` follows the same rule (before this change it raised `Amber::Exceptions::Environment` in every environment). A refused switch leaves `Amber.env`, `ENV["AMBER_ENV"]` and `Amber.settings` as they were. `Amber.env =` now reads its argument in lowercase, as `Amber::Environment::Env` already did, so `Amber.env = :Production` loads `production.yml`.

There is no opt-out setting. An application configured through `AMBER_*` variables ships an environment file for each environment it runs in; a V2 file with `server: {}` is enough.

Behavior changes in this beta (no compatibility promise between betas, per the maintainer's 2026-12-10 ruling):
1. A process in `production` (or any environment other than `development` and `test`) without an environment file no longer starts on `localhost:3000` with a generated secret; it stops with `EnvironmentFileMissing`.
2. `Amber.env =` to `development` or `test` without a file now warns and uses the defaults instead of raising.
3. `Amber::Exceptions::Environment.new` takes `(yml_path, enc_path, environment)`, and its message names both paths.

## Why
The maintainer decided on 2026-12-16 that refusing is the safer default. A production process started outside the application root used to serve on development defaults, and only a log line said so. The two follow-ups recorded on #2128 from the review of #1954 (issuecomment-7757551931) are the same question: `Amber.env =` had a third rule of its own, and the warning named only one of the two files the loader accepts.

## Evidence
- `spec/amber/environment/missing_file_spec.cr`: child processes with `AMBER_ENV` set to `development`, `test` and `DEVELOPMENT` warn once and start; `production`, `staging`, `testing` and `dev` exit with the exact refusal and no warning; a `production.yml`, a `.production.enc`, or the guide's `server: {}` file with `AMBER_SERVER_PORT` loads silently.
- `spec/amber/environment/env_switch_spec.cr`: `Amber.env =` refuses `production`, `staging` and `testing` and leaves the earlier state; it warns once for `:development`, `:test` and `:Development`.
- `spec/amber/environment/loader_spec.cr`: the loader's error names both absolute paths.

## Rejected
- Keeping the fallback in every environment with the warning only: the state #1954 left, which the maintainer ruled out.
- An opt-out flag for applications configured in code: a one-line file does the same job without a new setting.
- Refusing in `test` too: the spec suites of generated applications start without a test file.

## What would change it
A deployment pattern that cannot ship a file in the configuration directory (for example, settings only in a secrets store), recorded in a new decision with the setting it needs.
