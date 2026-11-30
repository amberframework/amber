# Amber V2 framework release checklist

Generated apps pin a framework version, so a framework prerelease reaches users
through an Amber CLI release. A framework release is announced only after the
CLI that pins it passes the vision gate.

1. Publish the framework prerelease with its tag commit and source archive
   checksum (`scripts/release_checksums.sh`).
2. Move the Amber CLI's generated-app pin to it and release the CLI
   (amberframework/amber_cli `docs/RELEASE_CHECKLIST.md`).
3. Run the vision gate against that CLI release:

   ```bash
   gh workflow run vision-gate.yml -R amberframework/amber_cli \
     -f cli_tag=<CLI tag> \
     -f sha256_darwin_arm64=<archive sha256> \
     -f sha256_linux_arm64=<archive sha256> \
     -f sha256_linux_x86_64=<archive sha256>
   ```

   On macOS arm64, ARM64 Linux and x86-64 Linux it builds every app the CLI
   generates (sqlite, pg and mysql, each with and without `--tls`, with a Post
   scaffold and a mailer) with the released crystal-alpha and `--release
   --no-debug` only. Each app must link only the OS layer, carry nothing from
   PCRE2, libyaml, zlib, libiconv, GMP, OpenSSL or libsqlite3, serve HTTPS over
   TLS 1.3 with a verified chain, hold every pooled database connection over
   TLS 1.3 (read from the server side), and complete a Post round trip in
   production. The amber, minecart and crystal-alpha binaries are checked too.
4. Announce the framework release once all three `Vision gate <target>` jobs
   are green, and keep each platform's `gate/summary.md` artifact with the
   release record.
