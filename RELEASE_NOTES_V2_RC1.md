# Amber 2.0.0-rc.1 for the web

Amber is a web framework for Crystal.
Try the first release candidate on a copy of your app or [test a new app](docs/release-candidate-1/testing.md).
The CLI builds a starter site with HTML, CSS, JavaScript and SQLite.
You can also choose PostgreSQL or MySQL.
A scaffold adds a Grant model, a database migration, a controller, a request schema, pages and tests.

> [!IMPORTANT]
> Grant's own SQLite engine is the default in a new app. It still has known faults that can give wrong data without an error.
> Read [the known issues](docs/release-candidate-1/known-issues.md#sqlite-and-data) before you use your data: several of them can return, change or delete the wrong rows, some on every database.
> [This table](docs/release-candidate-1/known-issues.md#rare-cases-in-grants-own-sqlite-engine) adds the rare cases of the SQLite engine, each with its way around; all others are in the [open issues](https://github.com/crimson-knight/grant/issues?q=is%3Aissue+is%3Aopen+sqlite).
> Choose PostgreSQL for data that matters (`amber new my_app -d pg`): fewer of these faults apply to it.

**Upgrading from a beta?** [Check breaking changes, return types and installed paths](docs/release-candidate-1/upgrade.md#compatibility-since-beta261) before updating.

**Prices on SQLite need care with Grant 0.32.6.** This concerns `Grant::Decimal128` and `Grant::Money` columns.

- With up to 18 digits and decimal places, several calls use the wrong amount or the wrong row without an error. With two decimals, `Product.where(price: 10).delete_all` deletes the product that costs 0.10.
  Filter a price on its own table, by its plain column name, with a value of the column's own type and with two conditions in place of a range. For a joined table, find the ids that way first, then join by id. Store prices with `create!` or `update!` on a record whose primary key is not a price.
- With 19 to 38 digits, amounts compare as text: `order`, ranges and comparisons such as `where(:price, :gteq, low)` can use the wrong rows, and `delete_all` or `update_all` then deletes or changes them. See [Grant #761](https://github.com/crimson-knight/grant/issues/761).
  Check your columns if you generated them from the example `'price:decimal{38,10}'` in the help of `amber generate` (Amber CLI 2.0.19 to 2.0.34).

On every database, some calls that write `Grant::Money` lose or keep the wrong currency.
[How to find and correct wrong prices, and which calls are safe](https://github.com/crimson-knight/grant/issues/762#issuecomment-8261635570).

## What to try first

- Open a form, sign in from another tab and try the form again.
  Reload it to get a fresh CSRF token.
- Check your routes and generated clients.
  Resource names lose extra slashes.
  UUID format checks accept compact and URN forms.
  When an action declares no response, OpenAPI lists it under `default`.
- Compile your channel hooks and validation blocks.
  Amber flags signatures it could previously skip.
- Start the server with your deployment settings.
  Amber checks HTTP/2 settings even when HTTP/2 is off.
- Try a slow upstream service.
  The client’s request deadline includes connection setup and reads of buffered HTTP/2 data.
- If you restart a worker you built, check that it finishes the current job before polling again.

## Security

**A form field named `id` could replace the id in the address.** In beta.5 to beta.26.1, `PUT /posts/1` with `id=2` in the form changed post 2 in a generated scaffold.
The address now wins. See [the notice](https://github.com/amberframework/amber/issues/2510) if you cannot update yet.
In an action with a request schema, a schema field named like a route parameter now reads the address, not the request body. If your app needs the body's value, give the field `source: Amber::Schema::ParamSource::Body` or another name.

**An app with only one of its two TLS files no longer starts.** Before rc.1 it served plain HTTP without a warning.
Set both `server.ssl.key_file` and `server.ssl.cert_file` to serve HTTPS, or remove both to serve plain HTTP. An environment variable set to nothing is refused too, so unset it.
See [Amber #2512](https://github.com/amberframework/amber/issues/2512).
The check needs to receive the setting. An app with the older flat settings file, or without a settings file in development, ignores `AMBER_SERVER_SSL_KEY_FILE` and `AMBER_SERVER_SSL_CERT_FILE` and still serves plain HTTP ([Amber #2515](https://github.com/amberframework/amber/issues/2515)). Check that the startup line shows `https://`.
[HTTPS from your app](docs/guides/https.md) has every step for macOS and Linux.

**OpenSSL is a build choice again.** Beryl stays the default for HTTPS and mail. Build with `-Duse_openssl` if your mail server offers only TLS 1.2.
With that build and HTTPS on, the app does not start on Ubuntu 24.04 until you set `server.ssl.key_exchange_groups: [x25519, secp256r1]`. Its OpenSSL 3.0 lacks the first group in Amber's default list, and the error names the setting.
See [the configuration guide](docs/guides/configuration.md#serving-https-from-the-app-require-ambertls).

With the `signed_cookie` and `encrypted_cookie` stores and `session.adapter: memory`, a session that was signed out or replaced stays refused in the process that recorded it, even when its full list of revoked sessions overflows.
It also stays refused when the server’s clock ran ahead and is corrected.
With several processes, or to keep sign-outs across a restart, use a shared adapter. It was not affected.

From beta.26, move Beryl from 0.2.10 to 0.2.14. Beta.26.1 already uses it.
The certificate verification and Compatibility AES fixes shipped in Beryl before rc.1.
See [Beryl 0.2.12](https://github.com/amberframework/beryl/releases/tag/v0.2.12) and [0.2.14](https://github.com/amberframework/beryl/releases/tag/v0.2.14).

CORS returns copies of its lists.
Assign the whole list to change the policy.
Mail refuses an attachment’s file name or a display name in quotes that holds a character that sets the reading direction.

## Choose your path

[Install Amber CLI 2.0.35](docs/release-candidate-1/install.md) and [build a first app](docs/release-candidate-1/first-app.md).
For an existing app, follow the [upgrade guide](docs/release-candidate-1/upgrade.md), including the section for Amber 1.x.
Check [known issues](docs/release-candidate-1/known-issues.md) before migrating a database.

### Apps with Grant or asset_pipeline

Follow the [upgrade steps for your starting version](docs/release-candidate-1/upgrade.md#update-the-dependencies).
Replace each old `version:`, `branch:` or `commit:` with the exact `version:` below. Update all direct pins together.
Asset Pipeline 0.44.3 requires Beryl 0.2.10.
Use Asset Pipeline 0.45.0 with the Grant version listed below.

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-rc.1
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

Leave out the shards your app does not use.

## Pinned dependencies

Use Crystal 1.22.0 or later in the 1.x series.
Compare each version and checksum with `shard.lock` on macOS or Linux.
Check the commit wherever the lock records one.
Only MySQL apps need `mysql`.

| Shard | Version | Commit | Minecart checksum |
|---|---|---|---|
| amber | 2.0.0-rc.1 | [Amber commit](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1) | [Amber Minecart checksum](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1) |
| beryl | 0.2.14 | `af2e750604e45348df12811db25b1655908d11b4` | `sha256-v2:3a8f5e5f371e3b407eb89e41dea8ebdc6aeeae0c48af4a550aa4fcc85e2492e2` |
| mica | 0.10.6 | `6ca707ab9a78413087b37b6c9863f72c37ccea9c` | `sha256-v2:a4d4122ca665db1ee2a15699b2aba8134ac1e8b1e15720e0940b8bbb81d4e58d` |
| grant | 0.32.6 | `2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2` | `sha256-v2:c29116f168a3e5a4efda8b04d4a27988ac8d15a54de0cf37b5d622a33e706284` |
| asset_pipeline | 0.45.0 | `f585e791b462632c8d71d28c6afc1273b2b0d1ba` | `sha256-v2:4eeca3dc5c99a2094f5f33b1d4545c87a847401f0b9994932f03f547d6a876f0` |
| db | 0.15.0 | Version pin | `sha256-v2:e7bed32e11b4d05384a5f2795808ac86682594a390c3c7b5a12d7e961f7b07f8` |
| mysql | 0.22.2 | `afe68eb535ab65347aaf4ad1b46409a05f6214d5` | `sha256-v2:0e45be4225673089b5674125d4025aed59c69c8394aebcf411ca8b50dca74ab0` |

### Read the lock

A commit pin adds `+git.commit.` and the full commit to the version. A version pin gives the version alone.
For example, a generated app records these lines under `grant` and `beryl` respectively.

```yaml
grant:
  version: 0.32.6+git.commit.2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2
  checksum: sha256-v2:c29116f168a3e5a4efda8b04d4a27988ac8d15a54de0cf37b5d622a33e706284
beryl:
  version: 0.2.14
  checksum: sha256-v2:3a8f5e5f371e3b407eb89e41dea8ebdc6aeeae0c48af4a550aa4fcc85e2492e2
```

For Amber, use **Amber commit** and **Amber Minecart checksum** on the [rc.1 release page](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1).
Both lock forms require the full `sha256-v2:` value. Stop if a value is missing or differs.

## Verify the download

Download `amber-2.0.0-rc.1.tar.gz` from the [Amber release](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1).
Choose the named attachment, since GitHub also offers automatic source archives.

The release page lists the commit, the tree and the SHA-256 of that file.

In the download folder, run the command for your system.

**macOS**

```bash
shasum -a 256 amber-2.0.0-rc.1.tar.gz
```

**Linux**

```bash
sha256sum amber-2.0.0-rc.1.tar.gz
```

Compare all 64 digits with **Tarball SHA-256** on the release page.
Stop if the digest is missing or differs.
Minecart checks the installed source separately.

## Feedback

[Report a fault](docs/release-candidate-1/testing.md) or read the [full changelog](https://github.com/amberframework/amber/blob/v2.0.0-rc.1/CHANGELOG.md).
Thank you to everyone who tried a beta and shared a small example of a problem.
