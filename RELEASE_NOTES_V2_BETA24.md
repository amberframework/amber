# Amber 2.0.0-beta.24

A small release on top of [beta.23](https://github.com/amberframework/amber/releases/tag/v2.0.0-beta.23).
It keeps the same compiler, dependency pins and configuration.

## Changed

- The [release checklist](docs/RELEASE_CHECKLIST.md) starts by asking for security fixes that are still private.
  `scripts/check_private_fixes.rb` stops a release while an unpublished advisory promises its fix in that version or an earlier one.
- The [installation](docs/beta-installation.md), [first-app](docs/getting-started.md) and [migration](docs/migration-guide.md) guides describe the update as a step you can take now.

## Upgrade notes

From beta.23, change the Amber line in `shard.yml` and update the lock:

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.24
```

```bash
minecart update amber
minecart install --frozen
```

Commit both files. From an older release, follow the
[beta.23 upgrade notes](RELEASE_NOTES_V2_BETA23.md#upgrade-notes) first; they also list the
[versions of Grant and asset_pipeline](RELEASE_NOTES_V2_BETA23.md#apps-with-grant-or-asset_pipeline) that fit.

## Pinned dependencies

| Dependency | Version |
|---|---|
| Crystal | `>= 1.22.0, < 2.0` |
| Beryl | 0.2.10 |
| Mica | 0.10.6 |

`shard.lock` holds the checksum of each.
