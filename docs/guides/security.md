# Security

```crystal
require "amber"

class NotesController < Amber::Controller::Base
  def show : String
    response.content_type = "text/html"
    %(<form method="post" action="/">#{csrf_tag}<button>Save</button></form>)
  end

  def create : String
    "saved"
  end
end

Amber::Server.configure do |settings|
  settings.host = "127.0.0.1"
  settings.port = 3000
  settings.security_headers.strict_transport_security = "max-age=86400"
  settings.csrf.trusted_origins = ["http://127.0.0.1:3001"]

  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::CORS.new(
      origins: ["http://127.0.0.1:3000", "http://127.0.0.1:3001"],
      methods: %w[POST],
      headers: %w[Content-Type X-CSRF-TOKEN],
      credentials: true,
    )
    plug Amber::Pipe::Session.new
    plug Amber::Pipe::CSRF.new
  end

  routes :web do
    get "/", NotesController, :show
    post "/", NotesController, :create
  end
end

Amber::Server.start
```

In a project with Amber installed, save this as `security.cr` and run `crystal-alpha run security.cr`. Open `http://127.0.0.1:3000/` and click **Save**. The form sends the hidden `_csrf` field from `csrf_tag` with the [session cookie](cookies-and-sessions.md). The action returns `saved`. A missing or wrong token gives `403 Forbidden` ([spec/amber/docs/security_guide_spec.cr:82](../../spec/amber/docs/security_guide_spec.cr#L82 "serves the form, accepts its session token and refuses a missing token with 403")).

For a separate editor you control on port 3001, list both origins for cross-origin resource sharing (CORS). Only the editor needs an entry in `csrf.trusted_origins`. Cross-site request forgery (CSRF) protection still requires its token ([spec/amber/docs/security_guide_spec.cr:82](../../spec/amber/docs/security_guide_spec.cr#L82 "serves the form, accepts its session token and refuses a missing token with 403"), [spec/amber/pipes/csrf_spec.cr:112](../../spec/amber/pipes/csrf_spec.cr#L112 "accepts only the listed origin and still requires its token")).

## Set response headers and HSTS

Put `Amber::Pipe::SecurityHeaders` before CORS so even a refused preflight keeps `X-Content-Type-Options: nosniff` and `X-Frame-Options: DENY` ([spec/amber/pipes/cors_fetch_protocol_spec.cr:245](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L245 "keeps the headers the SecurityHeaders pipe wrote")). The pipe also sends `Content-Security-Policy: frame-ancestors 'none'` and `Referrer-Policy: strict-origin-when-cross-origin` by default. `Permissions-Policy` and `Cross-Origin-Opener-Policy` are off by default ([spec/amber/pipes/security_headers_spec.cr:108](../../spec/amber/pipes/security_headers_spec.cr#L108 "sends every always-on header with its secure default")).

HTTP Strict Transport Security (HSTS) tells browsers [how long to use HTTPS, in seconds](https://www.rfc-editor.org/rfc/rfc6797.html#section-6.1.1). Amber sends `Strict-Transport-Security: max-age=63072000` by default on HTTPS. Plain HTTP, including the local example, omits it ([spec/amber/pipes/security_headers_spec.cr:193](../../spec/amber/pipes/security_headers_spec.cr#L193 "is sent on an HTTPS request"), [spec/amber/pipes/security_headers_spec.cr:213](../../spec/amber/pipes/security_headers_spec.cr#L213 "is not sent on a plain HTTP request"), [spec/amber/docs/security_guide_spec.cr:95](../../spec/amber/docs/security_guide_spec.cr#L95 "Unexpected HSTS over HTTP")).

Set `security_headers.strict_transport_security` to `""` to omit HSTS even over HTTPS, or `"max-age=0"` to send a zero lifetime. A missing, negative, or repeated `max-age` in a nonempty policy raises `Amber::Exceptions::ConfigurationError` ([spec/amber/pipes/security_headers_spec.cr:166](../../spec/amber/pipes/security_headers_spec.cr#L166 "emits the last accepted HSTS policy on each HTTPS response"), [spec/amber/configuration/security_headers_config_spec.cr:203](../../spec/amber/configuration/security_headers_config_spec.cr#L203 "keeps the last valid setting after each refusal")).

You can also set the HSTS policy and trusted origin in V2 environment YAML. Keep your existing `server` settings ([spec/amber/docs/security_guide_spec.cr:125](../../spec/amber/docs/security_guide_spec.cr#L125 "loads the HSTS policy and trusted origin from the YAML example through AppConfig")).

```yaml
server: {}
security_headers:
  strict_transport_security: "max-age=86400"
csrf:
  trusted_origins: ["http://127.0.0.1:3001"]
```

## Choose which origins can read responses

`Amber::Pipe::CORS.new` defaults to `origins: ["*"]` and `credentials: false`. For a GET with `Origin`, the default response includes `Access-Control-Allow-Origin: *` and omits `Access-Control-Allow-Credentials` ([spec/amber/pipes/cors_spec.cr:74](../../spec/amber/pipes/cors_spec.cr#L74 "allows any origin by default"), [spec/amber/docs/security_guide_spec.cr:64](../../spec/amber/docs/security_guide_spec.cr#L64 "checks the CORS defaults and the example's extra token header"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:136](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L136 "answers any origin with a literal * and no credentials header")). With listed origins, a GET without `Origin` gets `Vary: Origin` but no `Access-Control-Allow-Origin` ([spec/amber/pipes/cors_fetch_protocol_spec.cr:170](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L170 "varies on Origin for a request with no Origin, when origins are listed")).

| Option | What to expect | Proof |
|---|---|---|
| `origins` | Strings and regexes match the whole origin. Changing the case or port of a listed string gives `403`. You can also supply an `Amber::Pipe::CORS::OriginRule` proc. | [spec/amber/pipes/cors_fetch_protocol_spec.cr:367](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L367 "refuses #{description}"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:337](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L337 "matches the whole origin for each side of an alternation"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:468](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L468 "takes an OriginList of strings and rules") |
| `credentials` | With `true`, the pipe echoes the listed origin in `Access-Control-Allow-Origin` and sends `Access-Control-Allow-Credentials: true` and `Vary: Origin`. Combining credentials with `"*"` or `"null"` raises `ArgumentError`. | [spec/amber/pipes/cors_fetch_protocol_spec.cr:146](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L146 "sends credentials only with the listed origin echoed, and Vary: Origin"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:116](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L116 "with credentials, at construction"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:446](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L446 "raises with credentials, at construction and from the setters") |
| `methods`, `headers` | Defaults are `POST PUT PATCH DELETE` and `Accept Content-Type`. The example lists `X-CSRF-TOKEN` so a script can send the token as a header. | [spec/amber/docs/security_guide_spec.cr:64](../../spec/amber/docs/security_guide_spec.cr#L64 "checks the CORS defaults and the example's extra token header"), [spec/amber/docs/security_guide_spec.cr:117](../../spec/amber/docs/security_guide_spec.cr#L117 "Expected the token header to work") |
| `max_age` | `Access-Control-Max-Age` defaults to `0`. Use `0..86400` seconds, or `nil` to omit the header. Values of `-1` and `86401` raise `ArgumentError`. | [spec/amber/docs/security_guide_spec.cr:64](../../spec/amber/docs/security_guide_spec.cr#L64 "checks the CORS defaults and the example's extra token header"), [spec/amber/pipes/cors_spec.cr:39](../../spec/amber/pipes/cors_spec.cr#L39 "sends both edges and omits the header for nil"), [spec/amber/pipes/cors_spec.cr:53](../../spec/amber/pipes/cors_spec.cr#L53 "refuses each out-of-range constructor argument") |
| `expose_headers`, `vary` | Both headers are absent on a default preflight. Set `expose_headers` to list response headers in `Access-Control-Expose-Headers`. With listed origins, `vary: "Other"` gives `Vary: Origin,Other`. | [spec/amber/docs/security_guide_spec.cr:64](../../spec/amber/docs/security_guide_spec.cr#L64 "checks the CORS defaults and the example's extra token header"), [spec/amber/pipes/cors_spec.cr:117](../../spec/amber/pipes/cors_spec.cr#L117 "supports expose multiple header configuration"), [spec/amber/pipes/cors_spec.cr:138](../../spec/amber/pipes/cors_spec.cr#L138 "adds Vary header based on :vary option") |

A preflight is an `OPTIONS` request with `Origin` and `Access-Control-Request-Method`. Without that method header, an allowed `OPTIONS` continues through the pipeline ([spec/amber/pipes/cors_fetch_protocol_spec.cr:272](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L272 "runs the rest of the pipeline as an ordinary cross-origin request")). A successful preflight gets `200`. Amber echoes the method in `Access-Control-Allow-Methods` and any requested header names in `Access-Control-Allow-Headers` ([spec/amber/pipes/cors_fetch_protocol_spec.cr:380](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L380 "is accepted on its method, and answered without Access-Control-Allow-Headers"), [spec/amber/pipes/cors_spec.cr:165](../../spec/amber/pipes/cors_spec.cr#L165 "should set the correct headers"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:86](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L86 "accepts #{requested_headers.inspect} and echoes it")).

- `GET`, `HEAD`, and `POST` pass the method check even if omitted from `methods`. An unlisted `DELETE` gets `403` ([spec/amber/pipes/cors_fetch_protocol_spec.cr:412](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L412 "accepts GET, HEAD and POST without their being listed"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:392](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L392 "is refused when its method is outside the allowlist")).
- Every name in `Access-Control-Request-Headers` must be allowed, ignoring case. One unlisted name gives `403` ([spec/amber/pipes/cors_fetch_protocol_spec.cr:72](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L72 "accepts allowed headers written with whitespace around them and in any letter case"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:52](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L52 "refuses a preflight that names a header outside the allowlist beside an allowed one")). Omit the header when there are no names. An empty value gets `403` ([spec/amber/pipes/cors_fetch_protocol_spec.cr:380](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L380 "is accepted on its method, and answered without Access-Control-Allow-Headers"), [spec/amber/pipes/cors_fetch_protocol_spec.cr:401](../../spec/amber/pipes/cors_fetch_protocol_spec.cr#L401 "is refused when the header is present and empty")).

## Check the origin and token

`Amber::Pipe::CSRF` skips `GET`, `HEAD`, `OPTIONS`, and `TRACE` on the request line. Unsafe methods such as `POST`, `PUT`, `PATCH`, and `DELETE` need a token ([spec/amber/pipes/csrf_request_line_method_spec.cr:84](../../spec/amber/pipes/csrf_request_line_method_spec.cr#L84 "passes only GET, HEAD, OPTIONS and TRACE request lines without a token"), [spec/amber/pipes/csrf_spec.cr:306](../../spec/amber/pipes/csrf_spec.cr#L306 "raises forbidden error for #{method} request")). Overriding a `POST` to `GET` still requires one ([spec/amber/pipes/csrf_request_line_method_spec.cr:56](../../spec/amber/pipes/csrf_request_line_method_spec.cr#L56 "does not reach a GET action without a token, through the pipeline")). Send it in `_csrf` or `X-CSRF-TOKEN` ([spec/amber/docs/security_guide_spec.cr:82](../../spec/amber/docs/security_guide_spec.cr#L82 "serves the form, accepts its session token and refuses a missing token with 403")).

`Amber::Configuration::CSRFConfig` starts with an empty `trusted_origins` list. Use HTTP or HTTPS origins with an optional port. A path, trailing slash, or `*` raises `Amber::Exceptions::ConfigurationError` ([spec/amber/configuration/csrf_config_spec.cr:6](../../spec/amber/configuration/csrf_config_spec.cr#L6 "starts empty and indexes origins at both port boundaries during YAML loading"), [spec/amber/configuration/csrf_config_spec.cr:44](../../spec/amber/configuration/csrf_config_spec.cr#L44 "names #{entry.inspect} when refusing the settings file")).

The CSRF pipe checks the origin before spending a refreshable token ([spec/amber/pipes/csrf_spec.cr:59](../../spec/amber/pipes/csrf_spec.cr#L59 "keeps a refreshable token on refusal, spends it on acceptance and refuses replay")). Even with a valid token, a failed origin check stops the POST before the action runs and returns `403` ([spec/amber/pipes/csrf_spec.cr:87](../../spec/amber/pipes/csrf_spec.cr#L87 "refuses a same-site subdomain with a valid token")).

| `Sec-Fetch-Site` | How a POST passes the origin check | Proof |
|---|---|---|
| `same-origin` or `none` | Both values pass. You still need a token. | [spec/amber/pipes/csrf_spec.cr:43](../../spec/amber/pipes/csrf_spec.cr#L43 "requires a token on a same-origin form and rejects a cross-site submission of that form"), [spec/amber/pipes/csrf_spec.cr:52](../../spec/amber/pipes/csrf_spec.cr#L52 "accepts none or same-origin with a token and refuses untrusted cross-site") |
| `same-site` or `cross-site` | Supply a trusted `Origin`. Trusting `https://editor.example:8443` does not cover port `8444`. | [spec/amber/pipes/csrf_spec.cr:112](../../spec/amber/pipes/csrf_spec.cr#L112 "accepts only the listed origin and still requires its token") |
| Absent, with `Origin` | Match the request scheme, host, and effective port or a trusted origin. HTTP port 80 matches an omitted HTTP port. | [spec/amber/pipes/csrf_spec.cr:197](../../spec/amber/pipes/csrf_spec.cr#L197 "when one component differs"), [spec/amber/pipes/csrf_spec.cr:150](../../spec/amber/pipes/csrf_spec.cr#L150 "compares host names case insensitively and uses the effective HTTP port"), [spec/amber/pipes/csrf_spec.cr:112](../../spec/amber/pipes/csrf_spec.cr#L112 "accepts only the listed origin and still requires its token") |
| Both headers absent | The token alone suffices. Sending `Origin: null` instead fails. | [spec/amber/pipes/csrf_spec.cr:144](../../spec/amber/pipes/csrf_spec.cr#L144 "requires only the token when both headers are absent and refuses a null origin") |

## Keep redirects on your own host

`redirect_to` accepts a path, a reference relative to the request such as `?page=2`, and an `http` or `https` URL with the request's own host and port ([spec/amber/controller/redirect_location_spec.cr:76](../../spec/amber/controller/redirect_location_spec.cr#L76 "accepts #{description}: #{location.inspect}"), [spec/amber/controller/redirect_location_spec.cr:102](../../spec/amber/controller/redirect_location_spec.cr#L102 "accepts #{location.inspect} on #{scheme} with Host #{host.inspect}")). A visitor can put any address in a parameter such as `next`, so pass it on without further options and answer the refusal:

```crystal
require "amber"

class SessionsController < Amber::Controller::Base
  def create
    redirect_to params["next"]? || "/"
  rescue Amber::Exceptions::Controller::Redirect
    redirect_to "/"
  end

  def login_provider
    redirect_to "https://login.example/authorize", allow_other_host: true
  end
end
```

Without the `rescue`, a refused location answers `500`.

| Location | Result | Proof |
|---|---|---|
| Another host or port, `//host`, or `http` from an `https` request | Needs `allow_other_host: true`. Give the option only to locations your application chose. | [spec/amber/controller/redirect_location_spec.cr:140](../../spec/amber/controller/redirect_location_spec.cr#L140 "refuses #{description}: #{location.inspect}"), [spec/amber/controller/redirect_location_spec.cr:155](../../spec/amber/controller/redirect_location_spec.cr#L155 "refuses the step down from https to http on the same host"), [spec/amber/controller/redirect_other_host_spec.cr:36](../../spec/amber/controller/redirect_other_host_spec.cr#L36 "accepts #{location.inspect}") |
| `https` on the same host from an `http` request | Accepted. | [spec/amber/controller/redirect_location_spec.cr:107](../../spec/amber/controller/redirect_location_spec.cr#L107 "accepts the step up from http to https on the same host") |
| Empty, another scheme such as `javascript:`, a control character, a leading space, or a host cut off by a backslash | Refused, with the option too. | [spec/amber/controller/redirect_other_host_spec.cr:83](../../spec/amber/controller/redirect_other_host_spec.cr#L83 "refuses #{location.inspect}"), [spec/amber/controller/redirect_location_spec.cr:178](../../spec/amber/controller/redirect_location_spec.cr#L178 "refuses the backslash form #{location.inspect}"), [spec/amber/controller/redirect_location_spec.cr:226](../../spec/amber/controller/redirect_location_spec.cr#L226 "refuses the control character in #{location.inspect}") |

`redirect_back` applies the same rules to the `Referer` header ([spec/amber/controller/redirect_location_spec.cr:379](../../spec/amber/controller/redirect_location_spec.cr#L379 "refuses a Referer from another host, port or scheme"), [spec/amber/controller/redirect_other_host_spec.cr:108](../../spec/amber/controller/redirect_other_host_spec.cr#L108 "returns to a Referer on another host")). Name a page of your own for a `Referer` that is missing, empty or refused ([spec/amber/controller/redirect_back_fallback_spec.cr:40](../../spec/amber/controller/redirect_back_fallback_spec.cr#L40 "uses the fallback for the Referer #{referer.inspect}")):

```crystal
require "amber"

class PetsController < Amber::Controller::Base
  def update
    redirect_back(fallback_location: "/pets")
  end
end
```

The fallback is checked too ([spec/amber/controller/redirect_back_fallback_spec.cr:71](../../spec/amber/controller/redirect_back_fallback_spec.cr#L71 "refuses an unsafe fallback")). `allow_other_host: true` covers both the `Referer` and the fallback ([spec/amber/controller/redirect_back_fallback_spec.cr:95](../../spec/amber/controller/redirect_back_fallback_spec.cr#L95 "returns to a Referer on another host"), [spec/amber/controller/redirect_back_fallback_spec.cr:102](../../spec/amber/controller/redirect_back_fallback_spec.cr#L102 "accepts a fallback on another host")). Without a fallback, a refused `Referer` raises. A `Referer` that the standard does not allow, such as one that is no URL or holds a user name, then answers `400` ([spec/amber/controller/malformed_referer_spec.cr:165](../../spec/amber/controller/malformed_referer_spec.cr#L165 "answers 400 for a Referer with #{description}: #{referer.inspect}")). One that is missing, or that names a page on another host, answers `500`, because an ordinary visitor can send it and the action needs a page for them ([spec/amber/controller/malformed_referer_spec.cr:195](../../spec/amber/controller/malformed_referer_spec.cr#L195 "answers 500 for #{description}, which the client may send: #{referer.inspect}"), [spec/amber/controller/malformed_referer_spec.cr:210](../../spec/amber/controller/malformed_referer_spec.cr#L210 "answers 500 for a missing and an empty Referer")).

`link_back` holds the `Referer` to the same rules and links to `#` when the page is refused ([spec/amber/controller/helpers/link_back_spec.cr:66](../../spec/amber/controller/helpers/link_back_spec.cr#L66 "links nowhere"), [spec/amber/controller/helpers/link_back_spec.cr:82](../../spec/amber/controller/helpers/link_back_spec.cr#L82 "links to a page on another host")). Pass `allow_other_host: true` to link back to other sites.

Behind a proxy, Amber takes the scheme from `request.scheme` and the host from `Host`. `X-Forwarded-Host` is not read ([spec/amber/controller/redirect_location_spec.cr:271](../../spec/amber/controller/redirect_location_spec.cr#L271 "compares with the scheme a trusted proxy reported and with Host, never X-Forwarded-Host")).

A proxy that ends TLS must do two things. It passes the public `Host` on, and it sends `X-Forwarded-Proto` from an address listed in `server.trusted_proxies`. The list starts with the loopback addresses, so add a proxy that runs on another machine. From an unlisted proxy Amber sees `http` on every request. `https://app.example/x` and `https://app.example:443/x` are still accepted ([spec/amber/controller/redirect_location_spec.cr:289](../../spec/amber/controller/redirect_location_spec.cr#L289 "accepts the public https URL when the proxy ends TLS and reports no scheme")), but so is the step down to `http://app.example/x`, which Amber refuses once it knows the visitor used `https` ([spec/amber/controller/redirect_location_spec.cr:281](../../spec/amber/controller/redirect_location_spec.cr#L281 "disregards the scheme an untrusted peer reported"), [spec/amber/controller/redirect_location_spec.cr:155](../../spec/amber/controller/redirect_location_spec.cr#L155 "refuses the step down from https to http on the same host")).

A proxy that rewrites `Host` hides the public name, so your own public URLs are refused, and so is `redirect_back` ([spec/amber/controller/redirect_location_spec.cr:307](../../spec/amber/controller/redirect_location_spec.cr#L307 "refuses the public URL when the proxy rewrites Host, and accepts its path")). Set the proxy to pass the original `Host` on, for example with `proxy_set_header Host $http_host;` in nginx. The CSRF origin check needs the same setting. Until then, redirect to paths and keep a `fallback_location` in each `redirect_back`.

## Keep error details in the log

Plug `Amber::Pipe::Error` first in each pipeline. Outside development, its 5xx page holds a fixed text and a request id, as JSON, HTML or plain text ([spec/amber/pipes/error_server_fault_spec.cr:68](../../spec/amber/pipes/error_server_fault_spec.cr#L68 "answers a fixed text and a request id in every format in #{environment}")). The log has the exception, its backtrace and the same id ([spec/amber/pipes/error_server_fault_spec.cr:121](../../spec/amber/pipes/error_server_fault_spec.cr#L121 "logs the whole exception once, with the id of the page and the cause")). Search the log for the id a visitor sends you.

Other answers differ:

| Answer | What the client gets | What the log has |
|---|---|---|
| A schema's own 5xx, such as `response_schema_mismatch` | JSON with a `code`, a text Amber wrote and `meta.request_id` ([spec/amber/controller/schema_server_fault_spec.cr:46](../../spec/amber/controller/schema_server_fault_spec.cr#L46 "gives a response outside its contract a request id and logs the broken rules with it")) | The id and what was wrong. There is an exception only when a parser raised one. |
| An exception that a pipe or an action raises when no `Error` pipe is plugged ([spec/amber/pipes/error_server_fault_spec.cr:291](../../spec/amber/pipes/error_server_fault_spec.cr#L291 "leaves the fault of a pipe, after routing, to whoever is outside the pipeline")) | "500 Internal Server Error", without an id | The exception and its backtrace, without an id |
| A request body that cannot be read, or that another library or a registered parser calls malformed | 400 with a text Amber wrote and a request id ([spec/amber/schema/body_fault_spec.cr:522](../../spec/amber/schema/body_fault_spec.cr#L522 "answers 400 with Amber's text for #{described(exception)}, and logs it with the id")) | A warning with the exception and the id |

While a body is read, only a fault known to come from the client's bytes is a 400. Every other exception, such as a database error or a failed key provider, is a 500 like any other ([spec/amber/schema/body_fault_spec.cr:579](../../spec/amber/schema/body_fault_spec.cr#L579 "answers 500 with the fixed text for #{described(exception)}, and logs it once with the id")). The [schema guide](schema-api.md#opt-in-request-body-parsers) lists the classes.

Text from a request is written to the error log with its control characters escaped, so a line break in it cannot forge a log line ([spec/amber/support/logged_exception_spec.cr:119](../../spec/amber/support/logged_exception_spec.cr#L119 "holds #{control.inspect} from the message of a #{exception.class} as an escape")).

Any other 4xx answer keeps the message of its exception ([spec/amber/pipes/error_server_fault_spec.cr:181](../../spec/amber/pipes/error_server_fault_spec.cr#L181 "keeps the messages of the refusals Amber answers with a 4xx")), so write the text of a `BadRequest`, `Forbidden` or `RequestParseError` for the visitor.

`AMBER_ENV` decides which answer goes out. Without it Amber runs in development and shows the exception, so set it on every server that others can reach.

To show a page of your own, define `internal_server_error`. `request_id` is the id in the log ([spec/amber/pipes/error_server_fault_spec.cr:388](../../spec/amber/pipes/error_server_fault_spec.cr#L388 "gives an application's own page the request id, the same one at every call")):

```crystal
require "amber"

class Amber::Controller::Error
  def internal_server_error
    response.content_type = "text/html"
    "<h1>Something went wrong</h1><p>Please quote #{request_id} when you write to us.</p>"
  end
end
```
