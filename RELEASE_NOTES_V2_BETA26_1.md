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

An app that uses Grant or asset_pipeline follows the
[next section](#apps-with-grant-or-asset_pipeline), because all of them move together. Any other app on
beta.26 changes the Amber line in `shard.yml` and updates the lock:

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.26.1
```

```bash
minecart update amber beryl
minecart install --frozen
```

Commit both files. From an older release, follow the
[beta.26 upgrade notes](RELEASE_NOTES_V2_BETA26.md#upgrade-notes) first.

### Apps with Grant or asset_pipeline

Move Grant to [0.32.6](https://github.com/crimson-knight/grant/releases/tag/v0.32.6) in the same step, and
asset_pipeline to 0.45.0 once it is out. All of them require Beryl 0.2.14 and Mica 0.10.6.

```bash
minecart update amber beryl grant asset_pipeline
minecart install --frozen
```

Leave out the name that your app does not use. Read
[Grant's notes](https://github.com/crimson-knight/grant/releases/tag/v0.32.6) first if your app uses
`Grant::SchemaTenant`.

| Shard | Version | Commit | Checksum in `shard.lock` |
|---|---|---|---|
| `grant` | 0.32.6 | `2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2` | `sha256-v2:c29116f168a3e5a4efda8b04d4a27988ac8d15a54de0cf37b5d622a33e706284` |
| `asset_pipeline` | 0.45.0 | on its release page | on its release page |

## Pinned dependencies

| Dependency | Version |
|---|---|
| Crystal | `>= 1.22.0, < 2.0` |
| Beryl | 0.2.14 |
| Mica | 0.10.6 |

`shard.lock` holds the checksum of each.
