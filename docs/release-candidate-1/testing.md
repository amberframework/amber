# Test Amber 2.0.0-rc.1 in one evening

Allow about 30 minutes for the checks, plus download and build time.
Use local sample data.
Stop and report the first step that fails.

## 1. Create a record

[Install the tools](install.md).
Follow [Give a pet a page](first-app.md) through step 3.
Check the lock for rc.1.
Open the CSS and change the heading.
Save a pet and edit it.
Refresh and check that your edit survived.
The generated controller specs check deletion.

## 2. Try the sign-in preview

Stay in `my_app` with `DATABASE_URL`, `AMBER_DATABASE_URL` and `AMBER_ENV` unset.

```bash
unset DATABASE_URL AMBER_DATABASE_URL AMBER_ENV
amber generate auth
amber database migrate
AMBER_ENV=test amber database migrate
amber watch
```

If the generator skips an existing `spec/support/csrf_helpers.cr`, keep the scaffold’s copy.
Open <http://127.0.0.1:3000/register>.
Use a sample email address and enter the same new test password twice.
Use at least eight characters.
In a private window, try <http://127.0.0.1:3000/login> with a wrong password, then the right one.
On the first attempt, look for the login form again.
The browser’s Network panel should show 401 for `POST /session`.
The right password should take you home.
Stop the watcher with **Ctrl-C**.

## 3. Check live updates and build

[Try a live page](first-app.md#try-a-live-page).
Check that the second tab changes without a reload.
Stop the watcher.
Run the specs and make a production build.

```bash
AMBER_ENV=test crystal-alpha spec
amber build
```

Look for zero failures, zero errors and a new `bin/my_app`.
Mention any warnings or a step that took the rest of your time.

## Report one fault

For a public bug, search open and closed issues and pull requests first.
Link related work.
For a security concern, use [SECURITY.md](https://github.com/amberframework/amber/blob/v2-dev/SECURITY.md) or the [CLI private form](https://github.com/amberframework/amber_cli/security/advisories/new).
Keep details private.

- [Amber Bug](https://github.com/amberframework/amber/issues/new?template=bug.yml) takes request, session, routing and WebSocket faults.
- [CLI Bug](https://github.com/amberframework/amber_cli/issues/new?template=bug.yml) takes downloads, commands, generated files and language server faults.
- [Homebrew](https://github.com/amberframework/homebrew-amber_cli/issues) takes formula failures.
- [Grant](https://github.com/crimson-knight/grant/issues) takes isolated data faults.
- Use **Task** for a guide correction and **Feature or change** for an agreed change.
  Use [Documentation question](https://github.com/amberframework/amber_cli/issues/new?template=question.yml) for a CLI guide gap or [Discussions](https://github.com/amberframework/amber/discussions) for help.

Describe the symptom and how often it happens. Number the shortest steps to reproduce it, including the installation method.
Give the expected result and the actual output as text. Remove secrets and personal data.
In Amber Bug’s **What done looks like**, put the command to reproduce the fault and the result that would prove the fix.

Give the OS version and CPU. For an installation failure, include the attempted tag, platform and filename.
Run each available command separately in any folder. Mark missing tools as unavailable.

```bash
amber --version
crystal-alpha --version
minecart --version
```

For a language server fault, include `amber-lsp --version` too.
Only if the app has a `shard.lock`, include this excerpt from the app folder.

```bash
grep -A3 '^  amber:' shard.lock
```

Follow the issue for questions and a linked fix.
Try your steps again when the fix ships.
