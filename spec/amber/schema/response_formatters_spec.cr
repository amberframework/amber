require "../../spec_helper"

describe Amber::Schema::ResponseBuilder do
  describe "#http_status" do
    it "returns 200 for success, 206 for partial success, and 422 for schema validation errors" do
      Amber::Schema::ResponseBuilder.success.http_status.should eq(200)
      Amber::Schema::ResponseBuilder.new(Amber::Schema::ResponseBuilder::Status::PartialSuccess).http_status.should eq(206)

      result = Amber::Schema::LegacyResult.new(false)
      result.add_error(Amber::Schema::RequiredFieldError.new("name"))
      Amber::Schema::ResponseBuilder.from_result(result).http_status.should eq(422)

      nested_result = Amber::Schema::LegacyResult.new(false)
      nested_result.add_error(Amber::Schema::Error.new("address.city", "Field 'city' is required", "required_field_missing"))
      Amber::Schema::ResponseBuilder.from_result(nested_result).http_status.should eq(422)
    end

    context "at the boundary: generic error response with no field validation error" do
      it "returns 400 for generic errors and empty error builders" do
        Amber::Schema::ResponseBuilder.error("Bad input", "bad_request").http_status.should eq(400)
        Amber::Schema::ResponseBuilder.new(Amber::Schema::ResponseBuilder::Status::Error).http_status.should eq(400)
      end
    end

    context "just past the boundary: request parse errors are not treated as 422 validation errors" do
      it "returns 400 for RequestParseError" do
        parse_result = Amber::Schema::LegacyResult.new(false)
        parse_result.add_error(Amber::Schema::RequestParseError.new("Invalid JSON"))
        Amber::Schema::ResponseBuilder.from_result(parse_result).http_status.should eq(400)
        Amber::Schema::ResponseBuilder.from_result(parse_result).http_status.should_not eq(422)
      end

      it "returns 415 for UnsupportedMediaTypeError" do
        media_type_result = Amber::Schema::LegacyResult.new(false)
        media_type_result.add_error(Amber::Schema::UnsupportedMediaTypeError.new("text/csv"))
        Amber::Schema::ResponseBuilder.from_result(media_type_result).http_status.should eq(415)
      end
    end
  end
end

describe Amber::Schema::ResponseFormatters::JSONResponse do
  describe "#format_result" do
    it "formats a successful LegacyResult into JSON" do
      result = Amber::Schema::LegacyResult.success({"name" => JSON::Any.new("Ada")})
      body = JSON.parse(Amber::Schema::ResponseFormatters::JSONResponse.new.format_result(result))

      body["success"].as_bool.should be_true
      body["data"]["name"].as_s.should eq("Ada")
    end

    context "at the boundary: empty successful LegacyResult with Simple and JSONAPI structures" do
      it "formats without data in both Simple and JSONAPI envelopes" do
        result = Amber::Schema::LegacyResult.new(true)
        simple = JSON.parse(Amber::Schema::ResponseFormatters::JSONResponse.new(structure: Amber::Schema::ResponseFormatters::JSONResponse::Structure::Simple).format_result(result))
        simple.as_h.should be_empty

        jsonapi = JSON.parse(Amber::Schema::ResponseFormatters::JSONResponse.new(structure: Amber::Schema::ResponseFormatters::JSONResponse::Structure::JSONAPI).format_result(result))
        jsonapi["jsonapi"]["version"].as_s.should eq("1.0")
      end
    end

    context "just past the boundary: failed LegacyResult with validation errors" do
      it "marks success false and includes serialized errors" do
        result = Amber::Schema::LegacyResult.failure([Amber::Schema::RequiredFieldError.new("email")] of Amber::Schema::Error)
        body = JSON.parse(Amber::Schema::ResponseFormatters::JSONResponse.new.format_result(result))

        body["success"].as_bool.should be_false
        body["errors"].as_a.size.should eq(1)
        body["errors"].as_a.first["field"].as_s.should eq("email")
      end
    end
  end
end

describe Amber::Schema::ResponseFormatters::ErrorFormatter do
  describe ".summarize" do
    it "returns the message for a single error and a plural count for multiple errors" do
      single = [Amber::Schema::RequiredFieldError.new("name")] of Amber::Schema::Error
      Amber::Schema::ResponseFormatters::ErrorFormatter.summarize(single).should eq("Field 'name' is required")

      multiple = [
        Amber::Schema::RequiredFieldError.new("name"),
        Amber::Schema::RequiredFieldError.new("email"),
      ] of Amber::Schema::Error
      Amber::Schema::ResponseFormatters::ErrorFormatter.summarize(multiple).should eq("2 validation errors in 2 fields")
    end

    context "at the boundary: empty error list" do
      it "returns No errors" do
        Amber::Schema::ResponseFormatters::ErrorFormatter.summarize([] of Amber::Schema::Error).should eq("No errors")
      end
    end

    context "just past the boundary: multiple errors on the same field" do
      it "counts unique fields without duplicating field totals" do
        same_field = [
          Amber::Schema::CustomValidationError.new("password", "too short"),
          Amber::Schema::CustomValidationError.new("password", "missing digit"),
        ] of Amber::Schema::Error
        summary = Amber::Schema::ResponseFormatters::ErrorFormatter.summarize(same_field)
        summary.should eq("2 validation errors in 1 fields")
        summary.should_not contain("2 fields")
      end
    end
  end

  describe ".to_html" do
    it "escapes field names and error messages into an HTML list" do
      errors = [Amber::Schema::CustomValidationError.new("bio", "must not contain <script>")] of Amber::Schema::Error
      html = Amber::Schema::ResponseFormatters::ErrorFormatter.to_html(errors)

      html.should contain("<strong>bio:</strong>")
      html.should contain("&lt;script&gt;")
      html.should_not contain("<script>")
    end

    context "at the boundary: empty error list" do
      it "returns an empty string" do
        Amber::Schema::ResponseFormatters::ErrorFormatter.to_html([] of Amber::Schema::Error).should eq("")
      end
    end

    context "just past the boundary: error with empty field name" do
      it "omits the strong field prefix and still escapes the message" do
        errors = [Amber::Schema::Error.new("", "invalid <b>body</b>", "bad_request")] of Amber::Schema::Error
        html = Amber::Schema::ResponseFormatters::ErrorFormatter.to_html(errors)

        html.should_not contain("<strong>")
        html.should contain("invalid &lt;b&gt;body&lt;/b&gt;")
      end
    end
  end
end
