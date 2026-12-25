require "../../spec_helper"

class PatternEngineFieldSchema < Amber::Schema::Definition
  field :code, String, pattern: "^A+$"
end

class PatternEngineMacroSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :code, String
  validates_pattern :code, "^A+$"
  field :sku, String
  validates_format :sku, "^B+$"
end

class PatternEngineHeaderController < Amber::Controller::Base
  schema :declared_pattern do
    from_header do
      field :trace, String, pattern: "^[a-z]+$"
    end
  end

  schema :custom_format do
    from_header do
      field :trace, String, format: "^[a-z]+$"
    end
  end

  schema :email_format do
    from_header do
      field :trace, String, format: "email"
    end
  end

  schema :closed_form do
    content_type "multipart/form-data"
    additional_properties false
    field :code, String
  end
end

# The errors one request to *action* with *trace* as its header is answered with.
private struct PatternEngineSpecAnswer
  include JSON::Serializable

  getter errors : Array(PatternEngineSpecError)
end

private struct PatternEngineSpecError
  include JSON::Serializable

  getter field : String
  getter message : String
  getter code : String
  getter details : Hash(String, String)?
end

private def answer_to_a_trace(action : Symbol, trace : String) : {Int32, String}
  answer_to(action, HTTP::Request.new("GET", "/", HTTP::Headers{"trace" => trace}))
end

private def answer_to(action : Symbol, request : HTTP::Request) : {Int32, String}
  output = IO::Memory.new
  response = HTTP::Server::Response.new(output)
  PatternEngineHeaderController.new(HTTP::Server::Context.new(request, response)).run_schema_validation(action)
  response.close
  {response.status_code, output.to_s.split("\r\n\r\n", 2).last}
end

private def errors_of(validator : Amber::Schema::Validator::Base, value : String) : Array(Amber::Schema::Error)
  data = {"code" => JSON::Any.new(value)}
  result = Amber::Schema::LegacyResult.success(data)
  validator.validate(Amber::Schema::Validator::Context.new(data, result, PatternEngineMacroSchema.new(data)))
  result.errors
end

describe Amber::Schema::PatternEngine do
  it "runs a pattern declared on a field" do
    Amber::Schema::PatternEngine.matches?("^A+$", "AAA").should be_true
    Amber::Schema::PatternEngine.matches?("^A+$", "AB").should be_false
  end

  it "runs patterns declared with validates_pattern and validates_format" do
    valid_schema = PatternEngineMacroSchema.new(JSON.parse(%({"code":"AAA","sku":"BB"})).as_h)
    valid_schema.validate.success?.should be_true

    invalid_schema = PatternEngineMacroSchema.new(JSON.parse(%({"code":"x","sku":"y"})).as_h)
    invalid_schema.validate.success?.should be_false
  end

  context "at the boundary: text of valid UTF-8" do
    it "gives the longest character of each length to the pattern" do
      Amber::Schema::PatternEngine.matches?("^.$", "\u{7F}").should be_true
      Amber::Schema::PatternEngine.matches?("^.$", "\u{7FF}").should be_true
      Amber::Schema::PatternEngine.matches?("^.$", "\u{FFFF}").should be_true
      Amber::Schema::PatternEngine.matches?("^.$", "\u{10FFFF}").should be_true
      Amber::Schema::PatternEngine.matches?("^$", "").should be_true
    end
  end

  context "just past the boundary: text that is not valid UTF-8" do
    # `FF` is in no UTF-8 text, `C3` starts a character that does not follow,
    # and `F4 90 80 80` would be U+110000, one past the last code point.
    list_of_invalid_texts = [Bytes[0x61, 0xFF], Bytes[0x61, 0xC3], Bytes[0xF4, 0x90, 0x80, 0x80]].map { |bytes| String.new(bytes) }

    it "matches no pattern, not even one that accepts everything" do
      list_of_invalid_texts.each do |text|
        Amber::Schema::PatternEngine.matches?("", text).should be_false
        Amber::Schema::PatternEngine.matches?(/a/, text).should be_false
      end
    end

    {% if Regex.has_constant?("PCRE2") %}
      it "leaves the text to a Regex that reads invalid UTF-8" do
        # Mica refuses this option when the Regex is built, so only PCRE2 gets here.
        pattern = Regex.new("^a", Regex::CompileOptions::MATCH_INVALID_UTF)
        Amber::Schema::PatternEngine.matches?(pattern, list_of_invalid_texts[0]).should be_true
        Amber::Schema::PatternEngine.matches?(pattern, list_of_invalid_texts[2]).should be_false
      end
    {% end %}

    {declared_pattern: "pattern ^[a-z]+$", custom_format: "^[a-z]+$", email_format: "email"}.each do |action, expected|
      it "answers a header with 422 in valid UTF-8 for #{action}, as for any other invalid field" do
        {"ABC" => "ABC", String.new(Bytes[0x61, 0xFF]) => "a\u{FFFD}"}.each do |sent, shown|
          status, body = answer_to_a_trace(action, sent)
          status.should eq 422
          body.valid_encoding?.should be_true
          errors = PatternEngineSpecAnswer.from_json(body).errors
          errors.size.should eq 1
          errors[0].field.should eq "trace"
          errors[0].message.should eq "Field 'trace' has invalid format. Expected #{expected}"
          errors[0].code.should eq "invalid_format"
          errors[0].details.should eq({"format" => expected, "value" => shown})
        end
      end
    end

    it "names an undeclared multipart field in valid UTF-8" do
      {"abc" => "abc", String.new(Bytes[0x61, 0xFF]) => "a\u{FFFD}"}.each do |sent, shown|
        form = {"code" => "A", sent => "x"}.join { |name, value| %(--part\r\nContent-Disposition: form-data; name="#{name}"\r\n\r\n#{value}\r\n) }
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=part"}, "#{form}--part--\r\n")

        status, body = answer_to(:closed_form, request)
        status.should eq 422
        body.valid_encoding?.should be_true
        errors = PatternEngineSpecAnswer.from_json(body).errors
        errors.size.should eq 1
        errors[0].field.should eq shown
        errors[0].message.should eq "Field '#{shown}' is not declared by this schema"
        errors[0].code.should eq "unexpected_field"
      end
    end

    it "fails filename_pattern: with the readable part of the name" do
      file = JSON::Any.new({"filename" => JSON::Any.new(String.new(Bytes[0x61, 0xFF]))})
      errors = Amber::Schema::Parser::FileUploadValidator.validate_file("file", file, {"filename_pattern" => JSON::Any.new("^[a-z]+$")})
      errors.map(&.code).should eq ["invalid_filename_pattern"]
      errors.map(&.message).should eq ["Filename 'a\u{FFFD}' does not match required pattern: ^[a-z]+$"]
    end

    it "fails a validator built from a Regex" do
      text = String.new(Bytes[0x61, 0xFF])
      by_pattern = errors_of(Amber::Schema::Validator::Pattern.new("code", /^a/), text)
      by_pattern.map(&.message).should eq ["Field 'code' does not match required pattern"]
      by_format = errors_of(Amber::Schema::Validator::Format.new("code", :custom, /^a/), text)
      by_format.map(&.message).should eq ["Field 'code' has invalid format. Expected custom"]
    end
  end
end
