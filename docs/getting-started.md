# Getting started with Amber V2

## Create the application

On Mac or Linux, [install the tools](release-candidate-1/install.md) and [build a first app](release-candidate-1/first-app.md).
For Windows, see [Windows support](beta-installation.md#windows-x86-64).

The web template uses ECR, Grant models and SQLite. Grant migrations support Micrate SQL and history.
For a server database, add `--database pg` or `--database mysql` to the creation command.

## Manual framework installation

To add Amber to an existing Crystal app, put this dependency in `shard.yml`.

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-rc.1

crystal: ">= 1.22.0, < 2.0"
```

For a beta app, follow the [upgrade guide](release-candidate-1/upgrade.md) first.
Check the version in `shard.lock` (Amber CLI 2.0.24 and 2.0.25 pin `v2.0.0-beta.21`).
If the release is older than 2.0.0-rc.1, replace Amber’s `version:`, `branch:` or `commit:` line with `version: 2.0.0-rc.1`, as shown above.
Update all direct pins together using “Apps with Grant or asset_pipeline” in the [release notes](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1).

For a new lock, run `minecart install`. Check every version, commit and checksum against the release notes.
The lock must list `amber` at `2.0.0-rc.1`; commit it with the manifest.
Use `minecart install --frozen` on later installs.

## Next steps

- [Test an app and report a fault](release-candidate-1/testing.md)
- [Routing](guides/routing.md)
- [Configuration](guides/configuration.md)
- [Schema API](guides/schema-api.md)
- [Background jobs](guides/background-jobs.md)
- [Mailer](guides/mailer.md)
- [Testing](guides/testing.md)
- [Migration from Amber V1](migration-guide.md)
