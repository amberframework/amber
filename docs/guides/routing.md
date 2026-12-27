# Routing

Amber V2 includes an internalized router that is significantly faster than the original `amber_router` shard. Routes are defined using a macro-based DSL inside `Amber::Server.configure`, supporting all HTTP methods, RESTful resources, namespaces, WebSocket routes, route constraints, API versioning, and named routes.

## Quick Start

```crystal
Amber::Server.configure do
  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Logger.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::Session.new
    plug Amber::Pipe::Flash.new
    plug Amber::Pipe::CSRF.new
  end

  routes :web do
    get "/", HomeController, :index
    resources "users", UsersController
  end
end
```

## Route Definition

Routes map an HTTP method and URL pattern to a controller and action.

### HTTP Methods

```crystal
routes :web do
  get    "/items",     ItemsController, :index
  post   "/items",     ItemsController, :create
  put    "/items/:id", ItemsController, :update
  patch  "/items/:id", ItemsController, :update
  delete "/items/:id", ItemsController, :destroy
  head   "/items",     ItemsController, :index
end
```

All available route methods: `get`, `post`, `put`, `patch`, `delete`, `options`, `head`, `trace`, `connect`.

Method names are case-sensitive. A request for `PATCH /items/1` reaches the update action above. An unimplemented token such as `patch` or `M-SEARCH` gets `501 Not Implemented` even on a missing path. Amber sends this response before the route's pipes run, including CSRF. When any pipeline includes `SecurityHeaders`, Amber applies the application-wide security headers to the 501 response. An invalid method such as `GE(T` gets `400 Bad Request` when the server reads the HTTP/1.1 request line.

For a recognized method, Amber answers `405 Method Not Allowed` with an `Allow` header when only other methods are available on that path. A missing path gets `404 Not Found`.

When you define a `get` route, a corresponding `head` route is automatically added. When you define any route other than `trace`, `connect`, `options`, or `head`, a corresponding `options` route is automatically added.

That `options` route answers from the route table: `204 No Content` with an `Allow` header listing the methods drawn for the path that the request can use. It runs no filter and no action. A CORS pipe in the pipeline adds its headers or answers the preflight. To answer `OPTIONS` with your own action, draw an `options` line before the other lines for that path.

### URL Parameters

Use `:param` syntax for dynamic URL segments:

```crystal
routes :web do
  get "/users/:id",            UsersController, :show
  get "/users/:user_id/posts", PostsController, :index
end
```

Before matching, the router compares paths in normalized form (RFC 3986
section 6.2.2): an escaped unreserved character equals the character itself
(`/users/%41` matches `/users/A`), while an escaped reserved character stays
distinct from the delimiter (`%2F` never splits a segment). A capture keeps
reserved escapes and `%25` encoded and decodes the rest, so `a%20b` arrives as
`a b`. A malformed escape (`%2`, `%3G`) matches no route. A request path
with a `.` or `..` segment, written plainly or escaped, matches no route (see
[decision 0012](../decisions/0012-paths-with-empty-or-dot-segments-match-no-route.md)). Route declarations follow the same comparison rules: their dot
segments are resolved when they are drawn, the verb stays fixed, and a
declaration with a malformed escape raises `ArgumentError` before any of its
paths is added.

Parameters are accessible in the controller via `params`:

```crystal
class UsersController < ApplicationController
  def show
    user_id = params["id"]
    # ...
  end
end
```

### Glob Parameters

Use `*` for catch-all segments. A glob takes one or more whole segments, so
`/files/*path` matches `/files/a` and `/files/a/b`, never `/files` itself.
A route has at most one glob: a route with two (`/a/*first/b/*second`)
never matches, which keeps every lookup linear in the request's length. One
position in the tree holds one glob: give globs at the same position the
same name, or a later glob replaces the earlier one and every route below
it. `amber routes --check` reports both.

```crystal
routes :web do
  get "/files/*path", FilesController, :show
end
```

A glob accepts a path of any length; no tail depth, word count or rule count
refuses a request. The figures in the router's source are storage and filter
thresholds, not accepted lengths. A lookup keeps 64 tail segments on its stack
and moves deeper ones to an array allocated only for that request. A tail
filter compares up to 32 fixed words and asks up to 8 parameter rules one by
one. When routes of several lengths ask 16 or fewer distinct rules, it keeps
up to 512 of their answers on its stack; with more rules it keeps none. Past any of these it checks each
candidate in full or judges the answer afresh. Each threshold changes only how
much work a lookup does, never which route it returns.

## Resources

The `resources` macro generates all seven RESTful routes for a resource:

```crystal
routes :web do
  resources "posts", PostsController
end
```

This generates:

| HTTP Method | Path | Action | Description |
|------------|------|--------|-------------|
| GET | `/posts` | `:index` | List all posts |
| GET | `/posts/new` | `:new` | New post form |
| POST | `/posts` | `:create` | Create a post |
| GET | `/posts/:id` | `:show` | Show a post |
| GET | `/posts/:id/edit` | `:edit` | Edit post form |
| PUT/PATCH | `/posts/:id` | `:update` | Update a post |
| DELETE | `/posts/:id` | `:destroy` | Delete a post |

### Spelling the Name

`resources "posts"`, `"/posts"`, `"posts/"` and `:posts` draw the same routes,
in a namespace or outside one. Slashes at the ends of the name are dropped, and
repeated ones count once.

### Limiting Resource Actions

```crystal
# Only generate specific actions
resources "posts", PostsController, only: [:index, :show]

# Generate all except specific actions
resources "posts", PostsController, except: [:destroy]
```

### Routes Inside a Resource

Routes written in a `resources` block are scoped under the resource's path,
as `namespace` scopes them, and are drawn before the resource's own routes:

```crystal
routes :web, "/admin" do
  resources "/users", UsersController, only: [:show] do
    post "/login", UsersController, :login     # POST /admin/users/login
    get "/profile", UsersController, :profile  # GET /admin/users/profile
  end
end
```

Because the block comes first, `GET /admin/users/profile` reaches `:profile`
rather than `:show` with `profile` as its id. Routes after the block are not
scoped under the resource.

A `resources` inside the block is drawn under the outer resource's path, with no
id segment for the outer resource:

```crystal
routes :web do
  resources "users", UsersController, only: [:show] do
    resources "posts", PostsController, only: [:show] # GET /users/posts/:id
  end
end
```

So `GET /users/5/posts/7` gets 404.

`constraints:` applies to the seven standard routes (index, new, create, show,
edit, update and destroy). Routes in the block are not given it:

```crystal
routes :web do
  resources "users", UsersController, constraints: {"id" => :numeric} do
    get "/reports/:id", ReportsController, :show # any id: /users/reports/q3
  end                                            # /users/abc gets 404
end
```

A block route that draws `:id` in the same place as the resource is drawn first,
so its rule is the rule for that segment (see [Which Route
Wins](#which-route-wins)). Give it the same rule:

```crystal
resources "users", UsersController, constraints: {"id" => :numeric} do
  get "/:id/photos", PhotosController, :index, {"id" => :numeric}
end
```

Without the rule on `/:id/photos`, `GET /users/abc` reaches `:show`.

## Namespaces

Group routes under a URL prefix:

```crystal
routes :web do
  namespace "/admin" do
    resources "users", Admin::UsersController
    resources "posts", Admin::PostsController
  end
end
```

This generates routes like `/admin/users`, `/admin/posts`, etc.

### Nested Namespaces

```crystal
routes :web do
  namespace "/api" do
    namespace "/v1" do
      resources "items", Api::V1::ItemsController
    end
  end
end
```

## Pipelines

Pipelines are ordered sequences of middleware (pipes) that process requests before they reach the controller. Define pipelines and assign routes to them. A WebSocket handshake runs no pipes; see [WebSocket Routes](#websocket-routes).

```crystal
Amber::Server.configure do
  # Define pipelines
  pipeline :web do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Logger.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::Session.new
    plug Amber::Pipe::Flash.new
    plug Amber::Pipe::CSRF.new
  end

  pipeline :api do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::Logger.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::CORS.new
  end

  pipeline :static do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::Static.new("./public")
  end

  # Assign routes to pipelines
  routes :web do
    get "/", HomeController, :index
    resources "users", UsersController
  end

  routes :api do
    get "/api/items", Api::ItemsController, :index
    post "/api/items", Api::ItemsController, :create
  end

  routes :static do
    get "/*", Amber::Controller::Static, :index
  end
end
```

### Built-in Pipes

| Pipe | Description |
|------|-------------|
| `Amber::Pipe::Error` | Error handling and exception pages. An error page is the whole answer: a body the failed action had started, the headers that described or cached that body (`ETag`, `Cache-Control`, `Content-Encoding` and the like) and the cookies it set are dropped, and the page is sent with `Cache-Control: no-store` |
| `Amber::Pipe::Logger` | Request logging |
| `Amber::Pipe::Session` | Session management |
| `Amber::Pipe::Flash` | Flash messages |
| `Amber::Pipe::CSRF` | CSRF protection |
| `Amber::Pipe::CORS` | Cross-Origin Resource Sharing, as the Fetch standard's CORS protocol: `origins:` lists the origins that may read responses (`"*"` for any), a string is compared with the whole origin and a `Regex` must match the whole origin (as if written between `\A` and `\z`), a preflight passes only when its method and every header it names are allowed (`GET`, `HEAD` and `POST` are always allowed, and a preflight may name no headers), and `credentials: true` needs listed origins (with `"*"` or `"null"` it raises `ArgumentError`). The origin is read from the `Origin` header only |
| `Amber::Pipe::SecurityHeaders` | Browser security headers (`X-Content-Type-Options`, `X-Frame-Options`, `Content-Security-Policy: frame-ancestors`, `Referrer-Policy`, `Strict-Transport-Security` on HTTPS requests, and opt-in `Permissions-Policy` and `Cross-Origin-Opener-Policy`); values from the `security_headers` settings section |
| `Amber::Pipe::Static` | Static file serving |
| `Amber::Pipe::PoweredByAmber` | Adds X-Powered-By header |
| `Amber::Pipe::ClientIp` | Client IP detection |

## Route Constraints

Constraints restrict which requests can match a route based on headers, host, subdomain, or other criteria.

### Using Constraints

```crystal
routes :web do
  constraint(Amber::Router::Constraints::Host.new("admin.example.com")) do
    resources "users", Admin::UsersController
  end

  constraint(Amber::Router::Constraints::Subdomain.new("api")) do
    get "/items", Api::ItemsController, :index
  end

  constraint(Amber::Router::Constraints::Header.new("X-Api-Version", "2")) do
    resources "items", Api::ItemsController
  end

  constraint(Amber::Router::Constraints::Accept.new("application/json")) do
    get "/data", DataController, :index
  end
end
```

### Built-in Constraint Types

| Constraint | Description |
|-----------|-------------|
| `Constraints::Host` | Match by full hostname |
| `Constraints::Subdomain` | Match by subdomain |
| `Constraints::Header` | Match by request header value |
| `Constraints::Accept` | Match by a media type the `Accept` header lists (see below) |

`Constraints::Accept` reads each comma-separated entry of the `Accept`
header, ignoring case, and skips an entry whose weight is zero (`;q=0`), since
that entry refuses the type:

- `Accept.new("application/json")` matches `application/json`,
  `application/*` and `*/*` (what `curl` and most HTTP libraries send). It
  does not match a type with a suffix, such as `application/ld+json`.
- `Accept.new("application/vnd.myapp", "v1")` matches
  `application/vnd.myapp.v1` with or without a suffix (`+json`, `+xml`). It
  does not match `application/vnd.myapp.v10+json` or a wildcard range: the
  client names the version it wants.

### URL Parameter Constraints

A route can require each of its parameters to have a given shape. The last
argument of a route (or `constraints:` on `resources`) maps a parameter name to
a rule. A rule judges the whole segment after the router decodes its
unreserved escapes (letters, digits, `-`, `.`, `_` and `~`, RFC 3986 section
6.2.2.2), so `:numeric` accepts `/users/%34%32` as `42`. Reserved escapes such
as `%2F` and `%3F`, and an escaped percent sign `%25`, stay encoded. A request
whose segment fails the rule does not match the route, so the router tries the
next one.

```crystal
routes :web do
  get "/users/:id", UsersController, :show, {"id" => :numeric}
  get "/posts/:slug", PostsController, :show, {slug: :slug}
  get "/objects/:key", ObjectsController, :show, {"key" => :uuid}
  get "/codes/:code", CodesController, :show,
    {"code" => Amber::Router::ParamConstraints::NUMERIC.with_length(3)}
  get "/posts/:state", PostsController, :index,
    {"state" => Amber::Router::ParamConstraints::OneOf.new("draft", "published")}
  resources "orders", OrdersController, constraints: {"id" => :numeric}
end
```

| Preset | Matches |
|--------|---------|
| `:numeric` | one or more ASCII digits |
| `:alpha` | one or more ASCII letters |
| `:alnum` | one or more ASCII letters and digits |
| `:hex` | one or more hexadecimal digits, either case |
| `:slug` | lowercase `a-z0-9` runs joined by single hyphens (`my-post-2`) |
| `:uuid` | a hyphenated UUID, either case |

Each preset is also a constant in `Amber::Router::ParamConstraints`
(`NUMERIC`, `ALPHA`, `ALNUM`, `HEX`, `SLUG`, `UUID`). The character presets
take `with_length(n)` or `with_length(min, max)`, and
`ParamConstraints::CharacterRun.new("ticket_code", 'A'..'Z', '_')` builds a
rule from your own ASCII characters. A symbol that is not a preset raises
`ParamConstraints::UnknownPresetError` when the routes are drawn.

For any other shape, write a rule. A one-off rule can be a block:

```crystal
json_file = Amber::Router::ParamConstraints::Custom.new("json_file", &.ends_with?(".json"))
get "/files/:name", FilesController, :show, {"name" => json_file}
```

A rule you reuse reads better as its own type:

```crystal
struct EvenPageNumber
  include Amber::Router::ParamConstraint

  def matches?(segment : String) : Bool
    if page_number = segment.to_i?
      page_number.even?
    else
      false
    end
  end

  # The label route listings show for this rule.
  def to_s(io : IO) : Nil
    io << "even_page_number"
  end
end

get "/pages/:number", PagesController, :show, {"number" => EvenPageNumber.new}
```

The built-in rules read each byte of the segment once, so the router's
matching time grows linearly with the path's length and Amber's router uses no
regular-expression engine. Keep custom rules linear too: they run on every
request that reaches their segment.

## API Versioning

The `api_version` macro supports three versioning strategies:

### URL-Based (Default)

```crystal
routes :api do
  api_version "v1", strategy: :url do
    get "/items", Api::V1::ItemsController, :index
  end

  api_version "v2", strategy: :url do
    get "/items", Api::V2::ItemsController, :index
  end
end
```

Generates routes: `/v1/items`, `/v2/items`

### Header-Based

```crystal
routes :api do
  api_version "v1", strategy: :header, header: "Api-Version" do
    get "/items", Api::V1::ItemsController, :index
  end

  api_version "v2", strategy: :header, header: "Api-Version" do
    get "/items", Api::V2::ItemsController, :index
  end
end
```

Routes are matched when the `Api-Version` header matches the version string.
Each version draws the same path; a request whose header names no drawn
version gets 404, unless a route without a constraint is drawn on the same
path after the versions, to answer it.

### Media Type-Based

```crystal
routes :api do
  api_version "v1", strategy: :media_type, media_type: "application/vnd.myapp" do
    get "/items", Api::V1::ItemsController, :index
  end
end
```

Routes are matched when the `Accept` header lists the specified media type and
version, as in `application/vnd.myapp.v1+json` (a `+json` or other suffix is
optional). `v1` does not match `application/vnd.myapp.v10+json`.

## Named Routes

Assign names to routes for use in path/URL generation:

```crystal
routes :web do
  get "/users/:id", UsersController, :show, route_name: :user
  get "/users", UsersController, :index, route_name: :users
end
```

### Generating Paths and URLs

In controllers:

```crystal
class UsersController < ApplicationController
  def show
    # Generate a path
    path = route_path(:user, id: "5")
    # => "/users/5"

    # Generate a full URL
    url = route_url(:user, id: "5")
    # => "http://localhost:3000/users/5"

    # Extra params become query string
    path = route_path(:users, page: "2")
    # => "/users?page=2"
  end
end
```

The `NamedRoutes` module can also be used directly:

```crystal
Amber::Router::NamedRoutes.path(:user, id: "5")
Amber::Router::NamedRoutes.url(:user, id: "5")
```

## WebSocket Routes

Define WebSocket endpoints within route blocks:

```crystal
routes :web do
  websocket "/ws", UserSocket
  websocket "/admin/ws", AdminSocket
end
```

A WebSocket handshake runs no pipes, whichever `routes` block its
`websocket` line is in. Route constraints do apply, and so does the
`Origin` check, which stops pages of other sites (see
[Handshake Origin](websockets.md#handshake-origin)). Authenticate the
visitor in the socket's `on_connect`, which can read the session without
`Amber::Pipe::Session`:

```crystal
struct UserSocket < Amber::WebSockets::ClientSocket
  channel "chat:*", ChatChannel

  # Accepts a signed-in visitor; anyone else is closed with code 1008.
  def on_connect : Bool
    !session["user_id"]?.nil?
  end
end
```

Look the user up here if accounts can be blocked or deleted. Sign out with
`session.destroy`, which also closes the visitor's open sockets (see
[When a Session Ends](websockets.md#when-a-session-ends)). Authorize each
room in the channel's `handle_joined`.

A `websocket` line inside a `constraint` block is held to that constraint:
a handshake that fails it gets a 404. Nested `constraint` blocks combine,
so a route inside both must meet both, and two sockets may share a path
under different constraints. A socket declared outside any `constraint`
block, on a path an HTTP route also matches, is held to that HTTP route's
constraint; a socket declared inside one is held only to its own blocks, so
put every constraint a socket needs around its `websocket` line.

See the [WebSockets Guide](websockets.md) for full WebSocket documentation.

## Which Route Wins

When more than one route with the same verb matches a request, the route
drawn first wins, whatever mix of fixed, `:parameter` and `*glob` segments
the routes have. Draw a narrower route before a broader one:

```crystal
routes :web do
  get "/pets/new", PetsController, :new  # first: /pets/new reaches :new
  get "/pets/:id", PetsController, :show # every other /pets/... reaches :show
end
```

Drawn the other way around, `/pets/:id` answers `/pets/new` and the `:new`
route is never reached. The same happens to `resources "pets", PetsController,
only: [:show, :new]`, which draws the actions in the order listed.

Three more rules complete the picture:

- A request constraint (a `constraint` block) is checked after its route has
  won. A request it rejects goes on to the routes drawn later on the same
  path (same verb, same path as written, parameter names included), in drawn
  order, and the first whose constraint accepts it, or that has none,
  answers. When none does, the request gets 404; a later route on another
  path is never tried. Paths that end in a known response extension
  (`get "/export.json"`) are handed on the same way, so header and
  media-type `api_version` blocks can each draw `/export.json`. A request
  none of them takes there goes on to a different route drawn without the
  extension (`get "/export"`), if there is one, and otherwise gets 404.
- Routes that draw the same `:name` at the same position share one parameter
  rule, the one the first of them declared.
- A path that ends in a known response extension (`/users/1.json`) is also
  looked up without it, and that lookup usually comes first; see
  `Router#match` for the order.

## Checking the Route Table

`amber routes --check` builds the app, reads the route table it really
draws, and reports, with the file and line of each route. It ships with the
Amber CLI release after 2.0.21, and exits 1 on an error or 2 when the audit
cannot run.

| Finding | Severity | Meaning |
|---|---|---|
| `duplicate` | error | Same verb and path as an earlier route (parameter names aside) and the same parameter rules |
| `shadowed` | error | Earlier routes, alone or together, match every request this route matches |
| `never_matches` | error | The route has two globs, a later glob at the same position removed it from the tree, or one of its parameter rules accepts no segment (an empty `OneOf` value, a value with `/`, a run of length 0) |
| `may_be_shadowed` | warning | The audit cannot compare this route's parameter rule with an earlier route's (a custom rule, say), or found no segment its custom rule accepts, so it cannot tell whether any request reaches it |
| `ambiguous_overlap` | warning | Some requests match both this and an earlier route that is not simply a narrower case of it; the earlier one answers them |
| `redundant_verb` | warning | A `head` or `options` route that a `get` (or other verb) line already draws |
| `ignored_constraint` | warning | A parameter rule the router does not apply, because an earlier route set the rule for that segment |
| `inherited_constraint` | warning | A parameter rule the route did not declare but gets from an earlier route through a shared segment |

When only part of a route (one expansion of its optional `( )` parts) can
never be reached, the finding is a warning, since the rest of the route still
answers.

It exits 1 when there is an error, so it can gate CI; generated apps run the
same audit in `spec/route_table_spec.cr`. In code, the audit is:

```crystal
report = Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform
report.print_text(STDOUT)
report.has_errors? # => false
```

Errors are proven: no request reaches a route the audit calls unreachable.
A route with neither an error nor `may_be_shadowed` is proven reachable: the
audit found a request that reaches it. One exception is reported as a
warning: a `head` or `options` line another line already draws
(`redundant_verb`) is never reached, but the route it repeats answers its
requests. Parameter rules are compared by value, never by label.
Character-run rules (`:numeric`, `:alpha`, `:alnum`, `:hex`, any
`CharacterRun`, and their length variants) and `OneOf` rules are judged
exactly: for every answer the runs can give, the audit tries segments of
every length band that give it, past the table's own words. `:uuid` and
`:slug` have members beyond any word list, so they always have a witness.
Custom rules are tried on the table's words and on everyday probes
(numbers, words, dates, UUIDs); where none of those settle a question, the
audit says `may_be_shadowed` rather than guess.

The lookup without a response extension (see "Which Route Wins") is
outside the audit, and it is a second exception to "proven reachable". A
route whose only requests end in a known extension can be silent yet never
reached: after `get "/a/x"` and `get "/a/y"`, a route `/a/:p` whose rule
accepts only `x.json` and `y.json` loses `/a/x.json` to `/a/x` and
`/a/y.json` to `/a/y`.

The build bytes it prints are read from the process-wide `GC.stats`,
averaged over rebuilds of the table until a mebibyte has been counted, so
they are approximate. The audit takes milliseconds on tables of thousands of
routes whose paths differ in their fixed words (10,002 routes: about 100 ms);
it slows down when many routes share one position with overlapping
parameters or globs, where each route is compared with every earlier one
that may match the same requests.

## Route Introspection

The router supports inspecting registered routes at runtime via `all_routes`, `route_table`, and `RoutePrinter`:

```crystal
Amber::Server.router.all_routes
Amber::Server.router.route_table
Amber::Router::RoutePrinter.print_routes
```

This is useful for debugging and building admin panels that display all application routes.

## Source Files

- `src/amber/dsl/router.cr` -- Route DSL (get, post, resources, namespace, constraint, api_version, websocket)
- `src/amber/dsl/server.cr` -- Server DSL (routes, pipeline)
- `src/amber/dsl/schema_router.cr` -- Schema-aware router variant
- `src/amber/router/router.cr` -- Core router implementation
- `src/amber/router/route.cr` -- Route struct
- `src/amber/router/route_info.cr` -- Route information for introspection
- `src/amber/router/route_printer.cr` -- Route list printer
- `src/amber/router/route_audit.cr` -- Route table audit (`amber routes --check`)
- `src/amber/router/named_routes.cr` -- Named route path/URL generation
- `src/amber/router/scope.cr` -- Namespace/scope management
- `src/amber/router/constraint.cr` -- Constraint base class
- `src/amber/router/constraints/` -- Built-in constraint implementations (accept, header, host, subdomain)
- `src/amber/router/engine/` -- Internalized trie-based route matching engine
- `src/amber/pipes/pipeline.cr` -- Pipeline middleware system
