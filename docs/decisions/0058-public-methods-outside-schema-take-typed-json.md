# 0058. Public methods outside Schema take and return typed JSON, not JSON::Any

Date: 2026-12-16. Pull requests: #2170 (controller, router, testing, contract) and the one that closes #2023 (pub/sub adapters, WebSockets). Issue: #2023.

## What was chosen
- A public method outside `Amber::Schema` takes or returns a `JSON::Serializable` type or a typed record wherever Amber knows the shape. Where the caller chooses the shape, the method is generic over the caller's type (`json(key, type : T.class) : T forall T`), so the type comes from the call.
- `JSON::Any` stays in a public signature only where the value is arbitrary JSON that Amber passes on without reading, or where it is `Amber::Schema`'s own input or validated map handed between Amber's parts. Each such line carries a comment saying which.
- Every method the issue lists, and every other public method outside `src/amber/schema/` that took or returned `JSON::Any` at v2-dev `38fecee`, has this outcome:

| Method | Outcome |
|---|---|
| `Amber::Testing::TestResponse#json : JSON::Any` | typed: `#json(type : T.class) : T`. It raises the stdlib's own errors: an empty or non-JSON body, a missing field or a wrong-typed field raises `JSON::ParseException` (for a `JSON::Serializable` type, the subclass `JSON::SerializableError`, whose message names the field); a `Time` or `UUID` value that does not convert raises `Time::Format::Error` or `ArgumentError`. |
| `Amber::Testing::Assertions#assert_json_body(response) : JSON::Any` | typed: `#assert_json_body(response, type : T.class) : T`, raising as `TestResponse#json` does. |
| `Amber::Contract.describe_schema_boundaries(schema_class, valid_payload : Hash(String, JSON::Any))` | typed: `valid_payload : JSON::Serializable`. A payload whose JSON is not an object raises `ArgumentError`. The internal `SchemaBoundaryCase#value` is `Int64 \| String`. |
| `Amber::Router::Params#json(key) : JSON::Any` | typed: `#json(key, type : T.class) : T`. A missing or empty parameter raises `Amber::Exceptions::BadRequest` `Parameter "<key>" has no JSON value`; text that is not valid UTF-8, is not one JSON document (malformed, or followed by more content), does not fit the type, or holds a `Time` or `UUID` value that does not convert raises `BadRequest` `Parameter "<key>" is not JSON of the expected shape`; it decodes through the same path as `Params#json_as`. Both answer 400 (the old method raised a bare `Exception`, a 500). `Params.parse_json_value(key, value, type)` is the shared parser. |
| `Amber::Controller::SchemaParamsWrapper#json(key) : JSON::Any` | typed: `#json(key, type : T.class) : T`, the same errors through `Params.parse_json_value`. |
| `Amber::Controller::SchemaParamsWrapper#validated_data : Hash(String, JSON::Any)` | private. Typed values come from the controller's `validated_as(T)`; the wrapper answers strings. |
| `Amber::Controller::SchemaParamsWrapper.new(validated_data, raw_params, names)` | kept, `:nodoc:`: Amber builds it from `Amber::Schema`'s validated map. |
| `Amber::Router::Parsers::ParamBudget#reserve_array_slot!(array : Array(JSON::Any), digits)` | typed: `#reserve_array_slot!(array : Array(T), digits : String, filler : T) : Int32 forall T`; the caller passes the padding value of its own element type. |
| `HTTP::Request#schema_request_data(&) : Hash(String, JSON::Any)` | kept, `:nodoc:`: `Amber::Schema::Parser`'s cache of the Schema's raw input map. |
| `Amber::Adapters::PubSubAdapter#publish(topic, sender_id, message : JSON::Any)`, `#subscribe(topic, &block : (String, JSON::Any) -> Nil)`, `#install_channel_listener` | typed: the message is an `Amber::WebSockets::Message` (pull request 2). |
| `Amber::Adapters::MemoryPubSubAdapter#publish`, `#subscribe`, `#install_channel_listener`; `Amber::WebSockets::Adapters::MemoryAdapter#publish`, `#on_message` | typed: `Amber::WebSockets::Message` (pull request 2). |
| `Amber::WebSockets::Channel.on_message(topic_path, client_socket_id, message : JSON::Any)`, the message `#handle_joined` and `#handle_message` receive, `#rebroadcast!`, `#broadcast!` | typed: `Message`. `rebroadcast!` and `broadcast!` take a `Message`, sent as it is, or a payload of any JSON-serializable type, wrapped in a `"message"` event (pull request 2). |
| `Amber::WebSockets::Decoders::Decoder#decode(raw) : JSON::Any`, `#encode(payload : JSON::Any)`, and the same methods of `JsonDecoder`, `TextDecoder` and `BinaryDecoder` | typed: `#decode(raw) : Message`, `#encode(message : Message) : String` (pull request 2). |
| `Amber::WebSockets::Message#payload : JSON::Any` (new) | kept: the application's payload, which Amber passes from sender to subscribers without reading. `Message#payload_as(type : T.class) : T` reads it as the channel's own type. |

## Why
- `JSON::Any` moves every type check to the line that reads the value, so a wrong shape fails deep inside an action, a channel or a test instead of where the JSON enters. A typed parameter or return value makes the compiler check each read and makes a wrong shape fail once, at the edge, with a stated error (Seth's typing standard, 2026-12-12; rule `amber-review/json-stays-at-the-perimeter`).
- Where the caller knows the shape and Amber does not (a parameter holding JSON, a response body in a test), only the caller can name the type, so the method takes it as an argument and returns that type.
- A WebSocket message's routing fields (`event`, `topic`) are read by Amber, so they are typed. Its `payload` belongs to the application: Amber forwards it unread, and one adapter carries every channel's messages, so no single payload type fits it. That one field stays `JSON::Any`, and `payload_as(T)` gives the channel its own type in one call.
- `Amber::Schema` is the request perimeter itself: its input and validated maps are `Hash(String, JSON::Any)` by design (#2023 scopes Schema internals out). The two methods that hand those maps between Amber's parts keep them and are hidden from the API docs.
- A parameter that holds JSON the client got wrong is a client error, so `params.json` refuses it with 400 rather than the 500 the old bare `raise` gave.
- Beta releases carry no backward-compatibility promise (Seth, 2026-12-10), so the signatures change directly, each with an upgrade note in its pull request.

## Evidence
- `spec/amber/testing/test_response_spec.cr` and `spec/amber/testing/assertions_spec.cr`: a typed body is returned; a missing field, a wrong-typed field, a `UInt8` field at 256, an empty body and non-JSON text each raise the exact stdlib error, on crystal-alpha, Crystal 1.22.1 and 1.20.0.
- `spec/amber/router/params_spec.cr` and `spec/amber/controller/schema_integration_spec.cr`: `params.json` returns the type; a missing, empty, malformed, wrong-shaped or non-UTF-8 value, a second document after the first, an impossible calendar day and a 35-character UUID each raise `BadRequest` with status 400 and the exact message.
- `spec/amber/contract/endpoint_boundary_contracts_spec.cr`: a typed payload becomes the Schema's map; a payload whose JSON is an array is refused with `ArgumentError`.
- `spec/amber/router/parsers/param_budget_spec.cr`: `reserve_array_slot!` pads a `UInt8` array with the caller's filler; the limit specs run unchanged on `Array(String?)`.
- The WebSocket and pub/sub evidence is listed in pull request 2.

## Rejected
- Keeping `JSON::Any` beside new typed overloads: two ways to read the same value, and the untyped one stays the easy one.
- A generic `Channel(T)` whose messages carry a `T` payload: the pub/sub adapter carries every channel's messages through one listener type, so the payload would be decoded per channel class after delivery, adding a new failure point (a payload that does not fit the channel's type) to every delivery. `Message#payload_as(T)` gives the same typed read where the channel asks for it.
- Restricting the generic methods to `JSON::Serializable` types: `Array(Note)`, `Hash(String, String)` and stdlib scalars are useful answers too, and every type with `from_json` is checked by the compiler.
- Raising `JSON::SerializableError` from `params.json`: the error would be answered as a 500 and its stdlib message names the app's type and parse position to the client.

## What would change it
- A pub/sub adapter that routes one channel's messages through its own typed listener, which would make a generic `Channel(T)` cost nothing at delivery.
- `Amber::Schema` gaining a typed validated value (a generated struct per schema), which would let `SchemaParamsWrapper.new` and `schema_request_data` drop `JSON::Any` too.

## Cost
- Apps change each call: `params.json("address")["city"]` becomes `params.json("address", Address).city`; `response.json["status"]` becomes `response.json(StatusReply).status`; `describe_schema_boundaries` takes a request struct; a channel reads `message.payload` or `message.payload_as(T)` where it read `message["payload"]`; a custom decoder or pub/sub adapter takes and returns `Amber::WebSockets::Message`.
