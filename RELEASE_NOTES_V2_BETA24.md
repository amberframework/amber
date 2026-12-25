# Amber 2.0.0-beta.24

A security release on top of [beta.23](https://github.com/amberframework/amber/releases/tag/v2.0.0-beta.23).
It keeps the same compiler, dependency pins and configuration.
An app that redirects to another site needs a [small code change](#redirects-to-another-site).

## Security

This release fixes three security issues in the Amber V2 betas. We recommend every V2 app update.

### A CSRF token from before sign-in stayed valid after it

**Affected:** apps on 2.0.0-beta.23 or earlier that use the `CSRF` pipe and call
`regenerate_session!` at sign-in.

`regenerate_session!` gave the session a new id and kept its CSRF token. Someone who could plant a
session cookie in a visitor's browser before sign-in knew that token, and could use it to forge a
form post from the signed-in visitor. In beta.23 the origin check already refuses such a post when
the browser sends `Sec-Fetch-Site` or `Origin`, unless `csrf.trusted_origins` lists the site it
comes from. Earlier betas checked only the token.

`regenerate_session!` now drops the token. The next page that asks for one gets a fresh token, and
the old one is answered with 403. The session keeps its other values.

**What you may notice:** a form that was open in another tab before sign-in needs a reload. A page
that signs in with a script and stays open needs a fresh token before its next post.

**If you can't update yet,** add one line after the call:

```crystal
context.regenerate_session!
context.session.delete(Amber::Pipe::CSRF::CSRF_KEY)
```

Reported by @zohuyhieuzo03. Advisory:
[GHSA-9hq8-6927-x3x7](https://github.com/amberframework/amber/security/advisories/GHSA-9hq8-6927-x3x7).

### A request could write its own lines into the debug log

**Affected:** apps on 2.0.0-beta.23 or earlier that use the `Logger` pipe
and log at `debug`. That is the default level once your app applies `logging.severity`.

The pipe wrote parameter names and values, and session values, into the log as they arrived. A
parameter with a line break could add a false log line, and one with a terminal escape code reached
the terminal of whoever was reading the log.

The pipe now writes control characters as visible escapes, such as `\n` and `\e`, and a byte that
isn't valid UTF-8 as `\x` and two hex digits. Other text is logged as before.

**If you can't update yet,** keep the log level at `info` or higher wherever strangers can reach the
app. Change it where your app sets it:

- The app calls `apply_severity_to_log`, or uses `logging.severity` in `config/logger.cr`: change
  `logging.severity`.
- The app calls `Log.setup_from_env`: change `LOG_LEVEL`.
- The app calls `Log.setup` or `Log.builder.bind` with a level of its own: change that level.
- The app does none of these: it already logs at `info`.

Advisory:
[GHSA-r6gj-4whp-vmwx](https://github.com/amberframework/amber/security/advisories/GHSA-r6gj-4whp-vmwx).

### A redirect could send a visitor to another site

**Affected:** apps on 2.0.0-beta.23 or earlier, back to beta.1, that pass a location from the request
to `redirect_to`, such as `params["next"]`, or that call `redirect_back`.

Both methods sent the browser to any address they were given. A link to your own site, such as
`/login?next=https://evil.example/`, could take a visitor from your sign-in page to a copy of it on
another site. `redirect_back` followed a `Referer` from another site in the same way.

Both now keep the browser on the request's own host and port. They accept a path, a relative
reference such as `?page=2`, or an `http` or `https` URL on that host. Any other site needs
`allow_other_host: true`. An empty location, a control character, a malformed URL and any other
scheme, such as `javascript:`, are refused with the option too. A refusal raises
`Amber::Exceptions::Controller::Redirect`.

**Before you update,** find each redirect to another site and add the option. The
[upgrade notes](#upgrade-notes) show how.

**If you can't update yet,** send visitors only to paths on your own site. This check works in every
beta. It answers anything else with `/`:

```crystal
private def path_on_this_site(location : String?) : String
  return "/" unless location && location.starts_with?('/')
  return "/" if location.starts_with?("//") || location.includes?('\\')
  location.each_char.any?(&.control?) ? "/" : location
end
```

Call `redirect_to path_on_this_site(params["next"]?)`, and replace each `redirect_back` with a
`redirect_to` a page you choose.

Reported by @sivaprasathl57-ctrl. Advisory:
[GHSA-2rf3-3xfm-hcvj](https://github.com/amberframework/amber/security/advisories/GHSA-2rf3-3xfm-hcvj).

## Added

- `redirect_back(fallback_location: "/pets")` names the page to use when the `Referer` header is
  missing, empty or refused.

## Changed

- The [release checklist](docs/RELEASE_CHECKLIST.md) starts by asking for security fixes that are still private.
  `scripts/check_private_fixes.rb` stops a release while an unpublished advisory promises its fix in that version or an earlier one.
- The [installation](docs/beta-installation.md), [first-app](docs/getting-started.md) and [migration](docs/migration-guide.md) guides describe the update as a step you can take now.

## Upgrade notes

### Redirects to another site

An app that redirects to another site, such as a login provider or a payment page, adds
`allow_other_host: true` to that call:

```crystal
redirect_to "https://login.example/authorize", allow_other_host: true
```

- A subdomain counts as another site. A redirect from `example.com` to `app.example.com` needs the
  option, and so does one from `https` to `http` on the same host.
- Leave the option out where the location comes from the request, such as `params["next"]`. A refusal
  that your app doesn't rescue answers `500`. In a sign-in action it also leaves the visitor signed
  out, and with the adapter session store the data of the old session, such as a cart, is lost.
- Rescue `Amber::Exceptions::Controller::Redirect` there and redirect to a page of your own, as the
  [security guide](docs/guides/security.md#keep-redirects-on-your-own-host) shows. The sign-in then
  completes.
- `redirect_back` refuses a `Referer` from another site. Give it a page to use instead:
  `redirect_back(fallback_location: "/pets")`.
- A line break in a location raised `ArgumentError` before. It now raises
  `Amber::Exceptions::Controller::Redirect`.
- Behind a proxy, pass the public `Host` on to Amber, because a full URL to your own site is compared
  with it. List a proxy that ends TLS on another machine in `server.trusted_proxies`, or Amber can't
  refuse a redirect from `https` to `http`.

### Sign-in and logs

- A page that signs in with a script and stays open needs a fresh CSRF token before its next post.
- A tool that reads the `Logger` pipe's debug lines finds a tab or a line break in a value as `\t` or
  `\n`.

### Update the version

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
[version of asset_pipeline](RELEASE_NOTES_V2_BETA23.md#apps-with-grant-or-asset_pipeline) that fits.

### Apps with Grant

Move Grant to [0.32.2](https://github.com/crimson-knight/grant/releases/tag/v0.32.2) with
`version: "0.32.2"`, and if your app requires `grant/adapter/sqlite/grant_engine`,
[check and repair](https://github.com/crimson-knight/grant/blob/v0.32.2/docs/migration/check-and-repair-sqlite-files.md)
its SQLite files before it starts again. Grant 0.32.2 fixes faults in its own SQLite engine that
could lose rows, store duplicate rows or store wrong values.

Its commit is `db6cea351c9b2a7df5821911f035f8bbea3f7ffa`, and its checksum in `shard.lock` is
`sha256-v2:1519e2d2032eeb665ae65b8b1dcedf964d8f7fa3f4ce9415dc369981df06b328`.

## Pinned dependencies

| Dependency | Version |
|---|---|
| Crystal | `>= 1.22.0, < 2.0` |
| Beryl | 0.2.10 |
| Mica | 0.10.6 |

`shard.lock` holds the checksum of each.

## Verification

```text
Tag: v2.0.0-beta.24
Commit: f8f542f406798c284e12acdf111b27d18887844a
Tree: ff7426cf73dc62d4cdcfd9b5b685b7a12c4c540b
Tarball: amber-2.0.0-beta.24.tar.gz
SHA256: 67cd7d0e38fd4431886a077e8f0db2818f499fe8eed9e6efe1f25146bf58e4be
```
