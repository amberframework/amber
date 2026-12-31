# Mailer

Amber::Mailer provides a complete email delivery system with an adapter pattern for pluggable delivery backends. It ships with a memory adapter for testing and an SMTP adapter for production use. Mailers use a fluent API for composing messages, support file attachments, and generate RFC 2045-compliant MIME messages.

## Quick Start

```crystal
class WelcomeMailer < Amber::Mailer::Base
  def initialize(@user_name : String)
  end

  def html_body : String?
    "<h1>Welcome, #{HTML.escape(@user_name)}!</h1>"
  end

  def text_body : String?
    "Welcome, #{@user_name}!"
  end
end

# Send an email
WelcomeMailer.new("Alice")
  .to("alice@example.com")
  .from("hello@myapp.com")
  .subject("Welcome to MyApp!")
  .deliver
```

## Defining Mailers

Every mailer must inherit from `Amber::Mailer::Base` and implement the abstract `html_body` and `text_body` methods. Return `nil` from either method to send only the other format.

```crystal
class OrderConfirmation < Amber::Mailer::Base
  def initialize(@order_id : Int64, @customer_name : String, @total : Float64)
  end

  def html_body : String?
    <<-HTML
    <h1>Order Confirmation</h1>
    <p>Thank you, #{HTML.escape(@customer_name)}!</p>
    <p>Order ##{@order_id} - Total: $#{sprintf("%.2f", @total)}</p>
    HTML
  end

  def text_body : String?
    <<-TEXT
    Order Confirmation
    Thank you, #{@customer_name}!
    Order ##{@order_id} - Total: $#{sprintf("%.2f", @total)}
    TEXT
  end
end
```

### HTML-Only or Text-Only Emails

Return `nil` from the method you do not want to include:

```crystal
class HtmlOnlyMailer < Amber::Mailer::Base
  def html_body : String?
    "<h1>HTML content only</h1>"
  end

  def text_body : String?
    nil  # No text alternative
  end
end
```

## Fluent API

All setter methods return `self` to enable method chaining:

```crystal
OrderConfirmation.new(order_id: 123_i64, customer_name: "Alice", total: 49.99)
  .to("alice@example.com", "billing@example.com")
  .from("orders@myapp.com")
  .subject("Order #123 Confirmed")
  .cc("manager@myapp.com")
  .bcc("archive@myapp.com")
  .reply_to("support@myapp.com")
  .header("X-Mailer", "MyApp/2.0")
  .deliver
```

### Available Methods

| Method | Description |
|--------|-------------|
| `to(*addresses)` | Set recipient addresses (replaces previous) |
| `from(address)` | Set sender address (overrides default_from) |
| `subject(text)` | Set subject line |
| `cc(*addresses)` | Set CC recipients (replaces previous) |
| `bcc(*addresses)` | Set BCC recipients (replaces previous) |
| `reply_to(address)` | Set Reply-To address |
| `header(name, value)` | Add a custom MIME header |
| `attach(filename, content, mime_type)` | Attach binary content |
| `attach_file(path, filename, mime_type)` | Attach a file from disk |
| `build` | Build the Email struct without sending |
| `deliver` | Build and deliver the email |

## Attachments

### Binary Content

```crystal
pdf_bytes = File.read("invoice.pdf").to_slice

InvoiceMailer.new(invoice_id: 456_i64)
  .to("customer@example.com")
  .subject("Your Invoice")
  .attach("invoice-456.pdf", pdf_bytes, "application/pdf")
  .deliver
```

### File from Disk

```crystal
InvoiceMailer.new(invoice_id: 456_i64)
  .to("customer@example.com")
  .subject("Your Invoice")
  .attach_file("tmp/invoices/456.pdf", mime_type: "application/pdf")
  .deliver
```

If `filename` is not provided to `attach_file`, the basename of the path is used automatically.

Attachments are base64-encoded in the generated MIME message and included as separate MIME parts with `Content-Disposition: attachment` headers.

## Configuration

Configure the mailer system using the singleton Configuration:

```crystal
Amber::Mailer::Configuration.configure do |config|
  config.adapter = :smtp
  config.smtp_host = "smtp.example.com"
  config.smtp_port = 587
  config.smtp_username = ENV["SMTP_USER"]
  config.smtp_password = ENV["SMTP_PASS"]
  config.use_tls = true
  config.default_from = "noreply@myapp.com"
  config.helo_domain = "myapp.com"
end
```

### Configuration Options

| Option | Default | Description |
|--------|---------|-------------|
| `adapter` | `:memory` | Delivery backend: `:memory`, `:smtp`, `:custom`, or a registered adapter symbol |
| `custom_adapter` | `nil` | Custom `DeliveryAdapter` instance; assigning a non-nil adapter selects `:custom` |
| `smtp_host` | `"localhost"` | SMTP server hostname |
| `smtp_port` | `587` | SMTP server port |
| `smtp_username` | `nil` | SMTP AUTH LOGIN username |
| `smtp_password` | `nil` | SMTP AUTH LOGIN password |
| `use_tls` | `true` | STARTTLS (port 587), TLS 1.3 by default. Needs `require "amber/tls"` (see below) |
| `use_implicit_tls` | `false` | TLS from the first byte (port 465, RFC 8314), TLS 1.3 by default. When set, `use_tls` is not used |
| `ca_certificates_file` | `nil` | PEM file of the certificates the server's chain is verified against, in place of the build's own roots (e.g. a private CA). Beryl brings the Mozilla roots, OpenSSL uses the system's |
| `default_from` | `"noreply@example.com"` | Default sender when `from` is not called |
| `helo_domain` | `"localhost"` | Domain sent in EHLO command |

### YAML Configuration

Mailer settings can be placed in your environment YAML files. On first read,
`Amber::Mailer::Configuration.instance` initializes lazily from
`Amber.settings.mailer` including any `AMBER_MAILER_*` overrides, so calling
`Amber::Mailer::Configuration.configure` in an initializer takes precedence
over YAML. Assigning `settings.app_config = config` copies and applies `mailer:`
when present without applying `AMBER_MAILER_*` variables, and leaves an
existing configuration untouched when `mailer:` is absent.

```yaml
mailer:
  adapter: "smtp"
  default_from: "noreply@myapp.com"
  smtp:
    host: "smtp.example.com"
    port: 587
    username: "user@example.com"
    password: "secret"
    use_tls: true
    use_implicit_tls: false
    ca_certificates_file: null
    helo_domain: "myapp.com"
    connect_timeout: 30
    read_timeout: 300
    write_timeout: 300
    data_termination_timeout: 600
```

### Environment Variable Overrides

```bash
AMBER_MAILER_ADAPTER=smtp
AMBER_MAILER_DEFAULT_FROM=noreply@myapp.com
AMBER_MAILER_SMTP_HOST=smtp.example.com
AMBER_MAILER_SMTP_PORT=587
AMBER_MAILER_SMTP_USERNAME=user@example.com
AMBER_MAILER_SMTP_PASSWORD=secret
AMBER_MAILER_SMTP_USE_TLS=true
AMBER_MAILER_SMTP_USE_IMPLICIT_TLS=false
AMBER_MAILER_SMTP_CA_CERTIFICATES_FILE=/etc/ssl/private-ca.pem
AMBER_MAILER_SMTP_HELO_DOMAIN=myapp.com
AMBER_MAILER_SMTP_CONNECT_TIMEOUT=30
AMBER_MAILER_SMTP_READ_TIMEOUT=300
AMBER_MAILER_SMTP_WRITE_TIMEOUT=300
AMBER_MAILER_SMTP_DATA_TERMINATION_TIMEOUT=600
```

## Delivery Adapters

### MemoryAdapter (Default)

Stores all delivered emails in a thread-safe class-level array. Ideal for testing and development.

```crystal
# Clear stored emails
Amber::Mailer::MemoryAdapter.clear

# Check deliveries
Amber::Mailer::MemoryAdapter.count       # => 0
Amber::Mailer::MemoryAdapter.deliveries  # => Array(Email)
Amber::Mailer::MemoryAdapter.last        # => Email?
```

### SMTPAdapter

Delivers emails via the SMTP protocol. Supports STARTTLS, implicit TLS and AUTH LOGIN authentication.

**Beryl requires TLS 1.3 by default.** The default build refuses a mail server
that offers only TLS 1.2.
For that server, [build with `-Duse_openssl`](configuration.md#serving-https-from-the-app-require-ambertls).
The fallback accepts TLS 1.2 and TLS 1.3 for both STARTTLS and implicit TLS.
For an older peer, the delivery error names those versions.
Both builds check the server's certificate chain and host name.
Beryl trusts the Mozilla roots.
OpenSSL uses its system trust store.
Set `ca_certificates_file` to use your own PEM roots in either build.

The default build reports a version refusal like this.

```text
SMTP TLS with smtp.example.com failed: Amber speaks TLS 1.3 only (RFC 8446); the mail server must offer TLS 1.3, and it did not (...)
```

TLS is opt-in: an app that sends mail with `use_tls` (the default) or
`use_implicit_tls` adds `require "amber/tls"` to `config/application.cr`,
right after `require "amber"`. Without it, a server whose settings name the
`smtp` adapter with either stops at start with
`Amber::Exceptions::TLSNotCompiledIn`, and `deliver` raises the same error
when an adapter configured in code asks for TLS.

The SMTP protocol flow is:

1. Connect to SMTP server (with `use_implicit_tls`, start TLS at once)
2. Read server greeting (220)
3. Send EHLO
4. Optionally upgrade to TLS via STARTTLS
5. Re-send EHLO after TLS upgrade
6. Authenticate via AUTH LOGIN if credentials are provided
7. Send MAIL FROM, RCPT TO, DATA commands
8. Send the MIME message
9. Send QUIT

Every reply from the server is read as RFC 5321 defines it, including replies
of several lines and a reply that is three digits alone. The connection has 30 seconds to open.
Each ordinary read and each write has 5 minutes. After sending the final
dot of DATA, Amber waits up to 10 minutes for the server to accept the
message (RFC 5321 section 4.5.3.2.6). QUIT uses the ordinary read timeout.

Set the four `mailer.smtp` timeouts above in seconds, from 0.001 through
86400 inclusive. For example, `data_termination_timeout: 2` gives the final
reply two seconds. Use `Time::Span` values for the same four names in
`Amber::Mailer::Configuration.configure` or `SMTPAdapter.new`.
A timeout or TLS error before Amber receives the final `250` reply to DATA
returns a failed delivery. Once Amber receives that reply, the delivery
succeeds even if QUIT or closing the TLS connection fails. Retrying after
acceptance could send the message twice.

### What an email may hold

The message is checked before anything is sent. `Email#validate!` raises
`Amber::Mailer::InvalidEmailError`, and `deliver` returns a failed
`DeliveryResult` ("Email was not sent: ...") in the cases below.
`Email#to_mime` raises the same errors about the parts it writes. A Bcc
address is never written into the message, so `to_mime` does not check it, and
it also builds a message without recipients. The cases are:

- an address is anything other than exactly one mailbox;
- the email has no recipients;
- the subject, a custom header's value or an attachment's file name holds a
  carriage return, a line feed or a NUL character;
- the subject, a custom header's value, the text body, the HTML body or an
  attachment's file name is not valid UTF-8. The error names the first such
  field, for example "The text body is not valid UTF-8". An attachment's
  content may hold any bytes;
- the subject, a custom header's value or a display name without quotes holds
  another control character: U+0000 to U+001F, U+007F, or U+0080 to U+009F. A
  tab is allowed in the subject and in a custom header's value. Characters that
  join others, such as the ones in the family emoji or in Persian words, are
  sent unchanged;
- the subject, a custom header's value, a display name or an attachment's file
  name holds one of the characters that set the reading direction: U+202A to
  U+202E, or U+2066 to U+2069. With U+202E a mail reader can show the file
  `invoice<U+202E>fdp.exe` as `invoiceexe.pdf`. Remove the character before you
  build the email. The error names the field and the character;
- a custom header's name is not a header name (printable ASCII without `:`,
  at most 64 characters), or is one the mailer writes itself (`From`, `To`,
  `Cc`, `Bcc`, `Reply-To`, `Subject`, `Date`, `Sender`, `MIME-Version`,
  `Content-Type`, `Content-Transfer-Encoding`);
- an attachment's media type is not `type/subtype`.

Every adapter applies the same check: `MemoryAdapter` refuses, and stores
nothing, exactly where `SMTPAdapter` refuses without opening a connection, so
a test on the memory adapter sees the result production would give.
`Base#deliver` runs the check before it hands the email to any adapter,
including one you wrote. `SMTPAdapter` also refuses a `helo_domain` that is
not a domain name or an address literal.

One string is one mailbox, in one of these forms:

```text
alice@example.com
<alice@example.com>
Alice Smith <alice@example.com>
"Smith, Alice" <alice@example.com>
```

The address is `name@domain` in ASCII. A string holding a comma, a semicolon,
a group, a comment, a second address or a quoted local part is refused. To
send to several people, pass several entries: `to: ["a@example.com", "b@example.com"]` on an
`Email`, or `.to("a@example.com", "b@example.com")` on a mailer.

Pass user input to `subject`, `header` and the address methods as it is: a
value that would add a header, a recipient or an SMTP command is refused, not
rewritten.

The headers and the SMTP envelope are written from the same parsed mailboxes,
so they always name the same people (Bcc recipients appear in the envelope
only). A display name holding punctuation is written as a quoted string, and
one outside ASCII as RFC 2047 encoded words, as are a subject or a custom
header outside ASCII. Header lines are folded at 78 characters and never pass
998. An attachment file name outside ASCII is written in the RFC 2231 form.
Text and HTML bodies are written as quoted-printable (RFC 2045) with CRLF
line breaks, so a `=` in a link arrives as the reader's mail program expects.

`InvalidEmailError` and `SMTPError` both inherit from `Amber::Mailer::Error`.

### Writing a Custom Adapter

Inherit from `Amber::Mailer::DeliveryAdapter` and implement the `deliver` method:

```crystal
class SendGridAdapter < Amber::Mailer::DeliveryAdapter
  def initialize(@api_key : String)
  end

  def deliver(email : Amber::Mailer::Email) : Amber::Mailer::DeliveryResult
    # Implement your delivery logic
    response = HTTP::Client.post(
      "https://api.sendgrid.com/v3/mail/send",
      headers: HTTP::Headers{"Authorization" => "Bearer #{@api_key}"},
      body: build_sendgrid_payload(email).to_json
    )

    if response.status_code == 202
      Amber::Mailer::DeliveryResult.new(is_successful: true)
    else
      Amber::Mailer::DeliveryResult.new(is_successful: false, error: response.body)
    end
  end
end
```

Wire a custom adapter instance directly in an initializer:

```crystal
Amber::Mailer::Configuration.configure do |config|
  config.custom_adapter = SendGridAdapter.new(ENV["SENDGRID_API_KEY"])
end
```

Or register a named factory before the first `Amber::Mailer::Configuration.instance`
read so YAML `mailer.adapter` or `AMBER_MAILER_ADAPTER` can select it:

```crystal
Amber::Mailer::Configuration.register_adapter(:sendgrid) do |_config|
  SendGridAdapter.new(ENV["SENDGRID_API_KEY"])
end

Amber::Mailer::Configuration.configure do |config|
  config.adapter = :sendgrid
end
```

## Building Without Delivering

Use `build` to construct the `Email` struct without sending it. This is useful for inspecting the email or passing it to a background job:

```crystal
mailer = WelcomeMailer.new("Alice")
  .to("alice@example.com")
  .subject("Welcome!")

email = mailer.build
puts email.to        # => ["alice@example.com"]
puts email.subject   # => "Welcome!"
puts email.to_mime   # => Full MIME message string
```

## Testing

Use the MemoryAdapter to verify emails were sent correctly in your specs:

```crystal
describe OrderConfirmation do
  before_each do
    Amber::Mailer::Configuration.reset
    Amber::Mailer::MemoryAdapter.clear
  end

  it "sends a confirmation email" do
    OrderConfirmation.new(
      order_id: 123_i64,
      customer_name: "Alice",
      total: 49.99
    )
      .to("alice@example.com")
      .subject("Order #123 Confirmed")
      .deliver

    Amber::Mailer::MemoryAdapter.count.should eq(1)

    email = Amber::Mailer::MemoryAdapter.last.not_nil!
    email.to.should eq(["alice@example.com"])
    email.subject.should eq("Order #123 Confirmed")
    email.html_body.not_nil!.should contain("Alice")
  end

  it "includes attachments" do
    content = "test content".to_slice

    WelcomeMailer.new("Alice")
      .to("alice@example.com")
      .subject("Welcome!")
      .attach("test.txt", content, "text/plain")
      .deliver

    email = Amber::Mailer::MemoryAdapter.last.not_nil!
    email.attachments.size.should eq(1)
    email.attachments[0].filename.should eq("test.txt")
  end
end
```

## Common Patterns

### Sending Email from a Controller

```crystal
class UsersController < ApplicationController
  def create
    user = User.create!(params)

    WelcomeMailer.new(user.name)
      .to(user.email)
      .subject("Welcome to MyApp!")
      .deliver

    redirect_to "/users/#{user.id}"
  end
end
```

### Sending Email via a Background Job

```crystal
class SendEmailJob < Amber::Jobs::Job
  include JSON::Serializable

  property user_name : String
  property user_email : String

  def initialize(@user_name : String, @user_email : String)
  end

  def perform
    WelcomeMailer.new(@user_name)
      .to(@user_email)
      .subject("Welcome!")
      .deliver
  end
end

# In the controller
SendEmailJob.new(user_name: user.name, user_email: user.email).enqueue
```

## Source Files

- `src/amber/mailer.cr` -- Module entry point
- `src/amber/mailer/base.cr` -- Abstract Base mailer with fluent API
- `src/amber/mailer/email.cr` -- Email struct, Attachment struct, DeliveryResult
- `src/amber/mailer/delivery_adapter.cr` -- Abstract DeliveryAdapter base class
- `src/amber/mailer/memory_adapter.cr` -- In-memory adapter for testing
- `src/amber/mailer/smtp_adapter.cr` -- SMTP delivery adapter
- `src/amber/mailer/mime.cr` -- MIME message builder
- `src/amber/mailer/header_field.cr` -- Header and envelope value checks and encoding
- `src/amber/mailer/quoted_printable.cr` -- Quoted-printable body encoding
- `src/amber/mailer/configuration.cr` -- Mailer configuration singleton
