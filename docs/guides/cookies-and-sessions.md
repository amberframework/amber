# Cookies and Sessions

Amber V2 gives every request a `cookies` store (`Amber::Router::Cookies::Store`) with plain, signed, encrypted, and permanent views, and a `session` store (`Amber::Router::Session`) backed by signed cookies, encrypted cookies, or a server-side session adapter.

## Reading and Setting Cookies

```crystal
require "amber"

class PreferencesController < Amber::Controller::Base
  def show : String
    theme = cookies.plain_value("theme") || "light"
    response.content_type = "text/plain"
    "theme=#{theme}"
  end

  def update : String
    cookies.set(
      "theme",
      "dark mode",
      path: "/",
      http_only: true,
      samesite: HTTP::Cookie::SameSite::Lax,
    )
    "updated"
  end

  def destroy : String
    cookies.delete("theme", path: "/")
    "cleared"
  end
end

Amber::Server.configure do
  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Session.new
  end

  routes :web do
    get "/prefs", PreferencesController, :show
    post "/prefs", PreferencesController, :update
    delete "/prefs", PreferencesController, :destroy
  end
end

Amber::Server.start
```

Every controller exposes `cookies`, built from the request's `Cookie` headers with the host name (port stripped, or `nil` when no `Host` header is sent) (`spec/amber/router/cookies/store_spec.cr:42`, `spec/amber/router/cookies/store_spec.cr:114`, `spec/amber/router/cookies/store_spec.cr:120`, `spec/amber/router/cookies/store_spec.cr:127`).

- **URI form encoding and reading plain values:** `cookies.set` and `cookies[name] = value` URI-form-encode the name and value (`URI.encode_www_form`). Read decoded plain values with `cookies.plain_value(name)` (which distinguishes `""` from `nil` and checks the URI-encoded name `set` writes first, then `name` as sent on the wire); the raw `cookies[name]` and `cookies.get(name)` methods read the literal wire name without decoding so literal `+` signs in signed and encrypted cookies stay intact (`spec/amber/router/cookies/store_spec.cr:134`, `spec/amber/router/cookies/store_spec.cr:149`, `spec/amber/router/cookies/store_spec.cr:159`, `spec/amber/router/cookies/store_encoded_names_spec.cr:331`, `spec/amber/router/cookies/store_encoded_names_spec.cr:342`, `spec/amber/router/cookies/store_encoded_names_spec.cr:350`).
- **4,096-byte cookie limit (RFC 6265bis section 5.6):** A cookie's encoded name and encoded value together may be at most `4,096` bytes (`Amber::Router::Cookies::MAX_COOKIE_SIZE`). `4,096` bytes passes; `4,097` bytes raises `Amber::Exceptions::CookieOverflow` without replacing any pending cookie or deletion (`spec/amber/router/cookies/store_spec.cr:179`, `spec/amber/router/cookies/store_spec.cr:187`).
- **Attribute limits and `SameSite`:** `Path`, `Domain`, and each `Extension` attribute value may be at most `1,024` bytes; `1,025` bytes raises `ArgumentError` before modifying the store (`spec/amber/router/cookies_spec.cr:358`, `spec/amber/router/cookies_spec.cr:379`, `spec/amber/router/cookies/store_spec.cr:241`, `spec/amber/router/cookies/store_spec.cr:252`). `samesite:` accepts `HTTP::Cookie::SameSite::Lax`, `Strict`, or `None` (`spec/amber/router/cookies/cookie_security_spec.cr:6`, `spec/amber/router/cookies/cookie_security_spec.cr:14`, `spec/amber/router/cookies/cookie_security_spec.cr:22`); `SameSite::None` without `secure: true` raises `ArgumentError` before queuing anything (`spec/amber/router/cookies/cookie_security_spec.cr:130`).
- **Key matching on raw `HTTP::Cookie` assignment:** Assigning `cookies[name] = HTTP::Cookie.new(...)` checks that `cookie.name == name` byte for byte (case-sensitive) and raises `ArgumentError` without queuing or replacing an earlier cookie if they differ (`spec/amber/router/cookies/store_spec.cr:207`, `spec/amber/router/cookies/store_spec.cr:216`, `spec/amber/router/cookies/store_spec.cr:228`).
- **Deleting cookies:** `cookies.delete(name, path: "/", domain: nil)` queues a single expiration (`Expires` at Unix epoch) only when the cookie was present on the request or already queued, checks the URI-encoded name `set` writes first and falls back to the cookie's own wire name, validates `Path` and `Domain` against the `1,024`-byte cap, and returns the previous wire value (`spec/amber/router/cookies/store_spec.cr:81`, `spec/amber/router/cookies/store_spec.cr:312`, `spec/amber/router/cookies/store_spec.cr:327`, `spec/amber/router/cookies/store_spec.cr:352`, `spec/amber/router/cookies/store_encoded_names_spec.cr:26`, `spec/amber/router/cookies/store_encoded_names_spec.cr:66`). For `cookies.deleted?(name)`, the URI-encoded name `set` writes answers first: it answers `false` while that cookie is on the request or waiting to be set, and `true` while it is waiting to expire; when the store knows nothing under the encoded name, `name` as given answers the same way (`spec/amber/router/cookies/store_encoded_names_spec.cr:313`, `spec/amber/router/cookies/store_encoded_names_spec.cr:360`, `spec/amber/router/cookies/store_encoded_names_spec.cr:374`, `spec/amber/router/cookies/store_encoded_names_spec.cr:385`). To expire cookies owned by `cookies.signed`, `cookies.encrypted`, or `cookies.permanent`, call `delete` and `deleted?` on that store: they act on the cookie's own wire name and return what `get(name)` returned before expiration (`spec/amber/router/cookies/store_encoded_names_spec.cr:480`, `spec/amber/router/cookies/store_encoded_names_spec.cr:495`, `spec/amber/router/cookies/store_encoded_names_spec.cr:510`, `spec/amber/router/cookies/store_encoded_names_spec.cr:689`).
- **Emission and HTTPS guard:** Queued cookies are written as `Set-Cookie` headers once per response — even when the session is untouched or `Amber::Pipe::Session` is not in the pipeline (`spec/amber/pipes/session_and_cookie_emission_spec.cr:196`, `spec/amber/pipes/session_and_cookie_emission_spec.cr:204`, `spec/amber/pipes/session_and_cookie_emission_spec.cr:213`, `spec/amber/pipes/session_and_cookie_emission_spec.cr:285`, `spec/amber/router/cookies/store_spec.cr:262`, `spec/amber/router/cookies/store_spec.cr:271`, `spec/amber/router/cookies/store_spec.cr:281`). A cookie marked `secure: true` is written over HTTPS and withheld over plain HTTP (`spec/amber/router/cookies/store_spec.cr:95`, `spec/amber/router/cookies/store_spec.cr:101`).

## Signed and Encrypted Cookie Stores

```crystal
require "amber"

class AccountCookiesController < Amber::Controller::Base
  def show : String
    plan = cookies.signed["plan"] || "free"
    token = cookies.encrypted["api_token"] || "none"
    response.content_type = "text/plain"
    "plan=#{plan} has_token=#{token != "none"}"
  end

  def update : String
    cookies.signed.set("plan", "pro", http_only: true, samesite: HTTP::Cookie::SameSite::Lax)
    cookies.encrypted.set("api_token", "tok_live_123", http_only: true, samesite: HTTP::Cookie::SameSite::Lax)
    "saved"
  end
end

Amber::Server.configure do
  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Session.new
  end

  routes :web do
    get "/account/cookies", AccountCookiesController, :show
    post "/account/cookies", AccountCookiesController, :update
  end
end
```

Use `cookies.signed` when the browser may see the value but must not alter it (`spec/amber/router/cookies/cookie_security_spec.cr:117`), and `cookies.encrypted` when the browser must neither read nor alter it (`spec/amber/router/cookies/cookie_security_spec.cr:86`).

- **Tampering and corruption return `nil`:** Missing, tampered, or malformed signed and encrypted cookies always read as `nil`, never as an empty string (`spec/amber/router/cookies/cookie_security_spec.cr:66`, `spec/amber/router/cookies/cookie_security_spec.cr:74`, `spec/amber/router/cookies/cookie_security_spec.cr:80`, `spec/amber/router/cookies/cookie_security_spec.cr:95`, `spec/amber/router/cookies/cookie_security_spec.cr:103`, `spec/amber/router/cookies/cookie_security_spec.cr:111`).
- **Bound to the cookie name:** Every signed and encrypted value binds its cookie name into its authentication tag (purpose binding). Copying a valid signed or encrypted value to another cookie name — even one differing by a single character — or presenting an unbound value written without a cookie name reads as `nil` (`spec/amber/router/cookies/cookie_name_binding_spec.cr:23`, `spec/amber/router/cookies/cookie_name_binding_spec.cr:30`, `spec/amber/router/cookies/cookie_name_binding_spec.cr:37`, `spec/amber/router/cookies/cookie_name_binding_spec.cr:44`, `spec/amber/router/cookies/cookie_name_binding_spec.cr:52`, `spec/amber/router/cookies/cookie_name_binding_spec.cr:59`, `spec/amber/router/cookies/cookie_name_binding_spec.cr:66`).
- **Secret rotation and blank secrets:** Both stores sign or seal with `Amber.settings.secret_key_base` and accept cookies written under `Amber.settings.previous_secrets` (`spec/amber/router/cookies/cookie_name_binding_spec.cr:92`, `spec/amber/router/cookies/forged_with_a_blank_secret_spec.cr:111`). Cookies forged with an empty or whitespace secret are always refused (`spec/amber/router/cookies/forged_with_a_blank_secret_spec.cr:90`).
- **Separate from plain form encoding:** Reading through `cookies.signed` or `cookies.encrypted` preserves literal `+` and `%` characters inside the original value without conflicting with plain URI-encoded cookies (`spec/amber/router/cookies/signed_store_spec.cr:5`, `spec/amber/router/cookies/encrypted_store_spec.cr:5`).
- **Literal cookie names on `delete` and `deleted?`:** `cookies.signed` and `cookies.encrypted` use the cookie's own wire name for `set`, `get`, `[]`, `delete` and `deleted?`, expiring only that cookie even when an encoded sibling name is present and returning the verified or decrypted value `get(name)` returned before expiration (`spec/amber/router/cookies/store_encoded_names_spec.cr:480`, `spec/amber/router/cookies/store_encoded_names_spec.cr:495`, `spec/amber/router/cookies/store_encoded_names_spec.cr:689`).

## Permanent Store Encoding (RFC 6265)

```crystal
require "amber"

class LabelController < Amber::Controller::Base
  def show : String
    label = cookies.permanent.get("label") || "default"
    response.content_type = "text/plain"
    label
  end

  def update : String
    cookies.permanent.set(
      "label",
      "a b;café",
      http_only: true,
      samesite: HTTP::Cookie::SameSite::Lax,
    )
    "stored"
  end
end

Amber::Server.configure do
  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Session.new
  end

  routes :web do
    get "/label", LabelController, :show
    post "/label", LabelController, :update
  end
end
```

`cookies.permanent` stores plain string values with a 400-day expiration (the RFC 6265bis maximum cookie lifetime) (`spec/amber/router/cookies/permanent_store_spec.cr:55`).

- **URI form encoding emitting `cookie-octet` only:** `cookies.permanent.set` encodes values with `URI.encode_www_form` so every possible input byte (`0x00..0xFF`) is written using only RFC 6265 `cookie-octet` bytes (`0x21`, `0x23..0x2B`, `0x2D..0x3A`, `0x3C..0x5B`, `0x5D..0x7E`): spaces become `+`, while literal `+`, `;`, `,`, `"`, `\`, and UTF-8 bytes are percent-encoded (`spec/amber/router/cookies/permanent_store_spec.cr:20`, `spec/amber/router/cookies/permanent_store_spec.cr:26`, `spec/amber/router/cookies/permanent_store_spec.cr:34`, `spec/amber/router/cookies/permanent_store_spec.cr:103`).
- **Decoding, literal names, and edge cases:** `cookies.permanent` uses the cookie's own wire name for `set`, `get`, `[]`, `delete` and `deleted?` rather than falling back to or preferring an encoded sibling name (`spec/amber/router/cookies/store_encoded_names_spec.cr:510`, `spec/amber/router/cookies/store_encoded_names_spec.cr:746`, `spec/amber/router/cookies/store_encoded_names_spec.cr:754`). `cookies.permanent.get` decodes the form-encoded value back to the original string, distinguishes an empty value `""` from a missing cookie `nil`, decodes complete percent-escapes, and leaves incomplete or invalid escapes intact (`spec/amber/router/cookies/permanent_store_spec.cr:48`, `spec/amber/router/cookies/permanent_store_spec.cr:127`).
- **4,096-byte encoded limit:** The combined length of the cookie name and its URI-form-encoded value is checked against `4,096` bytes (`Amber::Router::Cookies::MAX_COOKIE_SIZE`). Filling all `4,096` encoded bytes succeeds; `4,097` encoded bytes raises `Amber::Exceptions::CookieOverflow` while keeping any previously queued cookie and its 400-day `Expires` attribute intact (`spec/amber/router/cookies/permanent_store_spec.cr:48`, `spec/amber/router/cookies/permanent_store_spec.cr:55`).

## Cookie Prefixes (`__Host-` and `__Secure-`)

```crystal
require "amber"

class SecureCookiesController < Amber::Controller::Base
  def create : String
    cookies.set("__Secure-prefs", "compact", secure: true, http_only: true)
    cookies.set(
      "__Host-token",
      "v1",
      path: "/",
      secure: true,
      http_only: true,
      samesite: HTTP::Cookie::SameSite::Lax,
    )
    "ok"
  end
end

Amber::Server.configure do
  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Session.new
  end

  routes :web do
    post "/secure-cookies", SecureCookiesController, :create
  end
end
```

Amber enforces the RFC 6265bis section 4.1.3 cookie prefix rules before queueing or replacing any cookie (`spec/amber/router/cookies/cookie_security_spec.cr:152`):

- **`__Secure-` prefix:** Requires `secure: true`. Calling `cookies.set("__Secure-id", "a")` without `secure: true` raises `ArgumentError` and queues nothing (`spec/amber/router/cookies/cookie_security_spec.cr:152`).
- **`__Host-` prefix:** Requires `secure: true`, `path: "/"`, and `domain: nil` (no `Domain` attribute). Omitting `secure: true`, setting a path other than `"/"`, or setting any `domain:` raises `ArgumentError` and leaves any earlier valid cookie intact (`spec/amber/router/cookies/cookie_security_spec.cr:152`).
- **Checked on raw `HTTP::Cookie` objects too:** Assigning a pre-built `HTTP::Cookie` re-validates prefix requirements and stores an internal copy, so mutating attributes before assignment is refused and mutating the caller's object afterward cannot bypass the check (`spec/amber/router/cookies/cookie_security_spec.cr:173`).

## Session Configuration and Stores

```crystal
require "amber"

class SessionsController < Amber::Controller::Base
  def show : String
    user_id = session[:user_id]? || "guest"
    response.content_type = "text/plain"
    "user=#{user_id}"
  end

  def create : String
    # Rotate the session id and reset its lifetime on sign-in to prevent session fixation.
    # This also drops the CSRF token handed out before sign-in.
    context.regenerate_session!
    session[:user_id] = "42"
    "signed in"
  end

  def destroy : String
    session.destroy
    "signed out"
  end
end

Amber::Server.configure do |settings|
  settings.session = {
    "key"                 => "myapp.session",
    "store"               => "encrypted_cookie",
    "expires"             => 3_600,
    "max_age_seconds"     => 86_400,
    "adapter"             => "memory",
    "max_memory_sessions" => 2_500,
  }

  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Session.new
  end

  routes :web do
    get "/session", SessionsController, :show
    post "/session", SessionsController, :create
    delete "/session", SessionsController, :destroy
  end
end
```

Configure sessions in `config/environments/<env>.yml` under `session:` (`spec/amber/configuration/session_config_spec.cr:18`) or with `AMBER_SESSION_*` environment variables (such as `AMBER_SESSION_STORE`, `AMBER_SESSION_MAX_AGE_SECONDS`, and `AMBER_SESSION_MAX_MEMORY_SESSIONS`: `spec/amber/configuration/env_override_spec.cr:489`, `spec/amber/environment/secret_and_session_settings_spec.cr:207`, `spec/amber/configuration/env_override_spec.cr:497`):

```yaml
session:
  key: myapp.session
  store: encrypted_cookie
  expires: 3600
  max_age_seconds: 86400
  adapter: redis
  max_memory_sessions: 2500
```

| Setting | Default | Valid values / range | What it controls | Proof |
|---|---|---|---|---|
| `session.key` | `"amber.session"` | Cookie name string | Name of the session cookie | `spec/amber/configuration/session_config_spec.cr:7` |
| `session.store` | `"signed_cookie"` | `"signed_cookie"`, `"encrypted_cookie"`, `"adapter"`, `"redis"` | Where session data lives | `spec/amber/configuration/session_config_spec.cr:7`, `spec/amber/configuration/session_config_spec.cr:43`, `spec/amber/configuration/session_config_spec.cr:55`, `spec/amber/configuration/session_config_spec.cr:69`, `spec/amber/configuration/session_config_spec.cr:75`, `spec/amber/configuration/session_config_spec.cr:106` |
| `session.expires` | `0` (browser session) | `0..34_560_000` (up to 400 days) | Cookie `Expires` attribute and adapter idle TTL (`0` omits `Expires`) | `spec/amber/configuration/session_config_spec.cr:7`, `spec/amber/configuration/session_config_spec.cr:119` |
| `session.max_age_seconds` | `1_209_600` (14 days) | `1..34_560_000` (up to 400 days) | Hard session lifetime from sign-in or first write in every store | `spec/amber/environment/secret_and_session_settings_spec.cr:137`, `spec/amber/environment/secret_and_session_settings_spec.cr:142`, `spec/amber/environment/secret_and_session_settings_spec.cr:150`, `spec/amber/environment/secret_and_session_settings_spec.cr:160`, `spec/amber/environment/secret_and_session_settings_spec.cr:168` |
| `session.adapter` | `"memory"` | `"memory"` or registered adapter name | Server-side adapter used by `store: adapter` or `store: redis` | `spec/amber/configuration/session_config_spec.cr:7`, `spec/amber/router/session_spec.cr:28` |
| `session.max_memory_sessions` | `10_000` | `>= 1` | Maximum sessions kept by the `memory` adapter (and revoked cookie-session ids in one process) | `spec/amber/configuration/session_config_spec.cr:7`, `spec/amber/configuration/session_config_spec.cr:98`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:41` |

### Choosing a Session Store

- **`signed_cookie` (default) and `encrypted_cookie`:** Keep the entire session JSON inside the visitor's cookie and store nothing on the server (`spec/amber/router/session_spec.cr:6`, `spec/amber/router/session_spec.cr:14`, `spec/amber/router/session_spec.cr:37`). Use `encrypted_cookie` if the session holds values the browser should not read.
- **`adapter` (and `redis`):** Store session fields on the server through `session.adapter` (default `Amber::Adapters::MemorySessionAdapter`) and place only an encrypted `issued_at|session_id` token in the cookie (`spec/amber/router/session_spec.cr:28`, `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr:107`). On each request with `expires > 0`, `Amber::Pipe::Session` calls `session.touch` for sliding expiration, capped so the server record never outlives `max_age_seconds` (`spec/amber/router/session/session_security_spec.cr:177`, `spec/amber/router/session/session_security_spec.cr:189`, `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr:145`).

### Cookie Attributes, Sign-In, Lifetime, and Sign-Out

- **Automatic cookie flags and lazy emission:** Session cookies are always written with `HttpOnly` and `SameSite=Lax`. Outside `development` and `test`, they also include `Secure` and are withheld over plain HTTP (`spec/amber/pipes/session_and_cookie_emission_spec.cr:21`, `spec/amber/pipes/session_and_cookie_emission_spec.cr:35`). Reading a session without changing it writes no `Set-Cookie` header, and a request that touches neither cookies nor session builds nothing (`spec/amber/pipes/session_and_cookie_emission_spec.cr:106`, `spec/amber/pipes/session_and_cookie_emission_spec.cr:223`).
- **Sign-in (`context.regenerate_session!`):** Call `context.regenerate_session!` after authentication to issue a fresh session id, reset the `max_age_seconds` clock, carry over the other session data, and end the session it replaces (`spec/amber/pipes/session_and_cookie_emission_spec.cr:151`, `spec/amber/pipes/session_and_cookie_emission_spec.cr:169`, `spec/amber/router/session/session_security_spec.cr:34`, `spec/amber/router/session/session_security_spec.cr:57`, `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr:82`). Call it again when a signed-in person gains rights or changes a password: the earlier session is refused from then on, in every store, so a copy of its cookie stops working. With a cookie store, use a shared `session.adapter` when the app has several processes, or when the refusal must last through a restart: the default list is in memory, and a restart empties it. A cookie store counts a session as signed in only after `regenerate_session!`: the cookie of any other session stays readable with what it held, so an app that only sets `session[:user_id]` at sign-in must call `regenerate_session!` there. A request that the browser sent with the earlier cookie, and that arrives after the change, reads an empty session. Its response leaves the new cookie alone unless the request writes to its session. A request that read its session before the change and writes to it afterward still answers with the earlier cookie; when that answer arrives last, the person signs in again. Limit how often one person can call such an action: each call adds an id to the revocation list, and when the list is full, the request that adds one more ends every cookie session issued up to and including the second in which the list overflows, whichever second that request read its session in (`spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:424`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:442`). The new session of that request, and every session that starts after the overflow, is accepted (`spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:513`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:548`). `regenerate_session!` also drops the CSRF token, so a form opened before sign-in gets `403` until the page is reloaded (`spec/amber/router/session/sign_in_rotates_csrf_token_spec.cr:114`, `spec/amber/router/session/sign_in_rotates_csrf_token_spec.cr:150`).
- **Sign-out (`session.destroy` and `nil` assignment):** Assigning `session[:user_id] = nil` deletes that key in both cookie and adapter stores (`spec/amber/pipes/session_and_cookie_emission_spec.cr:94`, `spec/amber/router/session/adapter_nil_signs_out_spec.cr:5`). Calling `session.destroy` clears the session and replaces the cookie (`spec/amber/pipes/session_and_cookie_emission_spec.cr:68`, `spec/amber/pipes/session_and_cookie_emission_spec.cr:119`). For cookie sessions that signed in through `regenerate_session!`, `destroy` records the session id on the revocation list for its remaining lifetime so copied cookies stop working immediately, while anonymous sessions are not added to the revocation list (`spec/amber/router/session/session_lifetime_and_sign_out_spec.cr:91`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:92`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:114`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:146`).
- **Lifetime and clock skew:** Every store reads a session at exactly `max_age_seconds` old and rejects a session at `max_age_seconds + 1` seconds (clearing cookie sessions and deleting adapter sessions on the server) (`spec/amber/router/session/session_lifetime_and_sign_out_spec.cr:37`, `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr:48`, `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr:107`, `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr:120`). Sessions that started more than `300` seconds (`SessionConfig::CLOCK_SKEW_SECONDS`) in the future are likewise refused (`spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:179`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:186`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:198`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:209`). A cookie session that starts before the clock has passed the second in which the full revocation list overflowed, for example after the clock was corrected backward, is read at once and has the same lifetime: it carries the clock's second beside its issue time, and its age and those seconds are counted from that (`spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:719`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:745`, `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:786`). It also stays readable after a restart (`spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr:771`).
