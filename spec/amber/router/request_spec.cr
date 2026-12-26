require "../../spec_helper"
require "uuid/json"

# The nested object the JSON body example reads with `params.json`.
private struct RequestSpecAddress
  include JSON::Serializable
  getter city : String
end

private struct NestedExample
  include JSON::Serializable
  getter another_object : String = ""

  def initialize
  end
end

struct RequestSpecIdentifiedDocument
  include JSON::Serializable

  getter id : UUID
end

struct RequestSpecDatedDocument
  include JSON::Serializable
  getter sent_at : Time
end

private struct DatedEnvelope
  include JSON::Serializable
  getter nested : RequestSpecDatedDocument?
  getter optional : Time?
  @[JSON::Field(key: "delivered")]
  getter renamed : Time?
end

private struct ApplicationRejectedDocument
  include JSON::Serializable
  getter id : UInt8 = 0_u8

  def after_initialize : Nil
    raise ArgumentError.new("Application callback rejected this record") if id == 1_u8
    raise ArgumentError.new("Invalid time") if id == 2_u8
    Time.parse_rfc3339("callback") if id == 3_u8
  end
end

private struct SubmittedDocument
  include JSON::Serializable
  getter ids : Array(UInt8) = [] of UInt8
  getter example_object : NestedExample = NestedExample.new
end

# A document whose root is a stack of nested arrays around one integer.
# `JSON::Serializable` reads an object root, so this type walks the arrays
# itself and counts them.
private struct NestedListDocument
  include JSON::Serializable
  getter depth : UInt16

  def initialize(@depth : UInt16)
  end

  def self.new(pull : JSON::PullParser) : self
    depth = 0_u16
    while pull.kind.begin_array?
      pull.read_begin_array
      depth += 1_u16
    end
    pull.read_int
    depth.times { pull.read_end_array }
    new(depth)
  end
end

private def document_request(body : String) : HTTP::Request
  HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
end

private def limited_document_request(body : String) : HTTP::Request
  config = Amber::Configuration::ParamsConfig.new
  config.max_document_body_bytes = 16
  request = document_request(body)
  request.param_budget = Amber::Router::Parsers::ParamBudget.new(config)
  request
end

module Amber::Router
  describe Params do
    describe "#override_in_form_body?" do
      it "leaves JSON for the typed reader while checking for a form override" do
        # An encoded query makes method selection inspect possible overrides.
        # The JSON key and the form-shaped text inside the string are data.
        body = %({"ids":[1],"_method":"DELETE","example_object":{"another_object":"a&_method=PATCH&b"}})
        request = HTTP::Request.new("POST", "/?hint=%61", HTTP::Headers{"Content-Type" => "application/json"}, body)
        request.method.should eq "POST"
        request.params.override_in_form_body?("_method").should be_nil
        document = request.params.json_as(SubmittedDocument)
        document.ids.should eq [1_u8]
        document.example_object.another_object.should eq "a&_method=PATCH&b"
        request.params["_method"].should eq "DELETE"
        request.method.should eq "POST"
      end

      context "at the boundary: an empty JSON object" do
        it "keeps the empty object intact" do
          request = document_request("{}")
          request.params.override_in_form_body?("_method").should be_nil
          request.read_document_body.should eq "{}"
        end
      end

      context "just past the boundary: an empty JSON body" do
        it "leaves refusal to the JSON reader" do
          request = document_request("")
          request.params.override_in_form_body?("_method").should be_nil
          failure = expect_raises(Amber::Exceptions::BadRequest) { request.params.json_as(SubmittedDocument) }
          failure.message.should eq "The JSON request body is empty."
          failure.status_code.should eq 400
        end
      end
    end

    describe "#json_as" do
      it "decodes the original nested document after a field read" do
        request = document_request(%({"ids":[1,2,3],"example_object":{"another_object":"test"}}))
        request.params["ids"].should eq "[1,2,3]"
        document = request.params.json_as(SubmittedDocument)
        document.ids.should eq [1_u8, 2_u8, 3_u8]
        document.example_object.another_object.should eq "test"
      end

      it "reads a valid typed timestamp and remembers malformed timestamps as HTTP 400" do
        valid = document_request(%({"sent_at":"2026-12-13T00:00:00Z"}))
        valid.params.json_as(RequestSpecDatedDocument).sent_at.should eq Time.utc(2026, 12, 13)

        request = document_request(%({"sent_at":"yesterday"}))
        failure = expect_raises(Amber::Exceptions::BadRequest) { request.params.json_as(RequestSpecDatedDocument) }
        failure.status_code.should eq 400
        failure.message.should eq "Invalid JSON request document."
        expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(RequestSpecDatedDocument) }.should be(failure)
        expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
      end

      it "refuses a UUID field that does not convert with HTTP 400" do
        valid = document_request(%({"id":"00000000-0000-0000-0000-000000000001"}))
        valid.params.json_as(RequestSpecIdentifiedDocument).id.should eq UUID.new("00000000-0000-0000-0000-000000000001")
        request = document_request(%({"id":"00000000-0000-0000-0000-00000000001"}))
        failure = expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(RequestSpecIdentifiedDocument) }
        failure.status_code.should eq 400
      end

      it "replaces a cached field with the same rejection on an impossible calendar day" do
        valid = document_request(%({"sent_at":"2026-02-28T00:00:00Z"}))
        valid.params.json_as(RequestSpecDatedDocument).sent_at.should eq Time.utc(2026, 2, 28)
        request = document_request(%({"sent_at":"2026-02-29T00:00:00Z"}))
        request.params["sent_at"]?.should eq "2026-02-29T00:00:00Z"
        failure = expect_raises(Amber::Exceptions::BadRequest) { request.params.json_as(RequestSpecDatedDocument) }
        failure.status_code.should eq 400
        failure.message.should eq "Invalid JSON request document."
        expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["sent_at"]? }.should be(failure)
        expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(RequestSpecDatedDocument) }.should be(failure)
        expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
      end

      it "leaves application argument errors outside the request rejection cache" do
        request = document_request(%({"id":1}))
        failure = expect_raises(ArgumentError) { request.params.json_as(ApplicationRejectedDocument) }
        failure.message.should eq "Application callback rejected this record"
        request.params["id"]?.should eq "1"
      end

      it "propagates the same words from a callback without caching them as a date failure" do
        request = document_request(%({"id":2}))
        failure = expect_raises(ArgumentError) { request.params.json_as(ApplicationRejectedDocument) }
        failure.message.should eq "Invalid time"
        request.params["id"]?.should eq "2"
      end

      it "retains invalid dates in nested, optional and renamed fields after field access" do
        valid = document_request(%({"optional":null,"delivered":"2026-02-28T00:00:00Z"}))
        valid.params.json_as(DatedEnvelope).renamed.should eq Time.utc(2026, 2, 28)
        invalid = "2026-02-29T00:00:00Z"
        [%({"nested":{"sent_at":"#{invalid}"}}), %({"optional":"#{invalid}"}), %({"delivered":"#{invalid}"})].each do |body|
          request = document_request(body)
          request.params["_json"]?.should eq body
          failure = expect_raises(Amber::Exceptions::BadRequest) { request.params.json_as(DatedEnvelope) }
          failure.status_code.should eq 400
          failure.message.should eq "Invalid JSON request document."
          expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["_json"]? }.should be(failure)
          expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(DatedEnvelope) }.should be(failure)
          expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
        end
      end

      it "propagates a time-format failure raised by an application callback" do
        body = %({"id":3})
        request = document_request(body)
        expected = expect_raises(Time::Format::Error, %(Invalid number at 0: ">>callback")) { Time.parse_rfc3339("callback") }
        failure = expect_raises(Time::Format::Error) { request.params.json_as(ApplicationRejectedDocument) }
        failure.message.should eq expected.message
        request.params["id"]?.should eq "3"
        request.read_document_body.should eq body
      end

      it "requires the end of input after a scalar value" do
        document_request("true").params["_json"]?.should eq "true"
        ["true false", "123 456", %("a" "b"), "null,{}"].each do |body|
          [false, true].each do |fields_first|
            request = document_request(body)
            failure = expect_raises(Amber::Exceptions::BadRequest) do
              if fields_first
                request.params["_json"]?
              else
                request.params.json_as(SubmittedDocument)
              end
            end
            failure.status_code.should eq 400
            failure.message.should eq "Invalid JSON request document."
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["_json"]? }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(SubmittedDocument) }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
          end
        end
      end

      it "remembers a missing or zero-byte document through either first reader" do
        [true, false].each do |fields_first|
          absent = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"})
          absent.body.should be_nil
          zero = document_request("")
          zero.body.should_not be_nil
          [absent, zero].each do |request|
            failure = expect_raises(Amber::Exceptions::BadRequest) do
              if fields_first
                request.params["ids"]?
              else
                request.params.json_as(SubmittedDocument)
              end
            end
            failure.status_code.should eq 400
            failure.message.should eq "The JSON request body is empty."
            expect_raises(Amber::Exceptions::BadRequest, "The JSON request body is empty.") { request.params["ids"]? }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "The JSON request body is empty.") { request.params.json_as(SubmittedDocument) }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "The JSON request body is empty.") { request.read_document_body }.should be(failure)
          end
        end
      end

      it "honors the 512-container field limit in both read orders (#1749)" do
        [true, false].each do |fields_first|
          [512_u16, 513_u16].each do |arrays|
            nested = "[" * arrays + "0" + "]" * arrays
            request = document_request(%({"ids":[1],"extra":#{nested}}))
            if arrays == 512_u16
              request.params["extra"]?.should eq nested if fields_first
              request.params.json_as(SubmittedDocument).ids.should eq [1_u8]
              request.params["extra"]?.should eq nested
            else
              failure = expect_raises(Amber::Exceptions::BadRequest) do
                if fields_first
                  request.params["extra"]?
                else
                  request.params.json_as(SubmittedDocument)
                end
              end
              failure.status_code.should eq 400
              failure.message.should eq "Invalid JSON request document."
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["extra"]? }.should be(failure)
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(SubmittedDocument) }.should be(failure)
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
            end
          end
        end
      end

      context "at the boundary: an array root holds 512 containers, itself counted (#1900)" do
        it "decodes the whole array root in both read orders" do
          [true, false].each do |fields_first|
            nested = "[" * 512_u16 + "0" + "]" * 512_u16
            request = document_request(nested)
            request.params["_json"]?.should eq nested if fields_first
            request.params.json_as(NestedListDocument).depth.should eq 512_u16
            request.params["_json"]?.should eq nested
          end
        end
      end

      context "just past the boundary: an array root holds 513 containers (#1900)" do
        it "refuses it with HTTP 400 and repeats the same failure in both read orders" do
          [true, false].each do |fields_first|
            nested = "[" * 513_u16 + "0" + "]" * 513_u16
            request = document_request(nested)
            failure = expect_raises(Amber::Exceptions::BadRequest) do
              if fields_first
                request.params["_json"]?
              else
                request.params.json_as(NestedListDocument)
              end
            end
            failure.status_code.should eq 400
            failure.message.should eq "Invalid JSON request document."
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["_json"]? }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(NestedListDocument) }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
          end
        end
      end

      it "preserves a multibyte nested string under RFC 8259 section 8.1" do
        request = document_request(%({"example_object":{"another_object":"café"}}))
        request.params.json_as(SubmittedDocument).example_object.another_object.should eq "café"
        request.params["example_object"]?.should eq %({"another_object":"café"})
      end

      it "remembers syntax, trailing input and malformed UTF-8 in either read order" do
        ["{", "{} {}", "{},{}", %({"example_object":{"another_object":"\xC3\x28"}})].each do |body|
          [true, false].each do |fields_first|
            request = document_request(body)
            failure = expect_raises(Amber::Exceptions::BadRequest) do
              if fields_first
                request.params["example_object"]?
              else
                request.params.json_as(SubmittedDocument)
              end
            end
            failure.status_code.should eq 400
            failure.message.should eq "Invalid JSON request document."
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["example_object"]? }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(SubmittedDocument) }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
          end
        end
      end

      it "recognizes the same JSON media type in both read orders (RFC 9110 section 8.3.1)" do
        ["Application/JSON", "application/json; charset=utf-8", "Application/JSON; charset=utf-8"].each do |media_type|
          body = %({"ids":[1]})
          fields_first = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, body)
          fields_first.params["ids"]?.should eq "[1]"
          fields_first.params.json_as(SubmittedDocument).ids.should eq [1_u8]
          typed_first = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, body)
          typed_first.params.json_as(SubmittedDocument).ids.should eq [1_u8]
          typed_first.params["ids"]?.should eq "[1]"
        end
      end

      it "leaves a valid body untouched for a missing or neighboring media type" do
        [HTTP::Headers.new, HTTP::Headers{"Content-Type" => "application/jsonx"}].each do |headers|
          [true, false].each do |fields_first|
            body = %({"ids":[1]})
            request = HTTP::Request.new("POST", "/", headers, body)
            request.params["ids"]?.should be_nil if fields_first
            failure = expect_raises(Amber::Exceptions::BadRequest) { request.params.json_as(SubmittedDocument) }
            failure.status_code.should eq 400
            failure.message.should eq "Expected an application/json request body."
            request.params["ids"]?.should be_nil
            request.read_document_body.should eq body
          end
        end
      end

      context "at the boundary: empty collections and the largest byte ID" do
        it "preserves a typed empty object and both ID limits" do
          document_request("{}").params.json_as(SubmittedDocument).ids.should eq [] of UInt8
          request = document_request(%({"ids":[0,255]}))
          request.params.json_as(SubmittedDocument).ids.should eq [0_u8, 255_u8]
          request.params["ids"].should eq "[0,255]"
        end
      end

      context "just past the boundary: missing or malformed documents" do
        it "refuses a zero-byte body and a missing media type with HTTP 400" do
          failure = expect_raises(Amber::Exceptions::BadRequest, "The JSON request body is empty.") do
            document_request("").params.json_as(SubmittedDocument)
          end
          failure.status_code.should eq 400
          missing = expect_raises(Amber::Exceptions::BadRequest, "Expected an application/json request body.") do
            HTTP::Request.new("POST", "/").params.json_as(SubmittedDocument)
          end
          missing.status_code.should eq 400
        end

        it "remembers a parse failure across later reads" do
          ["{", %({"ids":[-1]}), %({"ids":[256]}), %({"ids":"invalid"})].each do |body|
            request = document_request(body)
            failure = expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") do
              request.params.json_as(SubmittedDocument)
            end
            failure.status_code.should eq 400
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
            expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["ids"]? }.should be(failure)
          end
        end

        it "refuses two JSON values in one body" do
          failure = expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") do
            document_request("{} {}").params.json_as(SubmittedDocument)
          end
          failure.message.should eq "Invalid JSON request document."
          failure.status_code.should eq 400
        end
      end
    end
  end

  describe HTTP::Request do
    describe "#enforce_form_body_limit" do
      it "routes the eleven-byte override as PUT" do
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, "_method=PUT")
        request.method.should eq "PUT"
      end

      context "at the boundary: a form override at the body limit" do
        it "routes an empty body as POST and an exact 2000-byte form as PUT" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_form_body_bytes = 2_000
          headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
          HTTP::Request.new("POST", "/", headers, "").method.should eq "POST"
          body = "_method=PUT&x=" + "a" * 1_986_u16
          body.bytesize.should eq 2_000
          request = HTTP::Request.new("POST", "/", headers, body)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          request.method.should eq "PUT"
          request.enforce_form_body_limit
        end
      end

      context "just past the boundary: a form exceeds the body limit by one byte" do
        it "skips the override and reports HTTP 400" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_form_body_bytes = 2_000
          body = "_method=PUT&x=" + "a" * 1_987_u16
          body.bytesize.should eq 2_001
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, body)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          request.method.should eq "POST"
          failure = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { request.enforce_form_body_limit }
          failure.status_code.should eq 400
          failure.message.should eq "Request parameters exceed the max_form_body_bytes limit of 2000."
        end
      end
    end

    headers = HTTP::Headers.new

    describe "#read_document_body" do
      it "can return a document after string field access" do
        request = document_request(%({"ids":[1]}))
        request.params["ids"].should eq "[1]"
        request.read_document_body.should eq %({"ids":[1]})
      end

      context "at the boundary: two readers share one document (RFC 8259 sections 4 and 5)" do
        it "preserves the JSON document after reading a string field" do
          body = %({"ids":[1,2,3],"example_object":{"another_object":"test"}})
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
          request.params["ids"].should eq "[1,2,3]"
          request.read_document_body.should eq body
          request.read_document_body.should eq body
        end

        it "preserves a string field after reading the JSON document" do
          body = %({"ids":[1,2,3]})
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
          request.read_document_body.should eq body
          request.params["ids"]?.should eq "[1,2,3]"
        end
      end

      context "at the boundary: the body uses the whole document budget" do
        it "allows exactly sixteen bytes in the typed, raw and string field readers" do
          body = %({"ids":[1,2,3]} )
          body.bytesize.should eq 16
          request = limited_document_request(body)
          request.params.json_as(SubmittedDocument).ids.should eq [1_u8, 2_u8, 3_u8]
          request.read_document_body.should eq body
          request.params["ids"]?.should eq "[1,2,3]"
        end
      end

      context "just past the boundary: the document exceeds its byte limit" do
        it "returns HTTP 400 and repeats the same limit rejection" do
          body = %({"ids":[1,2,3]}  )
          body.bytesize.should eq 17
          request = limited_document_request(body)
          message = "Request parameters exceed the max_document_body_bytes limit of 16."
          failure = expect_raises(Amber::Exceptions::ParameterLimitExceeded, message) do
            request.params.json_as(SubmittedDocument)
          end
          failure.status_code.should eq 400
          failure.message.should eq message
          expect_raises(Amber::Exceptions::ParameterLimitExceeded, message) { request.read_document_body }.should be(failure)
          expect_raises(Amber::Exceptions::ParameterLimitExceeded, message) { request.params["ids"]? }.should be(failure)
        end
      end
    end

    describe "#https?" do
      it "is true when a trusted proxy sends X-Forwarded-Proto: https" do
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"X-Forwarded-Proto" => "https"})
        request.remote_address = Socket::IPAddress.new("127.0.0.1", 54_321)
        request.https?.should be_true
      end

      it "is false when an untrusted peer sends X-Forwarded-Proto: https" do
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"X-Forwarded-Proto" => "https"})
        request.remote_address = Socket::IPAddress.new("203.0.113.9", 54_321)
        request.https?.should be_false
      end

      it "is false without a forwarding header, and for HTTPS: on from any peer" do
        HTTP::Request.new("GET", "/").https?.should be_false
        HTTP::Request.new("GET", "/", HTTP::Headers{"HTTPS" => "off"}).https?.should be_false
      end

      it "is true for every request when Amber terminates TLS itself" do
        settings = Amber.settings
        original_key_file = settings.ssl_key_file
        original_cert_file = settings.ssl_cert_file
        begin
          settings.ssl_key_file = "config/ssl/server.key"
          settings.ssl_cert_file = "config/ssl/server.crt"
          HTTP::Request.new("GET", "/").https?.should be_true
        ensure
          settings.ssl_key_file = original_key_file
          settings.ssl_cert_file = original_cert_file
        end
      end
    end

    describe "#params" do
      context "when parsing query string" do
        it "returns array of values for same param key" do
          request = HTTP::Request.new("GET", "/?test=test&test=test2")
          request.params["test"].should eq "test"
          request.params.fetch_all("test").size.should eq 2
          request.params.fetch_all("test").should eq %w[test test2]
        end
      end

      context "when parsing request body" do
        context "when content-type is form url urlencoded" do
          it "returns params" do
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            body = "name=John Doe"
            request = HTTP::Request.new("POST", "/", headers, body)
            request.params["name"].should eq "John Doe"
          end

          it "parses body params with charset" do
            headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
            body = Bytes[104, 101, 108, 108, 111, 61, 119, 111, 114, 108, 100]
            request = HTTP::Request.new("POST", "/", headers, body)
            request.params["hello"].should eq "world"
          end
        end

        context "when parsing multipart" do
          it "parses files from multipart forms" do
            headers["Content-Type"] = "multipart/form-data; boundary=fhhRFLCazlkA0dX"
            multipart_content = ::File.read(::File.expand_path("spec/support/sample/multipart.txt"))
            multipart_body = multipart_content.gsub("\n", "\r\n")
            request = HTTP::Request.new("POST", "/?test=example", headers, multipart_body)

            request.params.files["picture"].filename.should eq "index.html"
            request.params["title"].should eq "title field"
            request.params["_csrf"].should eq "PcCFp4oKJ1g-hZ-P7-phg0alC51pz7Pl12r0ZOncgxI"
          end
        end

        context "when parsing JSON body" do
          context "at the boundary: case-insensitive media types (RFC 9110 section 8.3.1)" do
            it "parses either spelling, including parameters" do
              ["Application/JSON", "Application/JSON; charset=utf-8"].each do |media_type|
                request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, %({"code":"abc"}))
                request.params["code"]?.should eq "abc"
              end
            end
          end

          context "just past the boundary: a different subtype" do
            it "leaves application/jsonx unparsed" do
              request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/jsonx"}, %({"code":"abc"}))
              request.params["code"]?.should be_nil
            end
          end

          it "parses json hash" do
            headers["Content-Type"] = "application/json"
            body = %({ "test": "test", "address": { "city": "New York" }})
            request = HTTP::Request.new("POST", "/", headers, body)

            request.params["test"].should eq "test"
            request.params.json("address", RequestSpecAddress).city.should eq "New York"
          end

          it "parses json array" do
            headers["Content-Type"] = "application/json"
            body = %(["test", "test2"])
            request = HTTP::Request.new("POST", "/", headers, body)
            request.params.json("_json", Array(String)).should eq %w[test test2]
          end
        end

        context "when parsing route params" do
          it "parses params from route" do
            handler = ->(_context : HTTP::Server::Context) { }
            route = Route.new("GET", "/fake/action/:id/:name", handler, :action, :web, Scope.new, "FakeController")
            Amber::Server.router.add(route)
            request = HTTP::Request.new("GET", "/fake/action/123/john")
            request.params["id"].should eq "123"
            request.params["name"].should eq "john"
          end
        end
      end
    end

    describe "#method" do
      %w[PUT PATCH DELETE].each do |method|
        it "overrides form POST method to PUT, PATCH, DELETE" do
          headers[HTTP::Request::OVERRIDE_HEADER] = method
          request = HTTP::Request.new("POST", "/?test=test", headers)
          request.method.should eq method
        end

        it "takes form post over header override" do
          headers[HTTP::Request::OVERRIDE_HEADER] = "PUT"
          headers["content-type"] = "application/x-www-form-urlencoded"
          request = HTTP::Request.new("POST", "/?test=test", headers, "_method=PATCH")
          request.method.should eq "PATCH"
        end

        it "keeps ordinary JSON posts as POST" do
          headers = HTTP::Headers{"Content-Type" => "application/json"}
          request = HTTP::Request.new("POST", "/api/orders?include=items", headers, %({"quantity":2}))
          request.method.should eq "POST"
          request.method.should eq "POST"
        end

        it "uses a method override header for JSON posts" do
          headers = HTTP::Headers{
            "Content-Type"                 => "application/json",
            HTTP::Request::OVERRIDE_HEADER => "patch",
          }
          request = HTTP::Request.new("POST", "/api/orders", headers, %({"quantity":2}))
          request.method.should eq "PATCH"
        end

        it "recognizes percent-encoded query override keys" do
          request = HTTP::Request.new("POST", "/api/orders?%5Fmethod=delete")
          request.method.should eq "DELETE"
        end
      end

      it "overrides form request method only by upper case value" do
        headers["content-type"] = "application/x-www-form-urlencoded"
        request = HTTP::Request.new("POST", "/?test=test", headers, "_method=put")
        request.method.should eq "PUT"
      end
    end

    %w[PUT PATCH DELETE].each do |method|
      it "overrides form POST method to PUT, PATCH, DELETE" do
        headers["content-type"] = "application/x-www-form-urlencoded"
        request = HTTP::Request.new("POST", "/?test=test", headers, "_method=#{method}")
        request.method.should eq method
      end

      it "does not override other than PUT, PATCH, DELETE" do
        headers["content-type"] = "application/x-www-form-urlencoded"
        request = HTTP::Request.new("HEAD", "/?test=test", headers, "_method=#{method}")
        request.method.should eq "HEAD"
      end
    end

    # Regression for absolute-URI resource safety (amberframework/amber#1378 by @renich).
    # When the request resource is an absolute URI (e.g. a proxy request), port() and url()
    # must parse from the resource URI rather than falling back to Crystal's origin-form uri.
    describe "#port and #url with absolute-URI resource" do
      it "extracts port from an http absolute-URI resource" do
        request = HTTP::Request.new("GET", "http://example.com:8080/some/path")
        request.port.should eq 8080
      end

      it "extracts port from an https absolute-URI resource" do
        request = HTTP::Request.new("GET", "https://example.com:9443/api/v1")
        request.port.should eq 9443
      end

      it "returns nil port when no port is specified in absolute-URI resource" do
        request = HTTP::Request.new("GET", "http://example.com/path")
        request.port.should be_nil
      end

      it "returns a url reflecting the absolute-URI resource" do
        request = HTTP::Request.new("GET", "http://example.com:8080/some/path?foo=bar")
        request.url.should eq "http://example.com:8080/some/path?foo=bar"
      end

      it "leaves origin-form resources unchanged for port" do
        origin_request = HTTP::Request.new("GET", "/path?foo=bar")
        # No host header → port should be nil for a plain origin-form request
        origin_request.port.should be_nil
      end
    end

    describe "#port from the Host header" do
      it "reads the port after the host name" do
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:8080"}).port.should eq 8080
      end

      it "reads the port after a bracketed IPv6 literal" do
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "[::1]:3000"}).port.should eq 3000
      end

      it "finds no port in a bare IPv6 literal or a host without one" do
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "[::1]"}).port.should be_nil
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "::1"}).port.should be_nil
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com"}).port.should be_nil
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:"}).port.should be_nil
      end

      it "finds no port in non-digit or out-of-range text" do
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:80a"}).port.should be_nil
        HTTP::Request.new("GET", "/", HTTP::Headers{"Host" => "example.com:99999999999"}).port.should be_nil
      end
    end
  end
end

describe HTTP::Request do
  describe "#keeping_constraint_check" do
    handler = ->(_context : HTTP::Server::Context) { }

    it "returns the block's value" do
      HTTP::Request.new("GET", "/").keeping_constraint_check { 42 }.should eq 42
    end

    context "at the boundary: a check recorded before the block, or none" do
      it "restores an accepted check recorded before the block" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/kept", handler))
        request = HTTP::Request.new("GET", "/kept")
        kept_match = router.match("GET", "/kept")
        other_match = router.match("GET", "/kept")
        request.request_constraint_accepted!(kept_match)

        request.keeping_constraint_check { request.request_constraint_rejected!(other_match) }

        request.request_constraint_accepted?(kept_match).should be_true
        request.request_constraint_rejected?(other_match).should be_false
      end

      it "leaves no check when none was recorded before the block" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/kept", handler))
        request = HTTP::Request.new("GET", "/kept")
        other_match = router.match("GET", "/kept")

        request.keeping_constraint_check { request.request_constraint_accepted!(other_match) }

        request.request_constraint_accepted?(other_match).should be_false
      end
    end

    context "just past the boundary: the block raises" do
      it "restores the check when the block raises" do
        router = Amber::Router::Router.new
        router.add(Amber::Route.new("GET", "/kept", handler))
        request = HTTP::Request.new("GET", "/kept")
        other_match = router.match("GET", "/kept")

        expect_raises(ArgumentError, "raised inside the block") do
          request.keeping_constraint_check do
            request.request_constraint_accepted!(other_match)
            raise ArgumentError.new("raised inside the block")
          end
        end

        request.request_constraint_accepted?(other_match).should be_false
      end
    end
  end
end

private struct DatedBatch
  include JSON::Serializable
  getter list_of_times : Array(Time)
  getter list_of_events : Array(DatedEnvelope)
end

private struct DatedDelivery
  include JSON::Serializable
  getter delivered_at : Hash(String, Time)
end

private struct CallbackEnvelope
  include JSON::Serializable
  getter child : ApplicationRejectedDocument
  getter later : Time
end

module Amber::Router
  describe Params do
    describe "#json_as" do
      context "at the boundary: empty and populated arrays of typed dates" do
        it "reads both timestamp arrays and arrays of private objects in either order" do
          [false, true].each do |fields_first|
            empty = document_request(%({"list_of_times":[],"list_of_events":[]}))
            empty.params["list_of_times"]?.should eq "[]" if fields_first
            batch = empty.params.json_as(DatedBatch)
            batch.list_of_times.should be_empty
            batch.list_of_events.should be_empty
            empty.params["list_of_events"]?.should eq "[]"

            body = %({"list_of_times":["2024-02-29T00:00:00Z"],"list_of_events":[{"delivered":"2024-03-01T00:00:00Z"}]})
            request = document_request(body)
            request.params["_json"]?.should eq body if fields_first
            batch = request.params.json_as(DatedBatch)
            batch.list_of_times.should eq [Time.utc(2024, 2, 29)]
            batch.list_of_events.first.renamed.should eq Time.utc(2024, 3, 1)
            request.params["_json"]?.should eq body
            request.read_document_body.should eq body
          end
        end
      end

      context "just past the boundary: an invalid date after a valid array element" do
        [
          %({"list_of_times":["2024-02-29T00:00:00Z","2024-02-30T00:00:00Z"],"list_of_events":[]}),
          %({"list_of_times":[],"list_of_events":[{"delivered":"2024-02-29T00:00:00Z"},{"delivered":"yesterday"}]}),
        ].each do |body|
          it "remembers the exact HTTP 400 in either order for #{body}" do
            [false, true].each do |fields_first|
              request = document_request(body)
              request.params["_json"]?.should eq body if fields_first
              failure = expect_raises(Amber::Exceptions::BadRequest) { request.params.json_as(DatedBatch) }
              failure.status_code.should eq 400
              failure.message.should eq "Invalid JSON request document."
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["_json"]? }.should be(failure)
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(DatedBatch) }.should be(failure)
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
            end
          end
        end
      end

      context "at the boundary: empty and populated timestamp dictionaries" do
        it "reads leap day and the next day in either request reading order" do
          [false, true].each do |fields_first|
            empty = document_request(%({"delivered_at":{}}))
            empty.params["delivered_at"]?.should eq "{}" if fields_first
            empty.params.json_as(DatedDelivery).delivered_at.should be_empty

            body = %({"delivered_at":{"first":"2024-02-29T00:00:00Z","second":"2024-03-01T00:00:00Z"}})
            request = document_request(body)
            request.params["_json"]?.should eq body if fields_first
            delivery = request.params.json_as(DatedDelivery)
            delivery.delivered_at["first"].should eq Time.utc(2024, 2, 29)
            delivery.delivered_at["second"].should eq Time.utc(2024, 3, 1)
            request.params["_json"]?.should eq body
            request.read_document_body.should eq body
          end
        end
      end

      context "just past the boundary: an invalid dictionary timestamp after a valid value" do
        ["2024-02-30T00:00:00Z", "yesterday"].each do |timestamp|
          it "remembers the same HTTP 400 for #{timestamp} in both reading orders" do
            body = %({"delivered_at":{"first":"2024-02-29T00:00:00Z","second":"#{timestamp}"}})
            [false, true].each do |fields_first|
              request = document_request(body)
              request.params["_json"]?.should eq body if fields_first
              failure = expect_raises(Amber::Exceptions::BadRequest) { request.params.json_as(DatedDelivery) }
              failure.status_code.should eq 400
              failure.message.should eq "Invalid JSON request document."
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["_json"]? }.should be(failure)
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(DatedDelivery) }.should be(failure)
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
            end
          end
        end
      end

      it "propagates a nested callback argument error before a later invalid timestamp" do
        body = %({"child":{"id":2},"later":"2026-02-29T00:00:00Z"})
        [false, true].each do |fields_first|
          request = document_request(body)
          request.params["_json"]?.should eq body if fields_first
          failure = expect_raises(ArgumentError) { request.params.json_as(CallbackEnvelope) }
          failure.message.should eq "Invalid time"
          request.read_document_body.should eq body
          request.params["later"]?.should eq "2026-02-29T00:00:00Z"
        end
      end

      it "propagates a nested callback format error before a later invalid timestamp" do
        body = %({"child":{"id":3},"later":"yesterday"})
        expected = expect_raises(Time::Format::Error, %(Invalid number at 0: ">>callback")) { Time.parse_rfc3339("callback") }
        [false, true].each do |fields_first|
          request = document_request(body)
          request.params["_json"]?.should eq body if fields_first
          failure = expect_raises(Time::Format::Error) { request.params.json_as(CallbackEnvelope) }
          failure.message.should eq expected.message
          request.read_document_body.should eq body
          request.params["later"]?.should eq "yesterday"
        end
      end
    end

    describe "#[]?" do
      it "keeps the original spelling of a JSON string" do
        document_request(%("hello")).params["_json"]?.should eq %("hello")
      end

      context "at the boundary: one-byte and two-byte JSON documents (RFC 8259 section 3)" do
        it "preserves the original spelling of scalars and arrays while an empty object has no fields" do
          ["0", "42", %(""), "[]"].each do |body|
            request = document_request(body)
            request.params["_json"]?.should eq body
            request.read_document_body.should eq body
          end
          document_request("{}").params["_json"]?.should be_nil
        end
      end

      context "just past the boundary: a second scalar after one digit" do
        it "retains the HTTP 400 for the trailing value" do
          request = document_request("0 0")
          failure = expect_raises(Amber::Exceptions::BadRequest) { request.params["_json"]? }
          failure.status_code.should eq 400
          failure.message.should eq "Invalid JSON request document."
          expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
        end
      end
    end
  end
end

private struct RoutedDeliveryTimes
  include JSON::Serializable
  @[JSON::Field(root: "value")]
  getter delivered : Time
  getter window : Tuple(Time, Time)
end

private struct CallbackReadsOtherDocument
  include JSON::Serializable
  getter id : UInt8

  def after_initialize : Nil
    RequestSpecDatedDocument.from_json(%({"sent_at":false})) if id == 1_u8
    raise JSON::ParseException.new("Callback parse failure", 1, 1) if id == 2_u8
  end
end

module Amber::Router
  describe Params do
    describe "#json_as" do
      it "keeps a rooted leap day and the two members of a timestamp tuple" do
        body = %({"delivered":{"value":"2024-02-29T00:00:00Z"},"window":["2024-02-28T00:00:00Z","2024-03-01T00:00:00Z"]})
        [false, true].each do |fields_first|
          request = document_request(body)
          request.params["_json"]?.should eq body if fields_first
          delivery = request.params.json_as(RoutedDeliveryTimes)
          delivery.delivered.should eq Time.utc(2024, 2, 29)
          delivery.window.should eq({Time.utc(2024, 2, 28), Time.utc(2024, 3, 1)})
          request.params["_json"]?.should eq body
          request.read_document_body.should eq body
        end
      end

      context "at the boundary: successful input followed by a callback parsing error" do
        it "preserves a different decoder's error and the submitted fields" do
          body = %({"id":1})
          original = expect_raises(::JSON::SerializableError, "Expected String but was Bool at line 1, column 17\n  parsing RequestSpecDatedDocument#sent_at at line 1, column 2") do
            RequestSpecDatedDocument.from_json(%({"sent_at":false}))
          end
          [false, true].each do |fields_first|
            request = document_request(body)
            request.params["id"]?.should eq "1" if fields_first
            failure = expect_raises(::JSON::SerializableError) do
              request.params.json_as(CallbackReadsOtherDocument)
            end
            failure.klass.should eq original.klass
            failure.message.should eq original.message
            request.params["id"]?.should eq "1"
            request.read_document_body.should eq body
          end
        end

        it "leaves a callback's plain parsing exception intact" do
          body = %({"id":2})
          [false, true].each do |fields_first|
            request = document_request(body)
            request.params["id"]?.should eq "2" if fields_first
            failure = expect_raises(::JSON::ParseException) do
              request.params.json_as(CallbackReadsOtherDocument)
            end
            failure.message.should eq ::JSON::ParseException.new("Callback parse failure", 1, 1).message
            request.params["id"]?.should eq "2"
            request.read_document_body.should eq body
          end
        end
      end

      context "just past the boundary: invalid request values remain rejected" do
        [
          %({"delivered":{"value":"2026-02-29T00:00:00Z"},"window":["2024-02-28T00:00:00Z","2024-03-01T00:00:00Z"]}),
          %({"delivered":{"value":"2024-02-29T00:00:00Z"},"window":["2024-02-28T00:00:00Z","2024-02-30T00:00:00Z"]}),
          %({"delivered":{"value":"2024-02-29T00:00:00Z"},"window":["2024-02-28T00:00:00Z","yesterday"]}),
          %({"window":["2024-02-28T00:00:00Z","2024-03-01T00:00:00Z"]}),
        ].each do |body|
          it "remembers the failed timestamp read for #{body}" do
            [false, true].each do |fields_first|
              request = document_request(body)
              request.params["_json"]?.should eq body if fields_first
              failure = expect_raises(Amber::Exceptions::BadRequest) { request.params.json_as(RoutedDeliveryTimes) }
              failure.status_code.should eq 400
              failure.message.should eq "Invalid JSON request document."
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["_json"]? }.should be(failure)
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params.json_as(RoutedDeliveryTimes) }.should be(failure)
              expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.read_document_body }.should be(failure)
            end
          end
        end
      end
    end
  end
end

describe "the schema reader on an array root (RFC 8259 section 9)" do
  context "at the boundary: 512 nested arrays, the root counted" do
    it "reads the whole array as the field data" do
      nested = "[" * 512_u16 + "7" + "]" * 512_u16
      value = Amber::Schema::Parser::JSONParser.parse_request(document_request(nested))["data"]
      512_u16.times { value = value[0] }
      value.as_i.should eq 7
    end
  end

  context "just past the boundary: 513 nested arrays" do
    it "refuses the body with HTTP 400 on every read, and a fresh request is read" do
      request = document_request("[" * 513_u16 + "7" + "]" * 513_u16)
      failure = expect_raises(Amber::Schema::RequestParseError, "Invalid JSON request body") do
        Amber::Schema::Parser::JSONParser.parse_request(request)
      end
      failure.message.should eq "Invalid JSON request body"
      failure.http_status.should eq 400
      failure.code.should eq "invalid_request_body"
      expect_raises(Amber::Schema::RequestParseError, "Invalid JSON request body") { request.params["_json"]? }.should be(failure)

      Amber::Schema::Parser::JSONParser.parse_request(document_request("[7]"))["data"][0].as_i.should eq 7
      document_request("[7]").params["_json"]?.should eq "[7]"
    end
  end
end

describe "the media type around one JSON document (RFC 9110 section 8.3.1)" do
  body = %({"ids":[1]})

  [" application/json", "application/json ", "\tApplication/JSON\t", " Application/Json ; charset=utf-8 "].each do |media_type|
    it "reads the document for #{media_type.inspect} in both read orders" do
      [true, false].each do |fields_first|
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, body)
        request.params["ids"]?.should eq "[1]" if fields_first
        request.params.json_as(SubmittedDocument).ids.should eq [1_u8]
        request.params["ids"]?.should eq "[1]"
      end
    end
  end

  it "leaves the document untouched for application/ld+json in both read orders" do
    [true, false].each do |fields_first|
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/ld+json"}, body)
      request.params["ids"]?.should be_nil if fields_first
      failure = expect_raises(Amber::Exceptions::BadRequest, "Expected an application/json request body.") do
        request.params.json_as(SubmittedDocument)
      end
      failure.message.should eq "Expected an application/json request body."
      failure.status_code.should eq 400
      request.params["ids"]?.should be_nil
      request.read_document_body.should eq body
    end
  end
end
