# Standalone program compiled by spec/amber/router/json_request_object_spec.cr.
#
# `Amber::Router::JSONRequestObject.read` is the only way to build a request
# object. Each flag below adds one call that would build one without the
# depth limit, the whole-body check and `_json`; the spec compiles the program
# once per flag and expects the compiler to refuse it. With no flag the
# program compiles and prints the params, which shows the refusals come from
# the added call alone.
require "../../../src/amber"

body = %({"a":"text"})
{% if flag?(:entry_from_json) %}
  Amber::Router::JSONRequestObject.from_json(body)
{% elsif flag?(:entry_new_from_pull) %}
  Amber::Router::JSONRequestObject.new(JSON::PullParser.new(body))
{% elsif flag?(:entry_to_json) %}
  Amber::Router::JSONRequestObject.read(body).to_json
{% end %}
puts Amber::Router::JSONRequestObject.read(body).to_params.to_a.sort.map { |key, value| "#{key}=#{value}" }.join(",")
