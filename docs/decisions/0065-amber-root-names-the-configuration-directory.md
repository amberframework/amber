# 0065. AMBER_ROOT names the configuration directory

Date: 2026-12-16. Pull request: #2228. Issue: #2129.

## What was chosen
`Amber.path`, the directory that holds the environment files, is resolved on its first read, in this order:

1. A path the application assigned with `Amber.path =`.
2. `<AMBER_ROOT>/config/environments` when the `AMBER_ROOT` environment variable is set. A relative value is expanded against the working directory.
3. `./config/environments/` in the working directory, as before.

`AMBER_ROOT` set to anything that is not a directory the process can enter and read (an empty string, a missing path, a regular file, a directory without read or without search permission, a path whose lookup fails such as one under a directory the process may not search or a symlink loop) raises `Amber::Exceptions::AmberRootNotReadable`, a subclass of `Amber::Exceptions::ConfigurationError`: `AMBER_ROOT is "<value>", which is not a directory this process can enter and read. Set AMBER_ROOT to the application's root directory (the one that holds config/environments), or unset it to look in the working directory.` The lookup is `Amber::Environment.config_directory(amber_root : String?) : String`; `Amber.path` calls it with `ENV["AMBER_ROOT"]?` and caches the result.

The encryption key for `.<env>.enc` is looked up under `AMBER_ROOT` too (decision 0066, #2229).

Behavior changes in this beta: a process with `AMBER_ROOT` set now reads that root's `config/environments` instead of the working directory's, and an unusable `AMBER_ROOT` stops startup. `Amber.path` is no longer a `class_property` with a fixed default; `Amber.path=` is unchanged.

Amended 2026-12-16 (#2230, pull request after #2228): "usable" means the process can enter (search permission) and read the directory. Before the amendment a mode-0444 directory passed and every file inside it then read as missing, and a mode-0111 directory was refused although the loader opens files by name. Search permission is what opening `<dir>/<env>.yml` by name needs; read permission is kept so an operator's directory listing matches what Amber sees. Both are checked with `File::Info.executable?` and `File::Info.readable?`.

## Why
Service managers (systemd, launchd, container entrypoints) often start a process outside the application root. The maintainer decided on 2026-12-16 to look in `AMBER_ROOT` when it is set and in the working directory otherwise. A variable that is set but unusable refuses rather than falling back to the working directory, because falling back would load a different file than the operator named, or (with decision 0064) fail with a message about the wrong directory.

## Evidence
- `spec/amber/environment/config_directory_spec.cr`: unset, a readable directory, a relative root, and mode 0500 accepted, and the eight refused values (empty, missing, a file, mode 000, mode 0444, mode 0111, under a mode-000 parent, a symlink loop), each with the exact message; the permission rows are pending when the process can still enter or read the directory (root).
- `spec/amber/environment/missing_file_spec.cr` "with AMBER_ROOT (#2129)": a child process started in another directory loads the root's `production.yml`; an assigned `Amber.path` wins over an `AMBER_ROOT` that does not exist; a missing `AMBER_ROOT` refuses even in `development`.

## Rejected
- The executable's directory as a further fallback: build output often sits outside the application root (`bin/`, a container's `/usr/local/bin`), so it would find a different directory than expected.
- Falling back to the working directory when `AMBER_ROOT` is unusable: it hides an operator's typo.

## What would change it
A packaging layout where the configuration does not sit under `config/environments` of one root, recorded with the variable or setting that names it.
