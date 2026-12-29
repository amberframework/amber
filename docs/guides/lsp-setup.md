# Language server and rules

`amber-lsp` checks Crystal files against Amber's conventions while you or a
coding agent write them, and looks up methods in your app's real code. It comes
with Amber CLI. This page covers setup and `.amber-lsp.yml`, the file that turns
rules on and off and adds your own.

## Set up an app

`amber new` does this for you. In an app made earlier, or after an upgrade of
Amber CLI, run this in the folder that holds `shard.yml`:

```bash
amber setup:agent
amber doctor
```

`setup:agent` connects Claude Code and Codex to `amber-lsp`. `amber doctor` names
the fix for each item that is not ready. The
[agent tooling guide](https://github.com/amberframework/amber_cli/blob/main/docs/guides/ai-assistants.md)
lists the generated files, what the agent sees at each step, and the fixes for
common problems.

Any other editor can start the language server itself: run `amber-lsp --stdio`
for Crystal files.

## Check files yourself

| Command | What it does |
|---|---|
| `amber-lsp --check src/controllers/home_controller.cr` | Checks one file. Exits with 1 when a finding is an error. |
| `amber-lsp check --all` | Runs the library rules on the whole app. Exits with 1 on a warning or an error. |
| `amber-lsp check --since origin/main` | The same for the lines you changed since a commit or branch. Use it when Git can find a common ancestor of `HEAD` and that commit or branch; in a new app or a shallow clone, use `amber-lsp check --all`. |
| `amber-lsp context` | Prints the rule packs that apply to this app, with their guidance. |
| `amber-lsp lookup 'String#split'` | Prints a method's signature, return type and location. |

## Rules for Amber apps

These rules run in projects that depend on `amber`:

| Rule | Severity | What it checks |
|------|----------|----------------|
| `amber/controller-naming` | Error | Controller classes end with `Controller` |
| `amber/controller-inheritance` | Error | Controllers inherit from `ApplicationController` or `Amber::Controller::Base` |
| `amber/action-return-type` | Warning | Actions call `render`, `redirect_to` or `respond_with` |
| `amber/filter-syntax` | Error | Filters use Amber's block syntax, not `before_action :symbol` or `before_filter` |
| `amber/job-perform` | Error | Job classes define a `perform` method |
| `amber/job-serializable` | Warning | Jobs include `JSON::Serializable` |
| `amber/channel-handle-message` | Error | Channels define `handle_message` |
| `amber/pipe-call-next` | Error | Pipes that define `call` invoke `call_next` |
| `amber/spec-existence` | Information | Controllers have a spec file |
| `amber/route-controller-exists` | Warning | Controllers named in routes exist as files |
| `amber/schema-field-type` | Error | Schema field types are valid Crystal types |
| `amber/mailer-methods` | Error | Mailers define `html_body` and `text_body` |
| `amber/file-naming` | Warning | Crystal file names are snake_case |
| `amber/directory-structure` | Warning | Classes are in their expected folders |
| `amber/socket-channel-macro` | Warning | Client sockets define at least one `channel` |

Four more rules, with ids that start with `fsdd/`, ask for a doc comment on each
public class and method, full types on each method, and a clear shape for process
managers and feature stories. By default they warn or inform; one that you set to
`error` makes its findings fail `--check`.

Libraries add rules of their own. `amber-lsp` loads them from
`lib/<shard>/.amber-lsp/packs/*.yml` with no setup. Amber's pack covers Grant
models, the security headers pipe, ECR views, JSON input, nil and output through
`Log`. Grant's pack covers tenants, and applies when the app uses `multitenant`
or `Grant::SchemaTenant`. The
[rule pack guide](https://github.com/amberframework/amber_cli/blob/main/docs/rule-packs.md)
describes the format and the library rules of `amber-lsp check`.

## Change a rule

Put `.amber-lsp.yml` next to `shard.yml`. Any rule can be turned off or given
another severity by its id:

```yaml
rules:
  amber/spec-existence:
    enabled: false
  amber/file-naming:
    severity: error
```

The severities here are `error`, `warning`, `information` and `hint`.

## Leave files out

Two settings leave files out, because the two checks read paths differently:

| Setting | Read by | Each entry is |
|---|---|---|
| `exclude` | The editor, the agent hooks and `amber-lsp --check` | A part of a path: `lib/` leaves out every path that contains it |
| `exclude_patterns` | `amber-lsp check` | A path pattern, such as `src/generated/**/*.cr`. Without this setting it uses `exclude` |

```yaml
exclude:
  - lib/
  - tmp/
  - db/migrations/
  - src/generated/
exclude_patterns:
  - src/generated/**/*.cr
```

Without an `exclude` setting, `lib/`, `tmp/` and `db/migrations/` are left out.
Your list replaces those three, so keep them in it.

## Add your own rules

A rule of your own is a regular expression in `.amber-lsp.yml`:

```yaml
custom_rules:
  - id: project/no-sleep
    description: Requests never wait on a timer
    severity: warning
    applies_to: ["src/controllers/**"]
    pattern: '^\s*sleep\b'
    message: "Move this wait into a background job."
  - id: project/no-fixed-urls
    description: Addresses come from the settings
    applies_to: ["src/**"]
    pattern: "https?://[^\\s\"']+"
    message: "Read {0} from the settings."
  - id: project/copyright-line
    description: Every source file starts with a copyright line
    severity: info
    applies_to: ["src/**"]
    pattern: "^# Copyright"
    negate: true
    message: "Add the copyright line."
```

| Field | Required | Meaning |
|-------|----------|---------|
| `id` | Yes | The rule's name, such as `project/no-sleep` |
| `pattern` | Yes | The regular expression, tried on each line. In double quotes, write each backslash twice |
| `message` | No | The text of the finding. `{0}` is the matched text, `{1}` the first group |
| `severity` | No | `error`, `warning` (the default), `info` or `hint` |
| `applies_to` | No | The files to check. The default is `["src/**"]` |
| `negate` | No | `true` reports a file in which no line matches |
| `description` | No | A note for people who read the file |

The `rules:` section turns these rules off or changes their severity too.
