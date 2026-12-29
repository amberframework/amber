# Amber V1 to V2 Migration Guide

This guide covers every breaking change between Amber V1 (1.4.x) and Amber V2, with before/after code examples and step-by-step migration instructions.

## Overview of Breaking Changes

| Change | Impact | Effort |
|--------|--------|--------|
| CLI removed | Project generation, scaffolding | Medium |
| Redis no longer bundled | Session/PubSub configuration | Low |
| YAML.mapping replaced | Any custom YAML types | Low |
| Kilt/Slang removed, ECR only | All templates | High |
| Database drivers removed | shard.yml changes | Low |
| Schema API added | New feature, opt-in | None (additive) |
| Import paths changed | Require statements | Low |
| Configuration restructured | YAML config files | Medium |
| Session security updated | Session configuration | Low |
| HTTPS decided by trusted proxies | Apps behind a TLS-terminating proxy | Low |
| Generated actions declare a return type | Controllers written by `amber generate` | None for code you bring along |

## 1. CLI Extracted from the Framework

The `amber` executable is no longer compiled from the framework repository.
Amber V2 is a library shard, while project creation, generators, the
development watcher, and the LSP ship from the standalone
[`amber_cli`](https://github.com/amberframework/amber_cli) repository.

**Before (V1):**

```bash
amber new my_app
amber generate scaffold Post title:string body:text
amber db create migrate
amber watch
amber routes
```

**After (V2 beta):**

```bash
brew tap crimson-knight/agent-crystal
brew tap amberframework/amber_cli
brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli
brew install amberframework/amber_cli/amber_cli
amber new my_app --type web
cd my_app
minecart install
crystal spec
amber watch
```

The trust line lets Homebrew load the compiler and Minecart formulae that `amber_cli` depends on.

The generated project uses ECR. The CLI pins Amber with a `commit:` line
whose comment names the release (Amber CLI 2.0.24 and 2.0.25 pin `v2.0.0-beta.21`).
Use Crystal 1.22 or later in the 1.x series, and
upgrade the app's dependencies together.

1. When the pinned Amber release is older than 2.0.0-beta.26.1, replace its `commit:` line with
   `version: 2.0.0-beta.26.1` in its `shard.yml`.
2. Open the [release notes](https://github.com/amberframework/amber/releases/tag/v2.0.0-beta.26.1)
   of the Amber release you move to and find "Apps with Grant or asset_pipeline".
   For each of `grant` and `asset_pipeline` that you use, replace the old selector
   with the exact `version:` shown there.
   Every MySQL app must also replace its `mysql` selector with the exact
   `version:` for `crimson-knight/crystal-mysql` in that section.
   [CHANGELOG.md](../CHANGELOG.md) covers upgrades along the way. The
   [MySQL steps of beta.23](../RELEASE_NOTES_V2_BETA23.md#mysql-apps)
   explain the earlier driver change. Use the target release's pin for this upgrade.
   If your app uses Grant's own SQLite engine,
   [check its database files](../RELEASE_NOTES_V2_BETA25.md#apps-with-grant) before it starts again.
3. Run `minecart update amber grant asset_pipeline mysql`, omitting shards the app
   does not use. Check that `shard.lock` lists `amber` at `2.0.0-beta.26.1`.
   Verify the versions and checksums against those release notes,
   commit both files and use `minecart install --frozen` for subsequent installs.

See the [beta installation guide](beta-installation.md) for direct binary installation,
supported platforms, and the exact verification procedure. New web apps use
Grant with SQLite and Micrate migrations by default. Authentication generators
remain preview surfaces during this beta.

## 2. Redis No Longer a Direct Dependency

Sessions and WebSocket pub/sub now use the adapter pattern. Memory adapters are the default and require no external services.

### shard.yml Changes

**Before (V1):**

```yaml
dependencies:
  amber:
    github: amberframework/amber
  redis:
    github: stefanwille/crystal-redis
```

**After (V2):**

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.26.1
  # No redis dependency needed for default configuration
```

### Session Configuration

**Before (V1) -- `config/environments/development.yml`:**

```yaml
session:
  key: "my_app.session"
  store: redis
  redis_url: "redis://localhost:6379"
```

**After (V2) -- `config/environments/development.yml`:**

```yaml
session:
  key: "my_app.session"
  store: "signed_cookie"
  adapter: "memory"
  expires: 3600
```

### Continuing to Use Redis

If your application requires Redis for sessions or pub/sub in multi-server deployments, add a Redis shard such as `stefanwille/crystal-redis`, implement `Amber::Adapters::SessionAdapter`, and register a shared fiber-safe `Redis::PooledClient` instance:

```crystal
require "redis"

class RedisSessionAdapter < Amber::Adapters::SessionAdapter
  def initialize(@redis : Redis::PooledClient)
  end

  def get(session_id : String, key : String) : String?
    @redis.hget(redis_key(session_id), key)
  end

  def set(session_id : String, key : String, value : String) : Nil
    @redis.hset(redis_key(session_id), key, value)
  end

  def delete(session_id : String, key : String) : Nil
    @redis.hdel(redis_key(session_id), key)
  end

  def destroy(session_id : String) : Nil
    @redis.del(redis_key(session_id))
  end

  def exists?(session_id : String, key : String) : Bool
    @redis.hexists(redis_key(session_id), key) == 1
  end

  def keys(session_id : String) : Array(String)
    @redis.hkeys(redis_key(session_id)).map(&.to_s)
  end

  def values(session_id : String) : Array(String)
    @redis.hvals(redis_key(session_id)).map(&.to_s)
  end

  def to_hash(session_id : String) : Hash(String, String)
    @redis.hgetall(redis_key(session_id))
  end

  def empty?(session_id : String) : Bool
    @redis.hlen(redis_key(session_id)) == 0
  end

  def expire(session_id : String, seconds : Int32) : Nil
    if seconds > 0
      @redis.expire(redis_key(session_id), seconds)
    else
      @redis.persist(redis_key(session_id))
    end
  end

  def batch_set(session_id : String, hash : Hash(String, String)) : Nil
    hash.each { |key, value| set(session_id, key, value) }
  end

  def batch(session_id : String, &block : Amber::Adapters::SessionBatchOperations ->) : Nil
    yield BatchOperations.new(session_id, self)
  end

  private def redis_key(session_id : String) : String
    "session:#{session_id}"
  end

  private class BatchOperations < Amber::Adapters::SessionBatchOperations
    def initialize(@session_id : String, @adapter : RedisSessionAdapter)
    end

    def set(key : String, value : String) : Nil
      @adapter.set(@session_id, key, value)
    end

    def delete(key : String) : Nil
      @adapter.delete(@session_id, key)
    end

    def expire(seconds : Int32) : Nil
      @adapter.expire(@session_id, seconds)
    end
  end
end

# Reuse one pooled adapter instance across requests
redis_adapter = RedisSessionAdapter.new(Redis::PooledClient.new(url: ENV["REDIS_URL"]))

Amber::Adapters::AdapterFactory.register_session_adapter("redis") do
  redis_adapter
end
```

Then set your configuration to use server-side adapter storage with `"redis"`:

```yaml
session:
  store: "adapter"
  adapter: "redis"
```

## 3. YAML.mapping Replaced with YAML::Serializable

This is a Crystal language change. The deprecated `YAML.mapping` macro has been replaced with the `YAML::Serializable` module.

**Before (V1):**

```crystal
class Settings
  YAML.mapping(
    name: String,
    port: Int32
  )
end
```

**After (V2):**

```crystal
class Settings
  include YAML::Serializable

  property name : String
  property port : Int32
end
```

All custom YAML-mapped types in your application need to be updated. The change is mechanical: replace `YAML.mapping(...)` with `include YAML::Serializable` and convert each field to a `property` declaration.

## 4. Template Engine Changes (Kilt/Slang Removed, ECR Only)

Amber V2 removes the `kilt` and `slang` dependencies. Templates use Crystal's built-in ECR (Embedded Crystal).

### Syntax Conversion

| Slang | ECR |
|-------|-----|
| `tag.class text` | `<tag class="class">text</tag>` |
| `= expression` | `<%= expression %>` |
| `- code` | `<% code %>` |
| `tag attr="val"` | `<tag attr="val"></tag>` |
| Indentation-based nesting | Explicit closing tags |

### Template Example

**Before (V1) -- Slang template (`show.slang`):**

```slang
h1 Welcome, #{@user.name}
p.description
  = @user.bio
- if @user.admin?
  span.badge Admin
```

**After (V2) -- ECR template (`show.ecr`):**

```ecr
<h1>Welcome, <%= @user.name %></h1>
<p class="description">
  <%= @user.bio %>
</p>
<% if @user.admin? %>
  <span class="badge">Admin</span>
<% end %>
```

### Form Conversion

**Before (V1) -- Slang form:**

```slang
form method="post" action="/users"
  .form-group
    label for="name" Name
    input.form-control type="text" name="name"
  button.btn type="submit" Create
```

**After (V2) -- ECR with V2 form helpers:**

```ecr
<form action="/users" method="POST">
  <%= csrf_tag %>
  <div class="form-group">
    <%= label("name") %>
    <%= text_field("name", class: "form-control") %>
  </div>
  <%= submit_button("Create", class: "btn") %>
</form>
```

### Render Macro Changes

**Before (V1):**

```crystal
render("show.slang")
render("show.slang", layout: "admin.slang")
```

**After (V2):**

```crystal
render("show.ecr")
render("show.ecr", layout: "admin.ecr")
```

### Layout Constant

**Before (V1):**

```crystal
class ApplicationController < Amber::Controller::Base
  LAYOUT = "application.slang"
end
```

**After (V2):**

```crystal
class ApplicationController < Amber::Controller::Base
  LAYOUT = "application.ecr"
end
```

### Migration Steps

1. Rename all `.slang` files to `.ecr`
2. Convert Slang syntax to ECR syntax using the conversion table above
3. Update all `render` calls to reference `.ecr` files
4. Update the `LAYOUT` constant in your ApplicationController to `"application.ecr"`
5. Test each template by visiting its route in the browser

## 5. Schema API for Type-Safe Params

The V2 Schema API is additive. Existing `params["key"]` reads and `params.validation` blocks continue to run after the framework upgrade. The old validator is deprecated, not removed: Amber plans to retain it throughout the initial V2 compatibility window and remove it no earlier than a later minor release such as 2.5. The exact removal release will be announced separately.

Upgrade first, verify the existing application, and then migrate one controller action at a time.

**Before (V1) -- `src/controllers/users_controller.cr`:**

```crystal
def create
  validation = params.validation do
    required(:name) { |value| !value.empty? }
    required(:age) { |value| value.to_i? }
    required(:email) { |value| value.email? }
  end

  unless validation.valid?
    flash[:error] = validation.errors.join(", ")
    return redirect_to "/users/new"
  end

  user = User.create!(
    name: params["name"],
    age: params["age"].to_i,
    email: params["email"]
  )
  redirect_to "/users/#{user.id}"
end
```

**After (V2) -- create `src/schemas/create_user_schema.cr`:**

```crystal
class CreateUserSchema < Amber::Schema::Definition
  additional_properties false

  field :name, String, required: true
  field :age, Int32, required: true, min: 0, max: 150
  field :email, String, required: true, format: "email"
end
```

**Then update `src/controllers/users_controller.cr`:**

```crystal
require "../schemas/create_user_schema"

class UsersController < ApplicationController
  schema :create, CreateUserSchema

  def create
    input = validated_as(CreateUserSchema)

    user = User.create!(
      name: input.name.not_nil!,
      age: input.age.not_nil!,
      email: input.email.not_nil!
    )
    redirect_to "/users/#{user.id}"
  end
end
```

The declared schema is enforced automatically before `create`; no extra validation callback is required. Valid input is normalized once and exposed through typed getters. Invalid input stops the action with a structured HTTP 400, 415, or 422 response.

After successful validation, the controller's `params` wrapper prioritizes normalized schema values and falls back to raw params for undeclared keys. This preserves mixed controllers while the migration is in progress. See the [request and response schema guide](guides/schema-api.md) for response contracts, exact file locations, source mapping, OpenAPI generation, and JSON/CBOR/COSE support.

**Request body formats.** The Schema API parses JSON and form bodies (URL-encoded and multipart), plus bounded CBOR and COSE. XML request parsing was removed before the 2.0.0 release: a request sent as `application/xml`, `text/xml`, or any `+xml` type receives HTTP 415. XML request bodies return later as an opt-in parser built on a pure-Crystal XML library; 415 remains the default. Until then, an application upgrading from a beta that accepted XML either moves those endpoints to JSON or registers its own parser once at boot with `Amber::Schema::Parser::ParserRegistry.register_body_parser("application/xml") { |body| ... }`, returning a `Hash(String, JSON::Any)` and raising `Amber::Schema::MalformedBodyError` for a body it cannot parse, and keeps `application/xml` in the schema's `content_type` list. See the [request and response schema guide](guides/schema-api.md#opt-in-request-body-parsers).

## 6. Database Drivers No Longer Bundled

Amber V1 bundled `pg`, `mysql`, and `sqlite3` as direct dependencies. V2 does not. Add only the database driver you need to your application's shard.yml.

Existing V1 applications can keep their current ORM while upgrading the
framework. The example below keeps Granite deliberately; new CLI-generated V2
applications use Grant instead.

**Before (V1) -- shard.yml:**

```yaml
dependencies:
  amber:
    github: amberframework/amber
  # pg, mysql, sqlite3 pulled in transitively by amber
```

**After (V2) -- shard.yml:**

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.26.1
  pg:
    github: will/crystal-pg
  granite:
    github: amberframework/granite
  # Only include the driver(s) you actually use
```

## 7. Import Path Changes for Internalized Dependencies

The `amber_router` shard has been internalized into the framework. If your code directly referenced `amber_router` types, update the imports.

**Before (V1):**

```crystal
require "amber_router"
```

**After (V2):**

```crystal
# amber_router is now part of Amber itself; no separate require needed
require "amber"
```

Similarly, `backtracer` and `exception_page` are now internal to Amber. Remove any separate `require` statements for these libraries.

## 8. Configuration Changes

V2 uses typed configuration sections organized under a single `AppConfig` class, with support for environment variable overrides.

**Before (V1) -- flat YAML:**

```yaml
name: "my_app"
host: "0.0.0.0"
port: 3000
secret_key_base: "" # your app's secret
redis_url: "redis://localhost:6379"
```

**After (V2) -- typed sections:**

```yaml
name: "my_app"

server:
  host: "0.0.0.0"
  port: 3000
  secret_key_base: "" # your app's secret
  port_reuse: true
  process_count: 1
  ssl:
    key_file: null
    cert_file: null

database:
  url: "postgres://localhost/my_app_dev"

session:
  key: "my_app.session"
  store: "signed_cookie"
  adapter: "memory"
  expires: 3600

logging:
  severity: "debug"
  colorize: true

jobs:
  adapter: "memory"
  workers: 1
  auto_start: false

mailer:
  adapter: "memory"
  default_from: "noreply@example.com"
  smtp:
    host: "localhost"
    port: 587
    use_tls: true
```

### Environment Variable Overrides

Every configuration property can be overridden with an environment variable following the `AMBER_{SECTION}_{KEY}` naming convention:

```bash
AMBER_SERVER_PORT=8080
AMBER_SERVER_SECRET_KEY_BASE="$(cat /etc/my_app/secret_key_base)" # made once with: openssl rand -hex 32
DATABASE_URL=postgres://prod-host/my_app
AMBER_SESSION_STORE=adapter
AMBER_SESSION_ADAPTER=redis
AMBER_MAILER_ADAPTER=smtp
AMBER_MAILER_SMTP_HOST=smtp.example.com
```

Environment variables always take highest priority, overriding both YAML file values and compiled-in defaults.

### Server Configuration Block

`Amber::Server.configure` executes `with self yield instance.settings`, where
`self` is `Amber::Server` for the `pipeline` and `routes` DSL macros and the
yielded block argument is `Amber.settings`.

Keep the block parameter whenever you assign settings in code; in Crystal, bare
assignments like `port = 3000` without an explicit receiver create local
variables instead of mutating `Amber.settings`:

```crystal
Amber::Server.configure do |settings|
  settings.name = "My App"
  settings.host = "0.0.0.0"
  settings.port = 3000
end
```

Omit the block parameter for pipelines and routes:

```crystal
Amber::Server.configure do
  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Logger.new
  end

  routes :web do
    get "/", HomeController, :index
  end
end
```

## 9. Session Security Changes

V2 updates the default session configuration for improved security:

- Default store changed from `redis` to `signed_cookie`
- Session adapter defaults to `"memory"` (no external dependency)
- The `expires` field is an integer (seconds), defaulting to `0` (session cookie)

Review your session configuration and update as needed.

## 10. HTTPS Behind a Reverse Proxy

Production sessions use `Secure` cookies, and Amber emits a `Secure` cookie
only on a request it considers HTTPS. Earlier V2 betas considered a request
HTTPS only when it carried the header `HTTPS: on`, which TLS-terminating
proxies (Caddy, nginx, DigitalOcean App Platform, Cloudflare) do not send.
They send `X-Forwarded-Proto: https` or `Forwarded: proto=https`. Behind such
a proxy the session cookie never arrived, so login and CSRF failed.

Amber now answers "is this request HTTPS" in one place, `request.https?`,
using the new `server.trusted_proxies` setting: a list of IP addresses and
CIDR blocks, loopback only by default. When the immediate peer is in the
list, Amber believes the scheme that proxy appended to `X-Forwarded-Proto`
(or, with `server.trusted_proxy_headers: "forwarded"`, to RFC 7239
`Forwarded`). Requests from any other peer keep their real scheme.

What to change:

1. **Proxy on the same host** (Caddy or nginx forwarding to `127.0.0.1`):
   nothing to configure; the default trusts loopback.
2. **Proxy elsewhere** (App Platform, a load balancer, a proxy container):
   list its addresses.

   ```yaml
   # config/environments/production.yml
   server:
     trusted_proxies:
       - "10.0.0.0/8"
   ```

   or set `AMBER_SERVER_TRUSTED_PROXIES=10.0.0.0/8` in the deployment. List
   only the network your proxies or platform router connect from; an entry
   that covers every address (`"0.0.0.0/0"`, `"::/0"`) is rejected.
3. **Proxy that writes RFC 7239 `Forwarded`** instead of `X-Forwarded-*`:
   set `server.trusted_proxy_headers: "forwarded"` (or
   `AMBER_SERVER_TRUSTED_PROXY_HEADERS=forwarded`). Amber reads only the
   family you name, because a proxy passes the other one through from the
   client.
4. **Delete any workaround pipe** that writes `HTTPS: on` into the request
   (for example one that sets it unconditionally in production). Amber no
   longer reads `HTTPS: on` at all; it reads the proxy's own
   `X-Forwarded-Proto`. If your proxy sends only `HTTPS: on`, configure it
   to send `X-Forwarded-Proto` instead.

The same setting decides the client's IP address. `request.client_ip` and
the `ClientIp` pipe now return the peer's own address for an untrusted peer,
and for a trusted proxy the nearest untrusted hop in `X-Forwarded-For` (or
`Forwarded: for=`), read from the right. Earlier versions took the leftmost
`X-Forwarded-For` entry from any peer, which a client controls; if your app
logged or rate-limited on that value, expect the real address now.

A proxy can also reach Amber over a UNIX socket: set `server.unix_socket`,
and UNIX socket peers are trusted while it is set.

One behavior changes: `HTTPS: on` no longer marks a request as HTTPS, from
any peer, because a proxy passes it through from the client unchanged.
Behind Caddy, nginx or a cloud load balancer nothing else changes, since
they send `X-Forwarded-Proto`.

See the [configuration guide](guides/configuration.md#running-behind-a-tls-terminating-proxy)
for the full rules.

## 11. Security Headers Pipe

V2 adds `Amber::Pipe::SecurityHeaders`. It sends `X-Content-Type-Options`,
`X-Frame-Options`, a `frame-ancestors` `Content-Security-Policy`,
`Referrer-Policy` and, on HTTPS requests, `Strict-Transport-Security` for
this host. `Permissions-Policy` and `Cross-Origin-Opener-Policy` are opt-in.
Its values come from the typed `security_headers` settings section; see the
configuration guide. Plug it into each browser, API and static pipeline
right after `Amber::Pipe::Logger` (before `Static` in a static pipeline):

```crystal
pipeline :web do
  plug Amber::Pipe::Error.new
  plug Amber::Pipe::Logger.new
  plug Amber::Pipe::SecurityHeaders.new
  # ...
end
```

An app that set these headers in its own pipe or a controller filter moves
the values to `security_headers:` in `config/environments/<env>.yml` and
removes that code in the same change. The pipe leaves a header that an
earlier pipe set as it is, but code that runs after it and uses
`headers.add` sends a second value; `headers["Name"] = value` replaces it.

## 12. Generated Actions Declare a Return Type

Newer versions of `amber generate` write actions that declare what they return.
An action may end in a page, a redirect, `halt!` or nothing. If it ends in
another type, such as a `Hash`, the app does not compile.

**Before (V1):**

```crystal
def index
  render("index.ecr")
end
```

**After (V2):**

```crystal
def index : String | Int32 | Nil
  render("index.ecr")
end
```

`render` and `respond_with` return a `String`. `redirect_to` and `halt!` return
an `Int32`. A cached page returns `nil` after it has answered.

Actions without a return type still compile, so controllers from V1 need no
change. Add the type to get the same check. To answer with data, use
`respond_with` instead of ending the action in a `Hash`.

## Dependency Changes Summary

### Remove from shard.yml

- `redis` -- use adapter pattern instead
- `slang` -- use ECR templates
- `kilt` -- use ECR templates
- `micrate` -- handle migrations separately or add explicitly
- `pg` / `mysql` / `sqlite3` -- add only what you need at app level
- `compiled_license` -- removed

### Update in shard.yml

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.26.1
```

### Add to shard.yml (as needed)

```yaml
  # Database driver - pick one or more
  pg:
    github: will/crystal-pg

```

For apps that use Grant, asset_pipeline or crystal-mysql, open the
[release notes](https://github.com/amberframework/amber/releases/tag/v2.0.0-beta.26.1) of the Amber release you move to and pin
the versions under "Apps with Grant or asset_pipeline" alongside Amber.

## Migration Checklist

- [ ] Install Amber CLI 2.0.22 or newer from `amberframework/amber_cli`
- [ ] Update `shard.yml` to point to `amberframework/amber` at `2.0.0-beta.26.1` and remove bundled dependencies
- [ ] Update the app's dependency pins together and verify `minecart install --frozen` with the new lockfile
- [ ] Replace `YAML.mapping` with `YAML::Serializable` in all custom types
- [ ] Rename all `.slang` templates to `.ecr` and convert syntax
- [ ] Update all `render` calls to reference `.ecr` files
- [ ] Update `LAYOUT` constant to `"application.ecr"`
- [ ] Restructure `config/environments/*.yml` files to use typed sections
- [ ] Update session configuration to use adapter pattern
- [ ] Plug `Amber::Pipe::SecurityHeaders` into each browser, API and static pipeline
- [ ] Remove any direct `require "redis"`, `require "amber_router"`, or `require "kilt"` statements
- [ ] Add database drivers explicitly to shard.yml if needed
- [ ] Behind a TLS-terminating proxy, set `server.trusted_proxies` to the proxy's addresses, make sure it sends `X-Forwarded-Proto`, and delete any pipe that writes `HTTPS: on`
- [ ] Test all routes and templates
- [ ] (Optional) Start migrating controller actions to use Schema API
