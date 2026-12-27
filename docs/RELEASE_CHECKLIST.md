# Amber V2 framework release checklist

Generated apps pin a framework version, so a framework prerelease reaches users
through an Amber CLI release. A framework release is announced only after the
CLI that pins it passes the vision gate.

1. Ask whether a private security fix belongs in this release, as an owner of
   the organization, before the release branch is cut and again right before
   the tag:

   ```bash
   ruby scripts/check_private_fixes.rb <version to release>
   ```

   It stops the release while an unpublished advisory promises its fix in this
   version or an earlier one, or names no patched version it can read. Keep
   its output private, since it names unpublished advisories. Merge such a fix
   last, through its advisory, because the merge makes it public. Once the
   release is out, publish the advisory with the released version as its
   patched version, and run the script once more.
2. Run the macOS jobs on the exact commit you will tag, and wait for them to
   pass. Pull requests and pushes to `v2-dev` skip macOS (decision 0040), so
   this is the first macOS run of the release's changes. Commit every release
   edit first, then push that commit to a `release/**` branch (which starts the
   run) or run the workflow by hand on it:

   ```bash
   gh workflow run ci.yml -R amberframework/amber --ref <release branch>
   gh run list -R amberframework/amber --workflow ci.yml -e workflow_dispatch \
     -c <full sha of the commit to tag> --json headSha,event,conclusion
   ```

   For a run started by the `release/**` push instead, use `-e push` in the
   same command. The run on the commit to tag must show `conclusion` =
   `success`, with `Crystal 1.22.1 on macos-15`, the macOS linkage job and the
   `macOS` check green. Tag only that commit (step 3); if the branch gains a
   commit, run macOS again on the new one.
   The release notes keep an "Apps with Grant or asset_pipeline" section that
   names the versions to use with this release: the installation guides send
   readers there.
3. Publish the framework prerelease with its tag commit and source archive
   checksum (`scripts/release_checksums.sh`).
4. Move the Amber CLI's generated-app pin to it and release the CLI
   (amberframework/amber_cli `docs/RELEASE_CHECKLIST.md`).
5. Publishing that CLI release starts the vision gate on its own
   (`release: published`, using the release's own `.sha256` assets). To run it
   again by hand, pass the CLI tag, the three archive sha256 values from the
   release's `.sha256` assets, and the current compiler:

   ```bash
   gh workflow run vision-gate.yml -R amberframework/amber_cli \
     -f cli_tag=<CLI tag> \
     -f sha256_darwin_arm64=<archive sha256> \
     -f sha256_linux_arm64=<archive sha256> \
     -f sha256_linux_x86_64=<archive sha256> \
     -f compiler_version=<agent-crystal package version, e.g. 1.22.3-incremental-8_2> \
     -f tap_commit=<40-hex crimson-knight/homebrew-agent-crystal commit>
   ```

   On macOS arm64, ARM64 Linux and x86-64 Linux the gate builds every app the
   CLI generates (sqlite, pg and mysql, each with and without `--tls`, with a
   Post scaffold and a mailer) with the released crystal-alpha and `--release
   --no-debug` only. Each app must link only the OS layer, carry nothing from
   PCRE2, libyaml, zlib, libiconv, GMP, OpenSSL or libsqlite3, and complete a
   Post round trip in production. `--tls` apps must serve HTTPS over TLS 1.3
   with a verified chain and refuse TLS 1.2; pg and mysql apps must hold every
   pooled database connection over TLS 1.3 (read from the server side); sqlite
   apps must pass `integrity_check`. The gate also checks amber and amber-lsp
   from the release archive and from the Homebrew bottles, minecart, and
   crystal-alpha, and a `-Duse_pcre2` control that must fail.
6. Confirm the generated apps pin this framework prerelease: each cell's
   `shard.lock` in the gate evidence names it.
7. Announce the framework release once all three `Vision gate <target>` jobs
   are green, and keep `gate/summary.md` from each platform's
   `vision-gate-<target>` artifact with the release record.
