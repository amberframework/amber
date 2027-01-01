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
   `macOS` check green. Tag only that commit (step 4). If the branch gains a
   commit, run macOS again on the new one.
   The release notes keep an "Apps with Grant or asset_pipeline" section that
   names the versions to use with this release: the installation guides send
   readers there.
3. Check the install set immediately before tagging. The push to `release/**`
   starts a check with the newest published companions. For a manual check,
   use the pushed release branch at the commit you plan to tag. Choose one
   of the two dispatch commands below.

   For a coordinated release, set `follows` to one or two space-separated
   `LIB=VERSION@SHA` entries for `grant` or `asset_pipeline`. Use a newer version
   without the leading `v` and a full lowercase commit SHA for each. Include
   a separate `Released next: LIB VERSION` line for each in the matching
   root file: `RELEASE_NOTES_V2_BETA<N>.md` for `beta.<N>`,
   `RELEASE_NOTES_V2_RC<N>.md` for `rc.<N>` (use `<N>_<patch>` for a patch)
   before pushing the release commit.
   The run always tries the companions you name, also when the published ones
   already work, and stops when a commit carries another version than the one
   you named.

   ```bash
   branch=$(git branch --show-current)
   sha=$(git rev-parse HEAD)

   # Published companions
   gh workflow run install-set.yml -R amberframework/amber --ref "$branch"

   # Coordinated release
   gh workflow run install-set.yml -R amberframework/amber --ref "$branch" \
     -f "follows=${follows:?Set follows to the planned companion pins}"

   # Check the run for the full commit SHA
   gh run list -R amberframework/amber --workflow install-set.yml \
     --commit "$sha" --json headSha,event,conclusion,url
   ```

   Only a green **Installs beside the newest releases** run on the exact
   commit admits the tag. Match `headSha` to `$sha` and confirm the run
   concluded with `success`. Paste the report from the job summary into
   the release page.

   Before this push, write the table of open issues as the last change. Milestones
   and issue titles of 2.0.0 stay as they are from here to the tag:

   ```bash
   GH_TOKEN=$(gh auth token) ruby scripts/open_issue_table.rb
   ```

   To leave out issues, pass the path of a file outside the repository with
   one `OWNER/REPO#N` per line. The page shows their count. For a nonzero count,
   the command adds one checksum in a Markdown comment so the check can detect
   an exchange without printing the IDs. If the omitted set changes or an
   older page has only a positive count, review the exclusions and run the
   command again with that file.

   The same push starts **The known issues match GitHub**. It fails while an
   open issue of `docs/release-candidate-1/open-issues.txt` has no row in
   `known-issues.md`, while a row names a closed issue, while the table differs
   from GitHub, and while GitHub gives no answer. Rows between the `repaired`
   marks are the other way around: each names a closed issue whose repair the
   pinned Grant version does not hold yet. Issues change without a push,
   so run it again right before the tag. A rerun checks the same commit as the
   push that started it.
   Tag only after its last attempt is green on the commit you will tag:

   ```bash
   run=$(gh run list -R amberframework/amber --workflow known-issues.yml \
     --commit "$sha" --limit 1 --json databaseId --jq '.[0].databaseId')
   gh run rerun "$run" -R amberframework/amber
   gh run watch "$run" -R amberframework/amber --exit-status
   ```
4. Tag the verified commit. Run `scripts/release_checksums.sh` with the tag.
   Attach the named archive and include its filename and tree in the release body.
   After tagging, use a fresh consumer app on macOS or Linux with no existing lock.
   Pin Amber to the full tag commit in `shard.yml`.
   Run `minecart install`, check the Amber version and commit in `shard.lock` against the tag,
   then verify the lock with `minecart install --frozen` in a clean copy of the app.
   Publish these three fields together on the release page.

   - **Amber commit** — the full commit from the script.
   - **Amber Minecart checksum** — the entire `sha256-v2:` value under `amber` in the verified consumer lock.
   - **Tarball SHA-256** — the script’s hash of the attached archive.

   Fill the Amber row in the published dependency table with the commit and Minecart checksum.
   After any source edit, repeat the checks on the new commit and regenerate both hashes.
   Publish the prerelease only when all three fields match their sources.
5. Move the Amber CLI's generated-app pin to it and release the CLI
   (amberframework/amber_cli `docs/RELEASE_CHECKLIST.md`).
6. Publishing that CLI release starts the vision gate on its own
   (`release: published`, using the release's own `.sha256` assets). To run it
   again by hand, pass the CLI tag, the three archive sha256 values from the
   release's `.sha256` assets, and the current compiler:

   ```bash
   gh workflow run vision-gate.yml -R amberframework/amber_cli \
     -f cli_tag=<CLI tag> \
     -f sha256_darwin_arm64=<archive sha256> \
     -f sha256_linux_arm64=<archive sha256> \
     -f sha256_linux_x86_64=<archive sha256> \
     -f compiler_version=<agent-crystal package version, e.g. 1.22.3-incremental-12> \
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
7. Confirm the generated apps pin this framework prerelease: each cell's
   `shard.lock` in the gate evidence names it.
8. Announce the framework release once all three `Vision gate <target>` jobs
   are green, and keep `gate/summary.md` from each platform's
   `vision-gate-<target>` artifact with the release record.
