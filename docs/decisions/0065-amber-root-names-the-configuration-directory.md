# 0065. AMBER_ROOT names the configuration directory

Date: 2026-12-16. Pull request: #2228. Issue: #2129.

## What was chosen
`Amber.path`, the directory that holds the environment files, is resolved on its first read, in this order:

1. A path the application assigned with `Amber.path =`.
2. `<AMBER_ROOT>/config/environments` when the `AMBER_ROOT` environment variable is set. A relative value is expanded against the working directory.
3. `./config/environments/` in the working directory, as before.

`AMBER_ROOT` set to anything that is not a readable directory (an empty string, a missing path, a regular file, a directory the process cannot read, a path whose lookup fails such as one under a directory the process may not search or a symlink loop) raises `Amber::Exceptions::AmberRootNotReadable`, a subclass of `Amber::Exceptions::ConfigurationError`: `AMBER_ROOT is "<value>", which is not a readable directory. Set AMBER_ROOT to the application's root directory (the one that holds config/environments), or unset it to look in the working directory.` The lookup is `Amber::Environment.config_directory(amber_root : String?) : String`; `Amber.path` calls it with `ENV["AMBER_ROOT"]?` and caches the result.

`AMBER_ROOT` does not move the encryption key: an encrypted `.<env>.enc` is still decrypted with `AMBER_ENCRYPTION_KEY` or `.encryption_key` in the working directory, and the configuration guide says so.

Behavior changes in this beta: a process with `AMBER_ROOT` set now reads that root's `config/environments` instead of the working directory's, and an unusable `AMBER_ROOT` stops startup. `Amber.path` is no longer a `class_property` with a fixed default; `Amber.path=` is unchanged.

## Why
Service managers (systemd, launchd, container entrypoints) often start a process outside the application root. The maintainer decided on 2026-12-16 to look in `AMBER_ROOT` when it is set and in the working directory otherwise. A variable that is set but unusable refuses rather than falling back to the working directory, because falling back would load a different file than the operator named, or (with decision 0064) fail with a message about the wrong directory.

## Evidence
- `spec/amber/environment/config_directory_spec.cr`: unset, a readable directory, a relative root, and the six refused values (empty, missing, a file, mode 000, under a mode-000 parent, a symlink loop), each with the exact message; the two permission rows are pending when the process can still read the directory (root).
- `spec/amber/environment/missing_file_spec.cr` "with AMBER_ROOT (#2129)": a child process started in another directory loads the root's `production.yml`; an assigned `Amber.path` wins over an `AMBER_ROOT` that does not exist; a missing `AMBER_ROOT` refuses even in `development`.

## Rejected
- The executable's directory as a further fallback: build output often sits outside the application root (`bin/`, a container's `/usr/local/bin`), so it would find a different directory than expected.
- Falling back to the working directory when `AMBER_ROOT` is unusable: it hides an operator's typo.

## What would change it
A packaging layout where the configuration does not sit under `config/environments` of one root, recorded with the variable or setting that names it.
