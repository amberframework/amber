# Amber 2.0.0-beta.26.1

[Beta.26](https://github.com/amberframework/amber/releases/tag/v2.0.0-beta.26) with Beryl 0.2.14 instead
of 0.2.10, so an app can use Grant 0.32.6. Nothing else in Amber changed.

**Does your app use asset_pipeline?** Update when asset_pipeline 0.45.0 is out. It is the release that
follows this one. asset_pipeline 0.44.3 requires Beryl 0.2.10, so it cannot be installed with this version.

## Security

Beryl 0.2.14 contains the repairs for the three published notices that the
[beta.26 notes](RELEASE_NOTES_V2_BETA26.md#pinned-dependencies) name. Outgoing TLS connections,
`Amber::HTTP2::Client` and the mailer, can reach them; Amber's servers do not. The
[Beryl advisories](https://github.com/amberframework/beryl/security/advisories) have the details.

## Upgrade notes

### Beryl 0.2.14

- An app that names Beryl in its own `shard.yml` asks for 0.2.14 too.
- Each TLS connection without a post-quantum key exchange logs one warning to `beryl.tls`. Set that log
  source's level to change it.
- Beryl no longer supports Intel Macs.
- An app that calls Beryl itself reads the upgrade notes of
  [0.2.13](https://github.com/amberframework/beryl/releases/tag/v0.2.13) and
  [0.2.14](https://github.com/amberframework/beryl/releases/tag/v0.2.14).

### Update the version

From a release older than beta.26, read the
[beta.26 upgrade notes](RELEASE_NOTES_V2_BETA26.md#upgrade-notes) first. Then, in every app:

1. In `shard.yml`, replace Amber's `commit:` or `version:` line:

   ```yaml
   dependencies:
     amber:
       github: amberframework/amber
       version: 2.0.0-beta.26.1
   ```

2. If the app names Beryl, change that line to `version: 0.2.14`.
3. If the app uses Grant, asset_pipeline or crystal-mysql, change their lines too, as the
   [next section](#apps-with-grant-or-asset_pipeline) shows. All of them move in one update.
4. Update the lock. Leave out the names that your app does not use:

   ```bash
   minecart update amber beryl grant asset_pipeline mysql
   minecart install --frozen
   ```

5. Commit `shard.yml` and `shard.lock`.

### Apps with Grant or asset_pipeline

These lines go into `shard.yml` in place of the old `commit:` or `version:` lines, for the shards that
your app uses:

```yaml
dependencies:
  grant:
    github: crimson-knight/grant
    version: 0.32.6
  asset_pipeline:
    github: amberframework/asset_pipeline
    version: 0.45.0
  mysql:
    github: crimson-knight/crystal-mysql
    version: 0.22.2
```

An app with asset_pipeline waits for 0.45.0 before it changes anything. Amber, Grant and
asset_pipeline require Beryl 0.2.14 and Mica 0.10.6. Read
[Grant's notes](https://github.com/crimson-knight/grant/releases/tag/v0.32.6) first if your app uses
`Grant::SchemaTenant`.

**MySQL apps** need crystal-mysql 0.22.2: 0.22.0 and 0.22.1 require Beryl 0.2.10, so
`minecart update` stops with "Unable to satisfy the following requirements" while `shard.yml` names
one of them.

| Shard | Version | Commit | Checksum in `shard.lock` |
|---|---|---|---|
| `grant` | 0.32.6 | `2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2` | `sha256-v2:c29116f168a3e5a4efda8b04d4a27988ac8d15a54de0cf37b5d622a33e706284` |
| `asset_pipeline` | 0.45.0 | on its release page | on its release page |
| `mysql` | 0.22.2 | `afe68eb535ab65347aaf4ad1b46409a05f6214d5` | `sha256-v2:0e45be4225673089b5674125d4025aed59c69c8394aebcf411ca8b50dca74ab0` |

## Pinned dependencies

| Dependency | Version |
|---|---|
| Crystal | `>= 1.22.0, < 2.0` |
| Beryl | 0.2.14 |
| Mica | 0.10.6 |

`shard.lock` holds the checksums of Beryl and Mica.

Released next: asset_pipeline 0.45.0
