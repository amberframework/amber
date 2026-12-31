# 0088. The matched route's value wins over the query and the body

Date: 2026-12-31.

## What was chosen

A name the matched route declares is answered with the route's value in
`params`, `params.to_h`, validated data and `validate_request`, whatever the
query string or the body sends under it. A schema field that names no source
and shares its name with a route parameter reads the route too. Only a field
that names its source (`source:` or a `from_...` block) reads that source.
The field's own name decides: `field :record, source_name: "id"` still reads the
body's `id`, and `params[:id]` answers the route's value in the same request.
`Amber::Router::Params.put_route_values_over` holds the rule for whole hashes.

## Why

An action authorizes and loads the record its address names. When the body
could replace that name, `PUT /posts/1` with `id=2` changed post 2. The safe
answer has to be the one a developer gets without reading the guide.

## Evidence

`spec/amber/controller/route_value_wins_spec.cr` walks every combination of
route, query and body, one and two route parameters, five body formats, twelve
ways to declare the action and every way to read the values: 12,780 cases in
memory.

## Rejected

- Leaving declared fields on the body and saying so in the guide: the unsafe
  reading would stay the default one.
- Answering 422 when a closed schema's field reads the route and the body
  sends the same name: clients commonly send the whole resource, its id
  included.

## What would change it

A route parameter that an app must be able to replace from the body without
naming the source in its schema.
