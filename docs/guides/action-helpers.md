# Action Helpers

Amber V2 includes a comprehensive set of view helpers that are available in all controllers and ECR templates. These helpers generate HTML elements with proper escaping, CSRF protection, and semantic markup.

All helpers are included automatically via `Amber::Controller::Base`.

## Content negotiation with `respond_with`

**File: `src/controllers/articles_controller.cr` — put the response block in
the controller action that owns the resource.**

```crystal
class ArticlesController < ApplicationController
  def show
    article = Article.find!(params[:id])

    respond_with do
      html render("show.ecr")
      json article.to_json
      markdown "# #{article.title}\n\n#{article.body}"
    end
  end
end
```

**File: `src/views/articles/show.ecr` — put only the HTML representation in
the ECR template.**

```ecr
<article>
  <h1><%= article.title %></h1>
  <%= article.body %>
</article>
```

Register `/articles/:id` in `config/routes.cr`. Amber chooses a declared
representation from the URL extension (`.json` or `.md`) or the request's
`Accept` header. `markdown` and its short alias `md` return
`text/markdown; charset=utf-8`; `json` returns
`application/json; charset=utf-8`. A requested format that the action did not
declare receives `406 Response Not Acceptable`.

A `redirect_to` or `halt!` inside a format's block is the whole answer when that
format is chosen: `html { halt!(403, "Forbidden") }` sends `Forbidden` as
`text/plain` with status 403. To send a page with that status, call `halt!`
before `respond_with` or beside its formats.

The `Accept` header is read as RFC 9110 describes: each declared format takes
its quality (`q`) from the most specific media range that names it
(`application/json` before `application/*` before `*/*`), a format with `q=0`
is refused, and the declared format with the highest quality answers. A range
with the parameters a format is sent with, such as
`application/json;charset=utf-8` for `json`, is the most specific match for
that format. A range with a parameter the format lacks, such as
`text/html;level=1`, yields to the bare type, `type/*` and `*/*`, and applies
only when nothing else matches. On a tie, a type the client names outright
wins, then a `type/*` range over `*/*`, then the one listed first in the
header, then the one declared first in the block. A malformed `q` value counts
as a refusal, and a partial type name such as `json` matches nothing. When the
header accepts none of the declared formats, the answer is `406`. Without an
`Accept` header, or with `*/*`, the first declared format answers.

Amber adds `Accept` to `Vary` when it uses that header to select a route,
a response format or an error page. This includes the default choice when
the header is missing and a `406` when no offered format is acceptable.
Automatic schema responses follow the same rule. Amber keeps existing
fields such as `Accept-Encoding`. A URL extension such as `/notes.json`
that fixes the block responder's format, or an action that always returns
one fixed representation, adds no `Accept` of its own.

Keep format-specific rendering close to its normal source: ECR in `src/views/`,
short JSON or Markdown serialization in the controller, and reusable document
builders in `src/services/`. Do not copy an entire ECR page into a controller
string.

## FormHelpers

Generate HTML form elements with automatic CSRF token inclusion and method override support.

### form_for

Generates a `<form>` tag with automatic CSRF token inclusion. For non-GET/POST methods (PUT, PATCH, DELETE), a hidden `_method` field is emitted.

Amber reads that field from a body sent with a `Content-Length`, as browsers send it: up to `params.max_form_body_bytes` for a URL-encoded form and up to `params.max_multipart_restore_bytes` (both 8 MiB by default) for a multipart form. A form that uploads more names its method in the query string as well, `form_for("/photos/1?_method=PATCH", method: "PATCH")`, or the app raises `params.max_multipart_restore_bytes`.

```crystal
form_for("/users", method: "POST") { "<input />" }
# => <form action="/users" method="POST">
#      <input type="hidden" name="_csrf" ... />
#      <input />
#    </form>

form_for("/users/1", method: "PATCH") { "<input />" }
# => <form action="/users/1" method="POST">
#      <input type="hidden" name="_method" value="PATCH" ... />
#      <input type="hidden" name="_csrf" ... />
#      <input />
#    </form>
```

In an ECR template, keep `form_for` and its string-returning block inside a
single `<%= ... %>` expression, because Crystal's ECR cannot split a block
across separate `<%= ... %>` and `<% ... %>` tags:

```ecr
<%= form_for("/users", method: "POST") do
  String.build do |html|
    html << %(<div class="form-group">)
    html << label("name")
    html << text_field("name", class: "form-control")
    html << "</div>"
    html << %(<div class="form-group">)
    html << label("email")
    html << email_field("email", class: "form-control")
    html << "</div>"
    html << submit_button("Create User", class: "btn btn-primary")
  end
end %>
```

To write standard HTML markup directly inside an ECR template, emit `<form>`
and `<%= csrf_tag %>` alongside the input helpers; for `PUT`, `PATCH`, or
`DELETE` actions, also include `<%= hidden_field("_method", "PATCH") %>` since
`form_for` emits `_method` automatically while raw `<form>` does not:

```ecr
<form action="/users" method="POST">
  <%= csrf_tag %>
  <div class="form-group">
    <%= label("name") %>
    <%= text_field("name", class: "form-control") %>
  </div>
  <div class="form-group">
    <%= label("email") %>
    <%= email_field("email", class: "form-control") %>
  </div>
  <%= submit_button("Create User", class: "btn btn-primary") %>
</form>
```

### Input Fields

```crystal
text_field("name")
# => <input type="text" name="name" id="name" />

text_field("name", value: "John", class: "form-control")
# => <input type="text" name="name" id="name" value="John" class="form-control" />

email_field("email")
# => <input type="email" name="email" id="email" />

password_field("password")
# => <input type="password" name="password" id="password" />

number_field("quantity", value: 1)
# => <input type="number" name="quantity" id="quantity" value="1" />

hidden_field("user_id", "42")
# => <input type="hidden" name="user_id" id="user_id" value="42" />
```

### text_area

```crystal
text_area("bio")
# => <textarea name="bio" id="bio"></textarea>

text_area("bio", value: "Hello world", rows: "5")
# => <textarea name="bio" id="bio" rows="5">Hello world</textarea>
```

### select_field

Accepts an array of strings or an array of `{label, value}` tuples:

```crystal
select_field("color", ["Red", "Blue", "Green"])
# => <select name="color" id="color">
#      <option value="Red">Red</option>
#      <option value="Blue">Blue</option>
#      <option value="Green">Green</option>
#    </select>

select_field("color", [{"Red", "red"}, {"Blue", "blue"}], selected: "blue")
# => <select name="color" id="color">
#      <option value="red">Red</option>
#      <option value="blue" selected>Blue</option>
#    </select>
```

### checkbox and radio_button

```crystal
checkbox("remember_me")
# => <input type="checkbox" name="remember_me" id="remember_me" />

checkbox("terms", checked: true)
# => <input type="checkbox" name="terms" id="terms" checked />

radio_button("color", "red")
# => <input type="radio" name="color" id="color_red" value="red" />

radio_button("color", "blue", checked: true)
# => <input type="radio" name="color" id="color_blue" value="blue" checked />
```

### label

```crystal
label("email")
# => <label for="email">Email</label>

label("email", text: "Your Email Address")
# => <label for="email">Your Email Address</label>
```

### submit_button

```crystal
submit_button
# => <input type="submit" value="Submit" />

submit_button("Save Changes", class: "btn btn-primary")
# => <input type="submit" value="Save Changes" class="btn btn-primary" />
```

## URLHelpers

Generate anchor tags and navigation elements.

### link_to

```crystal
link_to("Home", "/")
# => <a href="/">Home</a>

link_to("Profile", "/users/1", class: "nav-link")
# => <a href="/users/1" class="nav-link">Profile</a>
```

### button_to

Generates a form containing a single submit button. Useful for delete links and other actions that should not be plain anchor tags:

```crystal
button_to("Delete", "/users/1", method: "DELETE")
# => <form action="/users/1" method="POST" class="button_to">
#      <input type="hidden" name="_method" value="DELETE" ... />
#      <input type="hidden" name="_csrf" ... />
#      <input type="submit" value="Delete" />
#    </form>
```

### mail_to

```crystal
mail_to("support@example.com")
# => <a href="mailto:support@example.com">support@example.com</a>

mail_to("support@example.com", text: "Contact Us")
# => <a href="mailto:support@example.com">Contact Us</a>
```

### link_back

Generates a link to the page in the `Referer` header. A missing or empty header gives `"#"`, and so does a page that `redirect_back` would refuse, such as one on another host:

```crystal
link_back
# => <a href="/previous-page">Back</a>

link_back(text: "Go Back", class: "btn")
# => <a href="/previous-page" class="btn">Go Back</a>

link_back(allow_other_host: true)
# => <a href="https://partner.example/start">Back</a>
```

[Security](security.md#keep-redirects-on-your-own-host) has the rules for what counts as your own host.

## AssetHelpers

Generate HTML tags for images, stylesheets, and JavaScript files. In a
manifest-enabled application, put build-authored files under `app/assets/` and
pass the path relative to that directory. The helpers resolve the content hash
and integrity metadata from `public/assets/manifest.json`.

Root-relative and external URLs remain unchanged. Use those for runtime uploads
or third-party assets; never run user uploads through the authored-asset build.

### asset_path

```crystal
asset_path("images/logo.png")
# => /assets/images/logo-0123456789abcdef0123456789abcdef.png
```

The exact digest is produced by `amber assets build`. A missing logical asset
raises an error instead of silently emitting a production 404.

### image_tag

```crystal
image_tag("images/logo.png")
# => <img src="/assets/images/logo-0123456789abcdef0123456789abcdef.png" />

image_tag("images/logo.png", alt: "Logo", width: "200")
# => <img src="/assets/images/logo-0123456789abcdef0123456789abcdef.png" alt="Logo" width="200" />
```

### stylesheet_link_tag

```crystal
stylesheet_link_tag("stylesheets/app.css")
# => <link rel="stylesheet" href="/assets/stylesheets/app-11112222333344441111222233334444.css"
#      integrity="sha256-EREiIjMzREQRESIiMzNERBERIiIzM0REEREiIjMzREQ="
#      crossorigin="anonymous" media="screen" />

stylesheet_link_tag("stylesheets/print.css", media: "print")
```

### javascript_include_tag

```crystal
javascript_include_tag("javascript/app.js", type: "module")
# => <script src="/assets/javascript/app-fedcba9876543210fedcba9876543210.js"
#      integrity="sha256-/ty6mHZUMhD+3LqYdlQyEP7cuph2VDIQ/ty6mHZUMhA="
#      crossorigin="anonymous" type="module"></script>

javascript_include_tag("javascript/app.js", defer: true)
```

### favicon_tag

```crystal
favicon_tag
# => <link rel="icon" type="image/x-icon" href="/favicon.ico" />

favicon_tag("images/icon.svg")
# => <link rel="icon" type="image/svg+xml" href="/assets/images/icon-0123456789abcdef0123456789abcdef.svg" />
```

### javascript_importmap_tag

```crystal
javascript_importmap_tag(
  {"app" => "javascript/app.js"},
  preload: ["javascript/app.js"]
)
```

Local entries and module preloads resolve through the manifest. HTTP(S) values
remain external URLs. The import-map JSON and HTML attributes are escaped.

### Configure the manifest

**File: `config/assets.cr`**

```crystal
Amber::Assets.configure(
  manifest_path: "public/assets/manifest.json"
)
```

## TagHelpers

Low-level HTML tag generation helpers.

### tag

Generates a self-closing HTML tag:

```crystal
tag("br")
# => <br />

tag("img", src: "/logo.png", alt: "Logo")
# => <img src="/logo.png" alt="Logo" />

tag("input", type: "text", name: "email", required: true)
# => <input type="text" name="email" required />
```

### content_tag

Generates an HTML tag with content (string or block):

```crystal
content_tag("p", "Hello")
# => <p>Hello</p>

content_tag("div", "Note", class: "alert")
# => <div class="alert">Note</div>

content_tag("ul", class: "nav") { "<li>Item 1</li><li>Item 2</li>" }
# => <ul class="nav"><li>Item 1</li><li>Item 2</li></ul>
```

Boolean attributes: `true` produces a valueless attribute (e.g., `disabled`), `false` and `nil` values are omitted.

## TextHelpers

Text manipulation helpers for views.

### truncate

```crystal
truncate("Hello World", length: 8)
# => "Hello..."

truncate("Hello World", length: 8, omission: ">>")
# => "Hello >>"

truncate("Hi", length: 10)
# => "Hi"
```

### pluralize

```crystal
pluralize(1, "person")
# => "1 person"

pluralize(2, "person")
# => "2 persons"

pluralize(2, "person", "people")
# => "2 people"

pluralize(0, "item")
# => "0 items"
```

### highlight

Wraps occurrences of a phrase in an HTML tag (case-insensitive):

```crystal
highlight("Hello World", "World")
# => "Hello <mark>World</mark>"

highlight("You found it", "found", tag: "em")
# => "You <em>found</em> it"
```

### simple_format

Converts newlines to `<br />` tags and wraps paragraphs in `<p>` tags:

```crystal
simple_format("Hello\nWorld")
# => "<p>Hello<br />World</p>"

simple_format("Para1\n\nPara2")
# => "<p>Para1</p><p>Para2</p>"
```

### word_wrap

```crystal
word_wrap("A very long sentence that needs wrapping", line_width: 20)
```

### strip_tags

Removes all HTML tags from a string:

```crystal
strip_tags("<p>Hello <b>World</b></p>")
# => "Hello World"
```

### escape_html

```crystal
escape_html("<script>alert('xss')</script>")
# => "&lt;script&gt;alert(&#39;xss&#39;)&lt;/script&gt;"
```

## NumberHelpers

Number formatting helpers for views.

### number_with_delimiter

```crystal
number_with_delimiter(1234567)
# => "1,234,567"

number_with_delimiter(1234.5)
# => "1,234.5"

number_with_delimiter(1234567, delimiter: ".")
# => "1.234.567"
```

### number_to_currency

```crystal
number_to_currency(1234.5)
# => "$1,234.50"

number_to_currency(1234.5, unit: "EUR")
# => "EUR1,234.50"

number_to_currency(1234.567, precision: 3)
# => "$1,234.567"
```

### number_to_percentage

```crystal
number_to_percentage(75.5)
# => "75.5%"

number_to_percentage(75.567, precision: 2)
# => "75.57%"
```

### number_to_human_size

```crystal
number_to_human_size(500)
# => "500 Bytes"

number_to_human_size(1024)
# => "1.00 KB"

number_to_human_size(1048576)
# => "1.00 MB"

number_to_human_size(1073741824)
# => "1.00 GB"
```

## Using Helpers in ECR Templates

All helpers are available directly in ECR templates because they are included in the controller:

```ecr
<html>
<head>
  <%= stylesheet_link_tag("/css/app.css") %>
  <%= javascript_include_tag("/js/app.js", defer: true) %>
  <%= favicon_tag %>
</head>
<body>
  <nav>
    <%= link_to("Home", "/", class: "nav-link") %>
    <%= link_to("About", "/about", class: "nav-link") %>
  </nav>

  <h1>Users (<%= pluralize(@users.size, "user") %>)</h1>

  <form action="/users" method="POST">
    <%= csrf_tag %>
    <%= label("name") %>
    <%= text_field("name", class: "form-control") %>
    <%= label("email") %>
    <%= email_field("email", class: "form-control") %>
    <%= submit_button("Create", class: "btn btn-primary") %>
  </form>

  <p>Total sales: <%= number_to_currency(@total_sales) %></p>
  <p>Disk usage: <%= number_to_human_size(@disk_bytes) %></p>
</body>
</html>
```

## Source Files

- `src/amber/controller/helpers/form_helpers.cr` -- FormHelpers module
- `src/amber/controller/helpers/url_helpers.cr` -- URLHelpers module
- `src/amber/controller/helpers/asset_helpers.cr` -- AssetHelpers module
- `src/amber/controller/helpers/tag_helpers.cr` -- TagHelpers module
- `src/amber/controller/helpers/text_helpers.cr` -- TextHelpers module
- `src/amber/controller/helpers/number_helpers.cr` -- NumberHelpers module
