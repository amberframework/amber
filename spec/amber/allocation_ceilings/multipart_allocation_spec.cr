require "../../spec_helper"

# Bytes allocated per multipart/form-data parse, against a ceiling.
#
# RFC 7578 sets no size limit on a part's headers or a field's value, so the
# limits are Amber's own `ParamsConfig` defaults: `max_part_header_bytes`
# (16,384, counted from the boundary line through the blank line that ends
# the headers) and `max_value_bytes` (1,048,576). Each ceiling is the
# highest value measured over 50 runs on 2026-12-10, plus 25 to 40 percent,
# rounded up
# (docs/decisions/0004-allocation-ceilings-are-measured-plus-a-quarter.md).
# A request one byte past a limit has its own ceiling, set the same way and
# below the ceiling of the largest request accepted.

private MULTIPART_FORM_CEILING           =     9_216_u64 # measured 6,262 to 6,754
private MULTIPART_HEADER_LIMIT_CEILING   =    50_176_u64 # measured 38,730 to 39,601
private MULTIPART_HEADER_REFUSED_CEILING =    48_128_u64 # measured 37,545 to 38,016
private MULTIPART_VALUE_LIMIT_CEILING    = 4_194_304_u64 # measured 3,134,776 to 3,138,282
private MULTIPART_VALUE_REFUSED_CEILING  = 2_621_440_u64 # measured 2,082,866 to 2,086,340

private PART_HEADER_REFUSAL = "Request parameters exceed the max_part_header_bytes limit of 16384."
private VALUE_REFUSAL       = "Request parameters exceed the max_value_bytes limit of 1048576."

private MULTIPART_BOUNDARY = "AmberCeilingBoundary"

# The opening of the first part, up to where its padding header's value
# starts; `first_part_header_bytesize` adds the rest.
private FIRST_PART_OPENING = "--#{MULTIPART_BOUNDARY}\r\nContent-Disposition: form-data; name=\"title\"\r\nX-Padding: "

# A three-field form whose first part's boundary line and headers take
# *first_part_header_bytesize* bytes and whose title is *title*.
private def form_body(first_part_header_bytesize : UInt32, title : String = "Groceries") : String
  padding = "a" * (first_part_header_bytesize - FIRST_PART_OPENING.bytesize - "\r\n\r\n".bytesize)
  "#{FIRST_PART_OPENING}#{padding}\r\n\r\n#{title}\r\n" \
  "--#{MULTIPART_BOUNDARY}\r\nContent-Disposition: form-data; name=\"body\"\r\n\r\nA short note.\r\n" \
  "--#{MULTIPART_BOUNDARY}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nmobile\r\n" \
  "--#{MULTIPART_BOUNDARY}--\r\n"
end

# Parses *body* as Amber does before an action runs, with default limits.
private def parse_form(body : String) : Tuple(Amber::Router::Types::Params, HTTP::Params, Amber::Router::Types::Files)
  request = HTTP::Request.new("POST", "/notes", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{MULTIPART_BOUNDARY}"}, body)
  Amber::Router::Parsers::Multipart.parse_parts_with_entries(request, Amber::Router::Parsers::ParamBudget.new)
end

# Parses *body*, expecting `ParameterLimitExceeded` for *limit_name* with
# *message* and status 400.
private def expect_refused(body : String, limit_name : String, message : String) : Nil
  error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, message) { parse_form(body) }
  error.message.should eq message
  error.limit_name.should eq limit_name
  error.status_code.should eq 400
end

private def default_limits : Amber::Configuration::ParamsConfig
  Amber::Configuration::ParamsConfig.new
end

describe "Multipart allocation ceilings" do
  it "parses an ordinary three-field form within its ceiling" do
    body = form_body(FIRST_PART_OPENING.bytesize.to_u32 + 8)
    parse_form(body)[0]["title"].should eq "Groceries"

    expect_allocation_under(MULTIPART_FORM_CEILING, "multipart parse, three short fields") do
      parse_form(body)
    end
  end

  describe "max_part_header_bytes" do
    context "at the boundary: a part whose boundary line and headers take max_part_header_bytes" do
      it "is parsed within its ceiling" do
        body = form_body(default_limits.max_part_header_bytes)
        parse_form(body)[0]["title"].should eq "Groceries"

        expect_allocation_under(MULTIPART_HEADER_LIMIT_CEILING, "multipart parse, #{default_limits.max_part_header_bytes}-byte part header") do
          parse_form(body)
        end
      end
    end

    context "at the boundary: the smallest part header, a boundary line and Content-Disposition" do
      it "is parsed" do
        body = "--#{MULTIPART_BOUNDARY}\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nGroceries\r\n--#{MULTIPART_BOUNDARY}--\r\n"
        parse_form(body)[0]["title"].should eq "Groceries"
      end
    end

    context "just past the boundary: a part with no Content-Disposition header" do
      it "raises BadRequest" do
        body = "--#{MULTIPART_BOUNDARY}\r\n\r\nGroceries\r\n--#{MULTIPART_BOUNDARY}--\r\n"
        expect_raises(Amber::Exceptions::BadRequest, "The multipart body is malformed") { parse_form(body) }
      end
    end

    context "just past the boundary: a part whose boundary line and headers take max_part_header_bytes + 1" do
      it "raises ParameterLimitExceeded naming max_part_header_bytes within its own ceiling" do
        body = form_body(default_limits.max_part_header_bytes + 1)
        expect_refused(body, "max_part_header_bytes", PART_HEADER_REFUSAL)

        expect_allocation_under(MULTIPART_HEADER_REFUSED_CEILING, "multipart parse, #{default_limits.max_part_header_bytes + 1}-byte part header refused") do
          expect_refused(body, "max_part_header_bytes", PART_HEADER_REFUSAL)
        end
      end
    end
  end

  describe "max_value_bytes" do
    context "at the boundary: a field value of max_value_bytes" do
      it "is parsed within its ceiling" do
        title = "v" * default_limits.max_value_bytes
        body = form_body(FIRST_PART_OPENING.bytesize.to_u32 + 8, title)
        parse_form(body)[0]["title"].bytesize.should eq default_limits.max_value_bytes

        expect_allocation_under(MULTIPART_VALUE_LIMIT_CEILING, "multipart parse, #{default_limits.max_value_bytes}-byte field value", calls: 8) do
          parse_form(body)
        end
      end
    end

    context "no lower bound: an empty field value is the shortest value" do
      it "is parsed as an empty string" do
        parse_form(form_body(FIRST_PART_OPENING.bytesize.to_u32 + 8, ""))[0]["title"].should eq ""
      end
    end

    context "just past the boundary: a field value of max_value_bytes + 1" do
      it "raises ParameterLimitExceeded naming max_value_bytes within its own ceiling" do
        title = "v" * (default_limits.max_value_bytes + 1)
        body = form_body(FIRST_PART_OPENING.bytesize.to_u32 + 8, title)
        expect_refused(body, "max_value_bytes", VALUE_REFUSAL)

        expect_allocation_under(MULTIPART_VALUE_REFUSED_CEILING, "multipart parse, #{default_limits.max_value_bytes + 1}-byte field value refused", calls: 8) do
          expect_refused(body, "max_value_bytes", VALUE_REFUSAL)
        end
      end
    end
  end
end
