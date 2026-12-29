# Windows support and CLI archive layout

This is the release contract for Amber `2.0.0-rc.1` and its CLI.
On Mac or Linux, [install the tools](release-candidate-1/install.md) and [build a first app](release-candidate-1/first-app.md).
New web apps use ECR, Grant and SQLite. Grant migrations support Micrate SQL and history.
The sign-in and native app generators are previews.

## CLI archives for Mac and Linux

| Platform | Filename |
|---|---|
| Apple Silicon with macOS 15.0 or newer | `amber_cli-darwin-arm64.tar.gz` |
| x86-64 Linux with glibc 2.38 or newer | `amber_cli-linux-x86_64.tar.gz` |
| ARM64 Linux with glibc 2.38 or newer | `amber_cli-linux-arm64.tar.gz` |

Each archive contains `amber`, `amber-lsp`, `share/amber_cli/api/crystal.yml` and `checksums.txt`.
When updating, [install all four files from the same verified archive](release-candidate-1/install.md#amber-cli).
To remove a manual installation, remove the two commands from `/usr/local/bin` and the two support files from `/usr/local/share/amber_cli` and its `api` subfolder.

## Windows x86-64

The [Windows CI job](https://github.com/amberframework/amber_cli/blob/main/.github/workflows/platform-compile.yml) builds the CLI from source and tests a generated web app.
Use that job and its [PowerShell smoke test](https://github.com/amberframework/amber_cli/blob/main/scripts/smoke_generated_web.ps1) for Windows setup.
The CLI has no standalone Windows archive.

## Identify an older app

Look for Amber in `shard.lock`. A generated `commit:` line in `shard.yml` also names the release in a comment.
When it names a release older than `2.0.0-rc.1`, move the app and its direct dependencies together using the [upgrade guide](release-candidate-1/upgrade.md).
For example, Amber CLI 2.0.24 and 2.0.25 pinned Amber at `19ee2772` (tag `v2.0.0-beta.21`) and Grant at `4f8363ec` (tag `v0.31.2`).

[Report an installation problem](release-candidate-1/testing.md#report-one-fault).
