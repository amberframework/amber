# Request and response schemas

Amber V2 schemas are executable controller contracts. One declaration controls request parsing, validation, typed values, response validation, content negotiation, and OpenAPI output. A declared controller schema runs automatically before the action; it cannot become documentation that the application forgets to enforce.

The V1 params validator remains available, but it is deprecated. Amber plans to keep it throughout the initial V2 compatibility window and remove it no earlier than a later minor release such as 2.5. The exact removal release will be announced separately. You can therefore upgrade the framework first and migrate one action at a time.

## Build a complete JSON endpoint

This example creates a pet through `POST /pets`. Every code sample names the file where it belongs.

### 1. Define the contracts

Create `src/schemas/pet_schemas.cr`:

```crystal
class CreatePetSchema < Amber::Schema::Definition
  content_type "application/json"
  additional_properties false

  field :name, String, required: true, min_length: 1, max_length: 80
  field :species, String, required: true, enum: ["cat", "dog", "other"]
  field :age, Int32, min: 0, max: 50
  field :request_id, String,
    required: true,
    source: Amber::Schema::ParamSource::Header,
    source_name: "X-Request-ID"
end

class PetResponseSchema < Amber::Schema::Definition
  content_type "application/json"
  additional_properties false

  field :id, Int64, required: true
  field :name, String, required: true
  field :species, String, required: true
  field :age, Int32
end
```

`additional_properties false` makes the object a closed contract. An undeclared body or response field then produces a validation error. Omit that line when an existing API must continue accepting and carrying additional fields.

### 2. Bind the contracts to the action

Create or update `src/controllers/pets_controller.cr`:

```crystal
require "../schemas/pet_schemas"

class PetsController < ApplicationController
  schema :create, CreatePetSchema
  response_schema :create,
    PetResponseSchema,
    status: 201,
    description: "Pet created"

  def create
    input = validated_as(CreatePetSchema)
    pet = Pet.create!(
      name: input.name.not_nil!,
      species: input.species.not_nil!,
      age: input.age
    )

    payload = {
      "id"      => JSON::Any.new(pet.id),
      "name"    => JSON::Any.new(pet.name),
      "species" => JSON::Any.new(pet.species),
    }
    payload["age"] = JSON::Any.new(pet.age.not_nil!) if pet.age

    respond_with(payload, status: 201)
  end
end
```

Amber parses and validates the request before `create` runs. `validated_as` returns the request-local schema instance and its typed getters. `validated_params` is also available when a `Hash(String, JSON::Any)` is more convenient.

`respond_with` checks the response object and HTTP status before writing any bytes. A response that violates `PetResponseSchema` becomes an HTTP 500 contract error instead of silently returning an undocumented shape.

`respond_with` also takes a `NamedTuple` or any JSON-serializable `Hash`, such as `Hash(String, String)` or `Hash(Symbol, Int64)`. Amber writes it to JSON and reads it back as a `Hash(String, JSON::Any)` before validation, so keys become strings and values become JSON values (a `Time` becomes an RFC 3339 string, a `Symbol` a string):

```crystal
respond_with({id: pet.id, name: pet.name, species: pet.species}, status: 201)
```

### Render an HTML form on failure

The default schema failure is JSON because a schema contract is commonly an
API boundary. A server-rendered controller can override the failure hook and
keep the same automatic enforcement:

```crystal
# src/controllers/pets_controller.cr -- inside PetsController
protected def handle_schema_validation_failure(
  action : Symbol,
  result : Amber::Schema::LegacyResult
) : Nil
  @errors = result.errors
  error = result.errors.first?
  response.status_code = error.is_a?(Amber::Schema::RequestParseError) ? error.http_status : 422
  response.content_type = "text/html"

  case action
  when :create
    @pet = Pet.new
    context.content = render("new.ecr")
  when :update
    if pet = Pet.find(params[:id])
      @pet = pet
      context.content = render("edit.ecr")
    else
      redirect_to "/pets"
    end
  else
    super
  end
end
```

Setting `context.content` stops the action and gives Amber the already-rendered
response. The standalone CLI uses this hook in generated HTML scaffolds so
invalid forms remain pages rather than unexpectedly becoming JSON.

### 3. Add the route

Add this route inside the router block in `config/routes.cr`:

```crystal
post "/pets", PetsController, :create
```

### 4. Exercise the contract

Run this from the application root while `amber watch` is running:

```bash
curl --fail-with-body \
  --request POST \
  --header 'Content-Type: application/json' \
  --header 'Accept: application/json' \
  --header 'X-Request-ID: guide-1' \
  --data '{"name":"Mochi","species":"cat","age":3}' \
  http://127.0.0.1:3000/pets
```

The automatic failure statuses are:

| Status | Meaning |
|---|---|
| `400` | The body is malformed JSON, CBOR, or COSE. |
| `406` | The requested response media type is not declared by the response schema. |
| `415` | The request `Content-Type` is not declared by the request schema, or is an XML type (`application/xml`, `text/xml`, `+xml`) with no opt-in parser registered. |
| `422` | The document parsed, but its values do not satisfy the schema. |
| `500` | Application code produced a response shape or status outside its declared contract, or the server failed while it read the body, for example because an upload could not be stored. |
| `503` | A COSE request arrived before a key provider was configured. |

Actions without a declared schema retain their existing params behavior.

## Opt-in request body parsers

Amber parses JSON and form bodies (URL-encoded and multipart), plus bounded
CBOR and COSE. XML is not parsed by default, so Amber applications do not link
an XML library and a client cannot make the server parse an XML document. By
default, an action bound to a request schema answers a body sent as
`application/xml`, `text/xml`, or any `+xml` type with 415.

An application that needs another body format registers a parser for that
media type once at boot, then lists the media type in the action's schema.
For XML, Mica (`amberframework/mica`), a pure-Crystal XML parser, reads a body
into the same fields a JSON object gives, so one schema serves both formats.
Amber depends on Mica itself (for HTTP/2 and compression) at exactly 0.10.6,
so `minecart install --frozen` already puts it in `lib/`, locked in the app's
`shard.lock` by version and checksum. Because the app requires
`mica/xml/fields` itself, list `mica` in its `shard.yml` at Amber's exact
version, so the pin is visible in the app:

```yaml
dependencies:
  mica:
    github: amberframework/mica
    version: "0.10.6"
```

A different version or commit stops the install with a resolution conflict
against Amber's pin; when Amber moves to a new Mica, move this entry with it.

Then register it in an initializer. Applications generated by Amber CLI 2.0.7
and earlier load `config/*.cr` only, so also add `require "./initializers/*"` to
`config/application.cr`:

```crystal
# config/initializers/request_body_parsers.cr
require "mica/xml/fields"

{"application/xml", "text/xml"}.each do |media_type|
  Amber::Schema::Parser::ParserRegistry.register_body_parser(media_type) do |body|
    Mica::XML::Fields.read(body)
  rescue error : Mica::Error
    raise Amber::Schema::MalformedBodyError.new(error.message, cause: error)
  end
end
```

```crystal
class CreateOrderSchema < Amber::Schema::Definition
  content_type "application/json", "application/xml"
  field :sku, String, required: true
end
```

`<order><sku>A-1</sku></order>` and `{"sku": "A-1"}` now validate the same
way. The root element stands for the object; child elements become fields;
repeated names become arrays; attributes become `"@name"` keys. Mica refuses
DTDs, caps bodies at 1 MiB and nesting at 64 levels, and keeps every read
inside a work budget.

Any parser block receives the raw request body as an `IO` and returns the
fields the schema validates. What it raises decides the answer:

| The parser raises | The client gets | The log has |
|---|---|---|
| `Amber::Schema::MalformedBodyError` | 400 `invalid_request_body`, "Malformed request body" and a request id | The exception and the id |
| `Amber::Schema::RequestParseError`, or `Amber::Exceptions::BadRequest` | 400 with the message of the exception, so write it for the client | No exception |
| `JSON::ParseException`, `XML::Error`, a multipart error of the standard library, or a `Compress::*::Error` | The same as for `MalformedBodyError` | The exception and the id |
| `InvalidByteSequenceError`, as `JSON.parse(body)` does for a body that is not UTF-8 | The same as for `MalformedBodyError` when the body is not UTF-8. With a valid body the broken text came from elsewhere: 500 with a fixed text and a request id | The exception and the id |
| What a failed read of `body` raised, also as the `cause` of another exception | 400 "The request body could not be read" and a request id | The exception and the id |
| The limit that `body` passed, also as the `cause` of another exception | 400 `parameter_limit_exceeded` with Amber's text, which names the limit, and no request id | No exception |
| Anything else, such as a database error, an `ArgumentError`, an I/O error of a file or a service, or a failed key provider | 500 with a fixed text and a request id | The exception and the id |

So rescue the syntax error of your parser's library, as above, and raise
`MalformedBodyError`. Its message goes to the log. Subclasses count like the
classes in the table. For a format that wraps JSON text,
`Amber::Schema::Parser::JSONParser.parse_string(text)` returns the fields and
raises `MalformedBodyError` itself.

Inside a parser for a binary format, `InvalidByteSequenceError` counts as the
client's when the body is not UTF-8, as binary bodies seldom are, so a parser
that also converts text of its own rescues the error of that text itself.

The same rule holds for the formats Amber reads itself. Amber's own messages
about them, such as "Invalid JSON request document." or a limit, go to the
client as they are. A JSON body that is not UTF-8 is malformed (RFC 8259
section 8.1), so it gets 400 with "Invalid JSON request body".

## Field types and constraints

The built-in field types are `String`, `Int32`, `Int64`, `Float32`, `Float64`, `Bool`, `Time`, `UUID`, typed `Array(T)`, and `Hash(String, T)`. An unknown type is rejected unless the application registers an explicit coercion for it.

RFC 3339 string coercion preserves UTC years `0000` through `9999`. An offset that crosses either endpoint fails, as does second `60`. Crystal's typed `Time` getter can represent only years `0001` through `9999`. Use a string field when you need year zero. See [the timestamp decision](../decisions/0075-rfc3339-year-zero-and-leap-seconds.md).

A `UUID` field accepts three spellings of the same value (RFC 9562 section 4): the 36-character hyphenated form (`550e8400-e29b-41d4-a716-446655440000`), the same 32 hex digits without hyphens (`550e8400e29b41d4a716446655440000`), and the 45-character URN with a `urn:uuid:` prefix (`urn:uuid:550e8400-e29b-41d4-a716-446655440000`). Hex digits and the prefix may be upper or lower case (RFC 8141 section 3.1). A typed field, `format: "uuid"` and `Amber::Schema::Validator::Format` accept the same text, and any other text fails the field. Only the typed `UUID` field converts the value to the lowercase hyphenated form; the other two leave the submitted text as it is, so parse it before you compare two values.

```crystal
field :email, String, required: true, format: "email"
field :role, String, default: "member", enum: ["member", "admin"]
field :score, Float64, min: 0.0, max: 1.0
field :nickname, String, min_length: 2, max_length: 30
field :slug, String, pattern: "^[a-z0-9-]+$"
field :tags, Array(String)
field :scores, Hash(String, Int32)
```

Validation fails when any member of a typed collection cannot be coerced. Amber never drops an invalid member and then reports the shortened collection as valid.

Supported formats include `email`, `url` or `uri`, `uuid`, `iso8601` or `datetime`, `date`, `time`, `ipv4`, `ipv6`, and `hostname`.

## Body, path, query, and header values

The default source is the request body, with one exception: a field that names no source and has the name of a parameter in the matched route reads the address. In `PUT /posts/:id`, `field :id, Int64` is the id in the address, whatever the body sends as `id`. Declare the field in a `from_body` block, or with `source: Amber::Schema::ParamSource::Body`, when it must come from the body. A body that also sends `id` is accepted, with `additional_properties false` too, and its `id` is ignored. The field's own name decides: `field :record, String, source_name: "id"` still reads the body's `id`, and `params[:id]` answers the address. Set `source` when a value belongs elsewhere. Use `source_name` when the wire name is not a valid or idiomatic Crystal method name.

Apart from that exception, a field is read from its declared source and from nowhere else. A `Header` field takes its value from the header only, so a client cannot supply it in the request body, and the same holds for `Path`, `Query` and `Cookie` fields. A body field with a `source_name` is read from that body key only. When the body or the query string carries a key with the name of a declared field that is not that field's source, a schema with `additional_properties false` answers 422 with an `unexpected_field` error for that key, and any other schema leaves the key out of the validated data. The same holds for a body key with the `source_name` of a `Header`, `Path`, `Query` or `Cookie` field: beside `field :request_id` from the header `X-Request-ID`, a body key `X-Request-ID` stays out. Headers and cookies the schema does not declare are not examined. This holds for a field your request schema declares itself; a field inside `nested` takes the body's value, whatever source its own schema declares, and `embedded_array` takes its objects from the body in the same way.

A name the route declares and the schema does not is also answered from the address: `params[:id]` in `PUT /posts/1` is `"1"`, also when the query string or the body carries another `id`.

After validation, `params` follows the same rule: a key that names a declared field (by its name, or by its `source_name` when the matched route has no parameter of that name) is answered from the validated data only, through `params[...]`, `params[...]?`, `has_key?`, `fetch_all`, `json` and `to_h`. When validation left the field out, the key is absent, whatever the body or the query string carries under that name. `raw_params` and `params.to_unsafe_h` still return the request as it arrived.

Put this schema in `src/schemas/show_pet_schema.cr`:

```crystal
class ShowPetSchema < Amber::Schema::Definition
  field :id, Int64,
    required: true,
    source: Amber::Schema::ParamSource::Path

  field :include_visits, Bool,
    default: false,
    source: Amber::Schema::ParamSource::Query,
    source_name: "include_visits"

  field :request_id, String,
    source: Amber::Schema::ParamSource::Header,
    source_name: "X-Request-ID"
end
```

Then bind it in `src/controllers/pets_controller.cr` and declare the matching path in `config/routes.cr`:

```crystal
# src/controllers/pets_controller.cr
schema :show, ShowPetSchema

def show
  input = validated_as(ShowPetSchema)
  pet = Pet.find!(input.id.not_nil!)
  # Render the pet...
end
```

```crystal
# config/routes.cr
get "/pets/:id", PetsController, :show
```

## Conditional and nested contracts

`when_field` and `when_present` make fields required only when their condition applies:

```crystal
class AccountSchema < Amber::Schema::Definition
  field :kind, String, required: true, enum: ["person", "business"]

  when_field :kind, "person" do
    field :first_name, String, required: true
    field :last_name, String, required: true
  end

  when_field :kind, "business" do
    field :company_name, String, required: true
    field :tax_id, String, required: true
  end
end
```

Use `requires_together :latitude, :longitude` when all named fields must appear together. Use `requires_one_of :email, :phone` when exactly one must appear. Use `nested :address, AddressSchema` to validate an object with another schema; nested error paths are prefixed, such as `address.city`.

## Inherit from another schema

A schema that inherits from another one starts with everything its parent declares: the fields with their options, the required list, validators, nested schemas, conditional groups, source blocks, content types, result types and the `additional_properties` setting. This holds at every depth, and `Amber::Schema::OpenAPI` describes the inherited fields too.

```crystal
class NoteSchema < Amber::Schema::Definition
  content_type "application/json"
  additional_properties false

  field :title, String, required: true
end

class NoteFormSchema < NoteSchema
  field :_csrf, String
end
```

`NoteFormSchema` refuses `{}` with "Field 'title' is required", as `NoteSchema` does. It also accepts `_csrf`, which `NoteSchema` still refuses as an unknown key. What a subclass declares changes neither its parent nor another subclass:

| The subclass declares | Result in the subclass |
|---|---|
| a new field, validator, group, source block or content type | it stands next to the parent's |
| a field that the parent also has | its own declaration takes the place of the parent's, together with the parent's `required`, options, nested schema and place in a conditional group or source block |
| `validates_length`, `validates_range` or a similar rule for an inherited field | the parent's field with that rule added or changed |
| `additional_properties` or `validates_to` | its own setting |

Three things stay when a subclass declares a field again: the parent's own validators (`validate` and `validates`), its `requires_together` groups and its `requires_one_of` groups. A `validate :method_name` runs the subclass's method when it has one of that name.

The copy is made where the subclass is defined. What a reopened parent declares after that point reaches the subclasses defined later, and the earlier ones keep what they have. Declare everything in the parent before its first subclass.

## JSON, CBOR, and encrypted COSE

Declare every request and response representation the action actually supports:

```crystal
content_type "application/json", "application/cbor", "application/cose"
```

- `application/json` uses the same object contract as ordinary Amber JSON APIs.
- `application/cbor` carries the JSON-compatible contract as deterministic CBOR.
- `application/cose` carries that CBOR document in a tagged COSE Encrypt0 envelope using ChaCha20-Poly1305.

`respond_with` picks the response format from the `Accept` header among the types the response schema declares (all three when the action has no response schema). The highest `q` wins, and `q=0` refuses a type; any weight above 0 accepts it. A type the client names outright beats one it reaches through `*/*` or `application/*`, and `application/cose; cose-type="cose-encrypt0"` names Amber's COSE response outright. A range with any other parameter (`application/json; charset=utf-8`, `application/cose; cose-type="cose-sign1"`) counts only when no other range matches that type, so a wildcard in the same header decides instead. At equal quality COSE beats CBOR beats JSON, and a wildcard alone answers JSON. When the client accepts none of the declared types, the response is `406`. Pass `format: :json`, `:cbor` or `:cose` to choose the format yourself.

### Choosing JSON or CBOR

JSON is the default: a request with no `Accept` header, or with only a wildcard, gets JSON. Keep it that way for browser clients. Offer CBOR to Crystal clients, such as a native app or another server, that ask for it by name.

Measured on 2026-12-04 (Round 28, cards AC4 and AC7; method in [`benchmarks/digitalocean/round28/AC7/RESULTS.md`](../../benchmarks/digitalocean/round28/AC7/RESULTS.md); [how to get the raw data](../../benchmarks/digitalocean/round28/harness/README.md#where-the-results-live)):

| Per message, decode time | 202-byte game update | 2 KB record | 50 KB list |
|---|---:|---:|---:|
| $4 droplet, JSON into `JSON::Any` | 3.6 µs | 22.4 µs | 718 µs |
| $4 droplet, JSON into a `JSON::Serializable` struct | 3.2 µs | 19.0 µs | 530 µs |
| $4 droplet, CBOR into `JSON::Any` | 2.5 µs | 16.5 µs | 545 µs |
| $4 droplet, CBOR into a `CBOR::Serializable` struct | 1.2 µs | 7.3 µs | 224 µs |
| Chrome, the browser's own `JSON.parse` | 0.24 µs | 1.1 µs | 35 µs |
| Chrome, Crystal compiled to wasm, CBOR into a struct | 1.4 µs | 10.7 µs | 328 µs |

- **On the server,** CBOR decodes 24-31% faster than JSON and allocates less at every size (1.8, 10.3 and 324 KB against 2.6, 12.1 and 347 KB per message). Encoding CBOR allocates a third or less of what JSON does. With TLS 1.3 the body codec is about 7% of a request's CPU, so most of a request's cost is elsewhere.
- **Typed CBOR is the fastest path.** A struct that includes `Amber::Schema::CBOR::Serializable` decodes 2.4-2.7 times faster than the same struct through `JSON::Serializable` on the droplet, and allocates 17-75% less. It reads the `JSON::Field` options the struct already carries, so one type serves both formats:

  ```crystal
  struct GameUpdate
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter room_code : String
    getter tick_number : Int64
  end

  update = GameUpdate.from_cbor(request.body || IO::Memory.new, max_document_body_bytes: 65_536)
  response.write(update.to_cbor)
  ```

- **In a browser,** the engine's own `JSON.parse` is 6-10 times faster than the fastest Crystal decoder compiled to WebAssembly (typed CBOR) and 15-21 times faster than typed JSON in WebAssembly, so a web page should speak JSON.
- **On the wire,** CBOR is 9-18% smaller before compression: 176, 1,841 and 41,007 bytes against 202, 2,032 and 49,993.
- **COSE** costs about 700 bytes per request more than plain CBOR (14.5 against 13.7 KB end to end at TLS 1.3); small messages are sealed and opened on the stack and wiped after use.

CBOR decoding, tree or typed, is bounded to a 1 MiB document, 32 levels of nesting, and 16,384 collection items, and to the request's `max_document_body_bytes`. It rejects indefinite lengths, duplicate map keys, invalid UTF-8, trailing bytes, byte strings where a JSON-compatible value is required, and non-finite numbers.

COSE authenticates both inbound and outbound messages. Amber generates a fresh 96-bit nonce for every response, selects keys by COSE key ID, and supports a grace key during rotation. There is no built-in development key.

Generate a 32-byte key from the application root:

```bash
openssl rand -base64 32
```

Store the result in the deployment secret manager as `AMBER_WIRE_KEY`, and store a non-empty key ID such as `2026-08` as `AMBER_WIRE_KEY_ID`. Do not commit either value.

Create `config/wire_format.cr`:

```crystal
Amber::Schema::COSE.configure(
  Amber::Schema::COSE::KeyProvider.from_env!
)
```

Require it after `require "amber"` and before the controller glob in `config/application.cr`:

```crystal
require "amber"
require "./wire_format"
require "../src/controllers/application_controller"
require "../src/controllers/**"
require "./routes"
```

Clients send COSE Encrypt0 with algorithm `24` and receive the same interoperable envelope. The `X-Amber-Wire-Format` response header describes Amber's selected profile; it is informational and is not a substitute for verifying the authenticated COSE message.

## Generate OpenAPI from the same contract

The ordinary Amber router records route metadata. `Amber::Schema::OpenAPI.generate` combines it with the registered request and response schemas, including path/query/header parameters, body fields, supported media types, response status, constraints, and automatic error responses.

Create `src/controllers/open_api_controller.cr`:

```crystal
class OpenAPIController < ApplicationController
  def show
    response.content_type = "application/json"
    Amber::Schema::OpenAPI.generate(
      title: "Pet Tracker API",
      version: "2.0.0",
      description: "The executable contract for the Pet Tracker API",
      server_url: ENV["PUBLIC_URL"]? || "http://127.0.0.1:3000"
    )
  end
end
```

Add the endpoint in `config/routes.cr`:

```crystal
get "/openapi.json", OpenAPIController, :show
```

Request-body components contain only body fields. Path, query, header, and cookie fields are emitted as OpenAPI parameters, so the generated document does not incorrectly require a header field inside the JSON body.

The document lists the status that `response_schema` declares. An action without a `response_schema` is listed under `default`, because Amber cannot know which status it answers. For example, the 201 declaration above publishes its body schema under `201`.

## Migrate the deprecated validator gradually

Existing V1-style code continues to compile and run in Amber V2:

```crystal
validation = params.validation do
  required(:email) { |value| value.email? }
end
```

The compiler emits a deprecation warning because new code should use a controller schema. This warning is not a removal in V2.0. A safe application migration is:

1. Upgrade Amber and verify the existing application without rewriting validation.
2. Define a schema for one action.
3. Bind it with `schema :action, SchemaClass`.
4. Replace reads with `validated_as(SchemaClass)` or `validated_params`.
5. Add a response schema for API actions.
6. Repeat per action.

After a schema succeeds, `params` prioritizes its normalized values and falls back to the existing raw params wrapper for undeclared keys. This is the compatibility bridge that lets a controller move incrementally instead of requiring an application-wide conversion.
