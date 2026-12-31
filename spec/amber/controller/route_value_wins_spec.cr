require "../../spec_helper"

# A name that the matched route declares is answered with the route's value,
# whatever the query string and the body send under it. Only a schema field that
# names its own source reads that source instead. The field's own name decides,
# not its `source_name`.

private FORM      = "application/x-www-form-urlencoded"
private MULTIPART = "multipart/form-data"
private JSON_BODY = "application/json"
private CBOR_BODY = "application/cbor"
private COSE_BODY = "application/cose"

private BODY_FORMATS = {FORM, MULTIPART, JSON_BODY, CBOR_BODY, COSE_BODY}

# What each source sends under each name. A route has `:id` alone, or `:post_id`
# before it; `recordId` is a body key only.
private VALUES = {
  "id"      => {route: "1", query: "2", body: "3", record_id: "4"},
  "post_id" => {route: "5", query: "6", body: "7", record_id: "4"},
}

# Whether a field's name, its `source_name`, both or neither is the route
# parameter `id`, and the field to read.
private NAME_CLASHES = {name_is_id: "id", source_name_is_id: "record", both_are_id: "id", neither_is_id: "record"}

{% for name, declaration in {
                              "Open"           => "field :title, String",
                              "Closed"         => "field :title, String\nadditional_properties false",
                              "PlainField"     => "field :id, String",
                              "TwoFields"      => "field :post_id, String\nfield :id, String",
                              "ClosedField"    => "field :id, String\nadditional_properties false",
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

class RouteWinsController < Amber::Controller::Base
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
    validated_params.try(&.[name]?).try(&.as_s)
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

# The rule: for each way an action is declared and each road, the sources that
# may answer *name*, first one present wins.
private def sources_in_order(action : Symbol, name : String, road : String, format : String, sent : Set(Symbol)) : Array(Symbol)
  raw_reads_body = {FORM, MULTIPART, JSON_BODY}.includes?(format)
  if road.in?("raw to_h", "to_unsafe_h")
    return raw_reads_body ? [:route, :body, :query] : [:route, :query]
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
    declared = {plain_field: [:route, :body], two_fields: [:route, :body], body_field: [:body], path_field: [:route], query_field: [:query], name_is_id: [:route, :record_id], both_are_id: [:route, :body]}[action]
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

private def request_bytes(method : String, target : String, format : String, body : Bytes) : IO::Memory
  content_type = format == MULTIPART ? "#{format}; boundary=b" : format
  raw = IO::Memory.new
  raw << method << ' ' << target << " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n"
  raw << "Content-Type: " << content_type << "\r\nContent-Length: " << body.size << "\r\n\r\n"
  raw.write(body)
  raw.rewind
end

private def controller_for(action : Symbol, names : Array(String), format : String, sent : Set(Symbol)) : RouteWinsController
  target = "/route-wins/#{action}"
  names.each { |name| target += "/#{VALUES[name][:route]}" } if sent.includes?(:route)
  target += "?" + names.join('&') { |name| "#{name}=#{VALUES[name][:query]}" } if sent.includes?(:query)
  fields = {"title" => "t"}
  names.each { |name| fields[name] = VALUES[name][:body] } if sent.includes?(:body)
  fields["recordId"] = VALUES["id"][:record_id] if sent.includes?(:record_id)
  request = HTTP::Request.from_io(request_bytes("PUT", target, format, body_bytes(format, fields)))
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
      {% for action in %w(no_schema open closed plain_field two_fields body_field path_field query_field name_is_id source_name_is_id both_are_id neither_is_id) %}
        put "/route-wins/{{action.id}}", RouteWinsController, :open
        put "/route-wins/{{action.id}}/:id", RouteWinsController, :open
        put "/route-wins/{{action.id}}/:post_id/:id", RouteWinsController, :open
      {% end %}
      put "/route-wins-posts/:id", RouteWinsController, :open
      put "/route-wins-closed/:id", RouteWinsController, :closed_field
      put "/route-wins-merged/:id", RouteWinsController, :merged_without_schema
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
    list_of_actions = {:no_schema, :open, :closed, :plain_field, :two_fields, :body_field, :path_field, :query_field, :name_is_id, :source_name_is_id, :both_are_id, :neither_is_id}
    list_of_actions.each do |action|
      BODY_FORMATS.to_a.cartesian_product([["id"], ["post_id", "id"]], (0...8).to_a).each do |format, names, bits|
        sent = Set(Symbol).new
        {:route, :query, :body}.each_with_index { |source, bit| sent << source if bits.bit(bit) == 1 }
        clashing_field = NAME_CLASHES[action]?
        sent << :record_id if clashing_field && sent.includes?(:body)
        controller = controller_for(action, names, format, sent)
        controller.run_before_filter(action)

        if action == :closed && sent.includes?(:body)
          cases += 1
          codes = controller.validation_result.try(&.errors.map { |error| {error.field, error.code} })
          list_of_differences << "closed #{names} #{format} #{sent}: #{codes}" unless codes.try(&.sort) == names.sort.map { |name| {name, "unexpected_field"} }
          next
        end

        names.each do |name|
          by_road = controller.value_by_road(name, has_schema: action != :no_schema)
          by_road["field"] = controller.validated_text(clashing_field) if clashing_field && name == "id"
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
    # 12 actions * 5 formats * 8 states = 480 requests for each number of route names.
    # One name is read on 9 roads, two names on 18; the 4 name clashes add the field's
    # own value. The 20 closed refusals are one case each.
    cases.should eq (460 * 9 + 160 + 20) + (460 * 18 + 160 + 20)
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
    request = HTTP::Request.from_io(request_bytes("PUT", "/route-wins/open/1", JSON_BODY, body)).as(HTTP::Request)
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
    request = HTTP::Request.from_io(request_bytes("PUT", "/route-wins/open/1", JSON_BODY, body)).as(HTTP::Request)
    controller = RouteWinsController.new(HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new)))
    controller.run_before_filter(:nested)
    controller.nested.should eq({"1", "4"})
  end
end
