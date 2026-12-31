require "../../spec_helper"

# A name that the matched route declares is answered with the route's value,
# whatever the query string and the body send under it. Only a schema field that
# names its own source reads that source instead. The field's own name decides,
# not its `source_name`. A body key with the `source_name` of a field that reads
# elsewhere answers for nothing.

private FORM      = "application/x-www-form-urlencoded"
private MULTIPART = "multipart/form-data"
private JSON_BODY = "application/json"
private CBOR_BODY = "application/cbor"
private COSE_BODY = "application/cose"

private BODY_FORMATS = {FORM, MULTIPART, JSON_BODY, CBOR_BODY, COSE_BODY}

# What each source sends under each name. A route has `:id` alone, or `:post_id`
# before it; `recordId` is a body key only.
private VALUES = {
  "id"      => {route: "1", query: "2", body: "3", record_id: "4", header: "8", cookie: "9"},
  "post_id" => {route: "5", query: "6", body: "7", record_id: "4", header: "10", cookie: "11"},
}

# Whether a field's name, its `source_name`, both or neither is the route
# parameter `id`, and the field to read.
private NAME_CLASHES = {name_is_id: "id", source_name_is_id: "record", both_are_id: "id", neither_is_id: "record"}

{% for name, declaration in {
                              "Open"           => "field :title, String",
                              "Closed"         => "field :title, String\nadditional_properties false",
                              "PlainField"     => "field :id, String",
                              "TwoFields"      => "field :post_id, String\nfield :id, String",
                              "ClosedField"    => "field :title, String\nfield :id, String\nadditional_properties false",
                              "BodyField"      => "from_body do\nfield :id, String\nend",
                              "Renamed"        => "additional_properties false\nfield :id, String, source_name: \"recordId\"\nfield :record, String, source_name: \"id\"",
                              "PathField"      => "from_path do\nfield :id, String\nend",
                              "QueryField"     => "from_query do\nfield :id, String\nend",
                              "NameIsId"       => "field :id, String, source_name: \"recordId\"",
                              "SourceNameIsId" => "field :record, String, source_name: \"id\"",
                              "BothAreId"      => "field :id, String, source_name: \"id\"",
                              "NeitherIsId"    => "field :record, String, source_name: \"recordId\"",
                            } %}
  class RouteWins{{name.id}}Schema < Amber::Schema::Definition
    content_type {{FORM}}, {{MULTIPART}}, {{JSON_BODY}}, {{CBOR_BODY}}, {{COSE_BODY}}
    {{declaration.id}}
  end
{% end %}

class RouteWinsInnerSchema < Amber::Schema::Definition
  field :id, String
end

class RouteWinsNestedSchema < Amber::Schema::Definition
  nested :post, RouteWinsInnerSchema
end

class RouteWinsHeaderRoleSchema < Amber::Schema::Definition
  field :role, String, source: Amber::Schema::ParamSource::Header, source_name: "X-Role"
end

class RouteWinsController < Amber::Controller::Base
  schema :header_role, RouteWinsHeaderRoleSchema
  schema :open, RouteWinsOpenSchema
  schema :closed, RouteWinsClosedSchema
  schema :plain_field, RouteWinsPlainFieldSchema
  schema :two_fields, RouteWinsTwoFieldsSchema
  schema :closed_field, RouteWinsClosedFieldSchema
  schema :body_field, RouteWinsBodyFieldSchema
  schema :path_field, RouteWinsPathFieldSchema
  schema :query_field, RouteWinsQueryFieldSchema
  schema :renamed, RouteWinsRenamedSchema
  schema :nested, RouteWinsNestedSchema
  schema :name_is_id, RouteWinsNameIsIdSchema
  schema :source_name_is_id, RouteWinsSourceNameIsIdSchema
  schema :both_are_id, RouteWinsBothAreIdSchema
  schema :neither_is_id, RouteWinsNeitherIsIdSchema

  def no_schema
    params["id"]
  end

  def header_role
    "role=#{params["role"]?} X-Role=#{params["X-Role"]?}"
  end

  def open
    "#{params[:id]} #{params["title"]?}"
  end

  def closed_field
    params[:id]
  end

  def nested : {String, String?}
    inner = validated_as(RouteWinsNestedSchema).post_schema || raise "no nested post"
    {params["id"], inner.id}
  end

  def renamed : {String?, String?}
    fields = validated_as(RouteWinsRenamedSchema)
    {fields.id, fields.record}
  end

  def merged_without_schema : String
    validate_request("no_schema").data.try(&.["id"]?).try(&.as_s) || "absent"
  end

  def validated_text(name : String) : String?
    validated_params.try(&.[name]?).try(&.to_s)
  end

  def body_as_sent : HTTP::Params
    raw_params.form_params
  end

  # The value of *name* on every road an action can read it.
  def value_by_road(name : String, has_schema : Bool) : Hash(String, String?)
    by_road = {
      "params[]"      => (params[name] rescue nil),
      "params[]?"     => params[name]?,
      "has_key?"      => params.has_key?(name) ? params[name]? : nil,
      "fetch_all"     => params.fetch_all(name).first?.try(&.to_s),
      "raw to_h"      => raw_params.to_h[name]?,
      "to_unsafe_h"   => params.to_unsafe_h[name]?,
      "validated"     => validated_text(name),
      "params.to_h"   => nil,
      "without_scope" => nil,
    } of String => String?
    if has_schema
      by_road["params.to_h"] = params.to_h[name]?.try(&.to_s)
    else
      by_road["without_scope"] = validate_request("no_schema").data.try(&.[name]?).try(&.as_s)
    end
    by_road
  end
end

# The actions whose schema reads `record` from another source under the name
# `id`, with that source and the kind of schema. A copy schema has a body field
# that reads `id` too.
private RECORD_ACTIONS = {} of Symbol => {Symbol, Symbol}

{% for source, own_source in {"path" => :route, "query" => :query, "header" => :header, "cookie" => :cookie} %}
  {% for kind, declaration in {
                                "open"        => "",
                                "closed"      => "additional_properties false",
                                "open_copy"   => "field :copy, String, source_name: \"id\"",
                                "closed_copy" => "additional_properties false\nfield :copy, String, source_name: \"id\"",
                              } %}
    class RouteWins{{(source + "_" + kind).camelcase.id}}Schema < Amber::Schema::Definition
      content_type {{FORM}}, {{MULTIPART}}, {{JSON_BODY}}, {{CBOR_BODY}}, {{COSE_BODY}}
      field :title, String
      field :record, String, source: Amber::Schema::ParamSource::{{source.camelcase.id}}, source_name: "id"
      {{declaration.id}}
    end

    class RouteWinsController
      schema {{(source + "_" + kind).id.symbolize}}, RouteWins{{(source + "_" + kind).camelcase.id}}Schema
    end

    RECORD_ACTIONS[{{(source + "_" + kind).id.symbolize}}] = { {{own_source}}, {{kind.id.symbolize}} }
  {% end %}
{% end %}

# Two fields from each source, a text and a number, with what that source sends.
# Each reads the name `wire_` plus its own.
private FIELDS_FROM_ELSEWHERE = {
  "path_1" => "11", "query_1" => "21", "header_1" => "31", "cookie_1" => "41",
  "path_2" => "12", "query_2" => "22", "header_2" => "32", "cookie_2" => "42",
}

# One value of each kind a JSON body can send.
private JSON_VALUES = [%("from body"), "7", "true", "null", %(["from body"]), %({"role":"from body"})]

{% for kind, declaration in {"open" => "", "closed" => "additional_properties false"} %}
  class RouteWinsTwoFromEach{{kind.camelcase.id}}Schema < Amber::Schema::Definition
    {% for type, number in {"String" => 1, "Int32" => 2} %}
      {% for source in %w(path query header cookie) %}
        field {{(source + "_" + number.stringify).id.symbolize}}, {{type.id}}, source: Amber::Schema::ParamSource::{{source.camelcase.id}}, source_name: {{"wire_" + source + "_" + number.stringify}}
      {% end %}
      field {{("plain_" + number.stringify).id.symbolize}}, String
    {% end %}
    {{declaration.id}}
  end

  class RouteWinsController
    schema {{("two_from_each_" + kind).id.symbolize}}, RouteWinsTwoFromEach{{kind.camelcase.id}}Schema
  end
{% end %}

# The names a closed schema refuses: those the body sends and no body field
# reads, and a declared field's name in the query string.
private def refused_names(action : Symbol, names : Array(String), sent : Set(Symbol)) : Array(String)
  sent_in_body = sent.includes?(:body) ? names : [] of String
  case RECORD_ACTIONS[action]?.try(&.[1]) || action
  when :closed       then sent_in_body
  when :closed_copy  then sent_in_body - ["id"]
  when :closed_field then sent_in_body - ["id"] + (sent.includes?(:query) ? ["id"] : [] of String)
  else                    [] of String
  end
end

# The rule: for each way an action is declared and each road, the sources that
# may answer *name*, first one present wins.
private def sources_in_order(action : Symbol, name : String, road : String, format : String, sent : Set(Symbol)) : Array(Symbol)
  raw_reads_body = {FORM, MULTIPART, JSON_BODY}.includes?(format)
  if road.in?("raw to_h", "to_unsafe_h")
    return raw_reads_body ? [:route, :body, :query] : [:route, :query]
  end

  if name == "id" && (record = RECORD_ACTIONS[action]?)
    return [record[0]] if road == "field"
    return record[1].in?(:open_copy, :closed_copy) ? [:body] : [] of Symbol if road == "copy"
    action = :source_name_is_id
  end

  if road == "field"
    return {name_is_id: [:route, :record_id], source_name_is_id: [:body], both_are_id: [:route, :body], neither_is_id: [:record_id]}[action]
  end

  # Only one schema declares `post_id`; for the others it is an undeclared name.
  action = :open if name == "post_id" && !action.in?(:no_schema, :two_fields)

  case action
  when :no_schema
    case road
    when "without_scope"            then [:route, :body, :query]
    when "validated", "params.to_h" then [] of Symbol
    when "fetch_all"                then format.in?(FORM, MULTIPART) ? [:route, :query, :body] : [:route, :query]
    else                                 raw_reads_body ? [:route, :query, :body] : [:route, :query]
    end
  when :source_name_is_id
    road.in?("without_scope", "validated") ? [] of Symbol : [:route]
  when :open, :closed, :neither_is_id
    if road == "without_scope" || (road == "validated" && !sent.includes?(:body))
      [] of Symbol
    else
      [:route, :body, :query]
    end
  else
    declared = {plain_field: [:route, :body], closed_field: [:route, :body], two_fields: [:route, :body], body_field: [:body], path_field: [:route], query_field: [:query], name_is_id: [:route, :record_id], both_are_id: [:route, :body]}[action]
    road == "without_scope" ? [] of Symbol : declared
  end
end

private def cose_provider : Amber::Schema::COSE::KeyProvider
  Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "test")
end

private def body_bytes(format : String, fields : Hash(String, String)) : Bytes
  json_fields = fields.transform_values { |value| JSON::Any.new(value) }
  case format
  when FORM      then URI::Params.encode(fields).to_slice
  when JSON_BODY then fields.to_json.to_slice
  when CBOR_BODY then Amber::Schema::CBOR.encode(json_fields)
  when COSE_BODY then Amber::Schema::COSE.encrypt0(Amber::Schema::CBOR.encode(json_fields), cose_provider)
  else
    parts = fields.join { |name, value| %(--b\r\nContent-Disposition: form-data; name="#{name}"\r\n\r\n#{value}\r\n) }
    "#{parts}--b--\r\n".to_slice
  end
end

private def request_bytes(method : String, target : String, format : String, body : Bytes, headers : String = "") : IO::Memory
  content_type = format == MULTIPART ? "#{format}; boundary=b" : format
  raw = IO::Memory.new
  raw << method << ' ' << target << " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n" << headers
  raw << "Content-Type: " << content_type << "\r\nContent-Length: " << body.size << "\r\n\r\n"
  raw.write(body)
  raw.rewind
end

private def controller_for(action : Symbol, names : Array(String), format : String, sent : Set(Symbol)) : RouteWinsController
  target = "/route-wins"
  names.each { |name| target += "/#{VALUES[name][:route]}" } if sent.includes?(:route)
  target += "?" + names.join('&') { |name| "#{name}=#{VALUES[name][:query]}" } if sent.includes?(:query)
  fields = {"title" => "t"}
  names.each { |name| fields[name] = VALUES[name][:body] } if sent.includes?(:body)
  fields["recordId"] = VALUES["id"][:record_id] if sent.includes?(:record_id)
  headers = sent.includes?(:header) ? names.join { |name| "#{name}: #{VALUES[name][:header]}\r\n" } : ""
  headers += "Cookie: #{names.join("; ") { |name| "#{name}=#{VALUES[name][:cookie]}" }}\r\n" if sent.includes?(:cookie)
  controller_reading(target, format, body_bytes(format, fields), headers)
end

private def controller_reading(target : String, format : String, body : Bytes, headers : String) : RouteWinsController
  request = HTTP::Request.from_io(request_bytes("PUT", target, format, body, headers))
  raise "expected a request, got #{request.inspect}" unless request.is_a?(HTTP::Request)
  RouteWinsController.new(HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new)))
end

describe "A name the matched route declares" do
  pipeline = Amber::Pipe::Pipeline.new
  saved_provider = Amber::Schema::COSE.key_provider

  before_each do
    Amber::Schema::COSE.configure(cose_provider)
    pipeline = Amber::Pipe::Pipeline.new
    Amber::Server.router.draw :web do
      put "/route-wins", RouteWinsController, :open
      put "/route-wins/:id", RouteWinsController, :open
      put "/route-wins/:post_id/:id", RouteWinsController, :open
      put "/route-wins-posts/:id", RouteWinsController, :open
      put "/route-wins-closed/:id", RouteWinsController, :closed_field
      put "/route-wins-merged/:id", RouteWinsController, :merged_without_schema
      put "/route-wins-role", RouteWinsController, :header_role
      put "/route-wins-two", RouteWinsController, :open
      put "/route-wins-two/:wire_path_1/:wire_path_2", RouteWinsController, :open
    end
    pipeline.build :web do
    end
    pipeline.prepare_pipelines
  end

  after_each { Amber::Schema::COSE::Configuration.key_provider = saved_provider }

  answer = ->(method : String, target : String, format : String, fields : Hash(String, String)) do
    output = IO::Memory.new
    input = request_bytes(method, target, format, body_bytes(format, fields))
    Amber::Server::RequestLoop.new(pipeline).process(input, output)
    HTTP::Client::Response.from_io(output.rewind).body
  end

  it "follows one order of sources for every state, format, schema and road" do
    cases = 0
    list_of_differences = [] of String
    list_of_actions = [:no_schema, :open, :closed, :plain_field, :closed_field, :two_fields, :body_field, :path_field, :query_field, :name_is_id, :source_name_is_id, :both_are_id, :neither_is_id] + RECORD_ACTIONS.keys
    list_of_actions.each do |action|
      BODY_FORMATS.to_a.cartesian_product([["id"], ["post_id", "id"]], (0...32).to_a).each do |format, names, bits|
        sent = Set(Symbol).new
        {:route, :query, :body, :header, :cookie}.each_with_index { |source, bit| sent << source if bits.bit(bit) == 1 }
        clashing_field = NAME_CLASHES[action]?
        sent << :record_id if clashing_field && sent.includes?(:body)
        controller = controller_for(action, names, format, sent)
        controller.run_before_filter(action)

        if (refused = refused_names(action, names, sent)).any?
          cases += 1
          codes = controller.validation_result.try(&.errors.map { |error| {error.field, error.code} })
          list_of_differences << "#{action} #{names} #{format} #{sent}: #{codes}" unless codes.try(&.sort) == refused.sort.map { |name| {name, "unexpected_field"} }
          next
        end

        names.each do |name|
          by_road = controller.value_by_road(name, has_schema: action != :no_schema)
          by_road["field"] = controller.validated_text(clashing_field) if clashing_field && name == "id"
          {"field" => "record", "copy" => "copy"}.each { |road, field| by_road[road] = controller.validated_text(field) } if name == "id" && RECORD_ACTIONS.has_key?(action)
          by_road.each do |road, value|
            cases += 1
            source = sources_in_order(action, name, road, format, sent).find { |candidate| sent.includes?(candidate) }
            wanted = source.try { |present| VALUES[name][present] }
            list_of_differences << "#{action} #{names} #{format} #{sent.to_a} #{name} #{road}: #{value.inspect}, not #{wanted.inspect}" if value != wanted
          end
        end
      end
    end
    list_of_differences.first(12).should be_empty, "#{list_of_differences.size} of #{cases} cases differ:\n#{list_of_differences.first(12).join('\n')}"
    # 5 formats * 32 states = 160 requests for each action and number of route
    # names. One name is read on 9 roads, two names on 18. The 4 name clashes add
    # the field's own value, the 16 record actions that and `copy`. A refusal is
    # one case: 80 of `closed` and of each closed record action, 80 of
    # `closed_field` (120 with two names) and, with two names, 80 of each closed copy.
    cases.should eq (1_920 * 9 + 640 + 160) + (2_240 * 11 + 320) + (1_880 * 18 + 640 + 200) + (1_920 * 20 + 640)
  end

  it "takes each of two fields per source only from that source, whatever kind of value the body sends" do
    cases = 0
    list_of_differences = [] of String
    from_elsewhere = {"/route-wins-two/11/12?wire_query_1=21&wire_query_2=22", "wire_header_1: 31\r\nwire_header_2: 32\r\nCookie: wire_cookie_1=41; wire_cookie_2=42\r\n"}
    list_of_names = FIELDS_FROM_ELSEWHERE.keys
    sets_of_names = [[] of String, list_of_names] + list_of_names.each_combination(1).to_a + list_of_names.each_combination(2).to_a
    [:two_from_each_open, :two_from_each_closed].cartesian_product(["", "wire_"], JSON_VALUES, [true, false], sets_of_names).each do |action, prefix, json_value, is_sent, names|
      keys = names.map { |name| prefix + name }
      fields = keys.map { |key| %("#{key}":#{json_value}) } << %("plain_1":"a") << %("plain_2":"b")
      fields << %("extra":#{json_value}) if action == :two_from_each_open
      target, headers = is_sent ? from_elsewhere : {"/route-wins-two", ""}
      controller = controller_reading(target, JSON_BODY, "{#{fields.join(',')}}".to_slice, headers)
      controller.run_before_filter(action)
      state = "#{action} #{keys} #{json_value} sent elsewhere: #{is_sent}"

      if action == :two_from_each_closed && keys.any?
        cases += 1
        codes = controller.validation_result.try(&.errors.map { |error| {error.field, error.code} })
        list_of_differences << "#{state}: #{codes}" unless codes.try(&.sort) == keys.sort.map { |key| {key, "unexpected_field"} }
        next
      end

      cases += 1
      others = {controller.validated_text("plain_1"), controller.validated_text("plain_2"), controller.validated_text("extra").nil?}
      list_of_differences << "#{state}: #{others}" if others != {"a", "b", action == :two_from_each_closed}
      FIELDS_FROM_ELSEWHERE.each do |name, sent_value|
        {name, "wire_#{name}"}.each do |key|
          controller.value_by_road(key, has_schema: true).each do |road, value|
            next if road.in?("raw to_h", "to_unsafe_h", "without_scope")
            cases += 1
            # `params` also answers a parameter of the matched route.
            is_answered = is_sent && (key == name || (name.starts_with?("path") && road != "validated"))
            wanted = is_answered ? sent_value : nil
            list_of_differences << "#{state} #{key} #{road}: #{value.inspect}, not #{wanted.inspect}" if value != wanted
          end
        end
      end
    end
    list_of_differences.first(12).should be_empty, "#{list_of_differences.size} of #{cases} cases differ:\n#{list_of_differences.first(12).join('\n')}"
    # 2 kinds of name * 6 values * 2 * 38 sets of keys (none, each, each pair and
    # all) = 912 requests for each schema. Each that is accepted reads 8 fields
    # under 2 names on 6 roads. The closed schema accepts the 24 without a key.
    cases.should eq 912 * (1 + 8 * 2 * 6) + 24 * (1 + 8 * 2 * 6) + 888
  end

  it "changes the record in the address for a browser's PUT /posts/1 with id=2 in the form" do
    answer.call("POST", "/route-wins-posts/1", FORM, {"_method" => "PUT", "id" => "2", "title" => "New"}).should eq "1 New"
  end

  it "reaches the action through the server in every body format" do
    BODY_FORMATS.each { |format| answer.call("PUT", "/route-wins-posts/1?id=2", format, {"id" => "3", "title" => "t"}).should eq "1 t" }
  end

  it "wins in validate_request without a schema, through the server" do
    BODY_FORMATS.each do |format|
      answer.call("PUT", "/route-wins-merged/1?id=2", format, {"title" => "t"}).should eq "1"
      answer.call("PUT", "/route-wins-merged/1", format, {"id" => "3"}).should eq "1"
    end
  end

  it "reads the route for a field with a route parameter's name and the body for one with only its source name" do
    body = %({"id":"3","recordId":"4"}).to_slice
    request = HTTP::Request.from_io(request_bytes("PUT", "/route-wins/1", JSON_BODY, body)).as(HTTP::Request)
    controller = RouteWinsController.new(HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new)))
    controller.run_before_filter(:renamed)
    controller.renamed.should eq({"1", "3"})
  end

  it "accepts and ignores the body's id in a closed schema whose field reads the route" do
    BODY_FORMATS.each { |format| answer.call("PUT", "/route-wins-closed/1", format, {"id" => "3"}).should eq "1" }
  end

  it "answers a second read the same and leaves the parsed body as it was sent" do
    sent = Set{:route, :query, :body}
    BODY_FORMATS.each do |format|
      {:no_schema, :open}.each do |action|
        controller = controller_for(action, ["post_id", "id"], format, sent)
        controller.run_before_filter(action)
        first_read = controller.value_by_road("id", has_schema: action == :open)
        controller.value_by_road("id", has_schema: action == :open).should eq first_read
      end
    end
    controller = controller_for(:no_schema, ["post_id", "id"], FORM, sent)
    controller.value_by_road("id", has_schema: false)
    controller.body_as_sent["id"].should eq "3"
  end

  it "leaves the same name inside a nested schema to the body" do
    body = %({"id":"3","post":{"id":"4"}}).to_slice
    request = HTTP::Request.from_io(request_bytes("PUT", "/route-wins/1", JSON_BODY, body)).as(HTTP::Request)
    controller = RouteWinsController.new(HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new)))
    controller.run_before_filter(:nested)
    controller.nested.should eq({"1", "4"})
  end

  it "leaves params without the body's X-Role beside a header field of that name, through the server" do
    body = %({"X-Role":"from body"}).to_slice
    {"X-Role: member\r\n" => "role=member X-Role=", "" => "role= X-Role="}.each do |headers, wanted|
      output = IO::Memory.new
      Amber::Server::RequestLoop.new(pipeline).process(request_bytes("PUT", "/route-wins-role", JSON_BODY, body, headers), output)
      HTTP::Client::Response.from_io(output.rewind).body.should eq wanted
    end
  end
end
