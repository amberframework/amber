require "../../../spec_helper"

private alias BoundedIO = Amber::Router::Parsers::BoundedIO
private alias ParamBudget = Amber::Router::Parsers::ParamBudget
private alias ParameterLimitExceeded = Amber::Exceptions::ParameterLimitExceeded

# Hands out as many bytes as are asked for, without end and without writing
# them, so a counter can pass its largest value within a second.
private class EndlessIO < IO
  def read(slice : Bytes) : Int32
    slice.size
  end

  def skip(bytes_count : Int) : Nil
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("read-only")
  end
end

private def budget_with(& : Amber::Configuration::ParamsConfig ->) : ParamBudget
  limits = Amber::Configuration::ParamsConfig.new
  yield limits
  ParamBudget.new(limits)
end

private def limit_error(& : ->) : ParameterLimitExceeded
  expect_raises(ParameterLimitExceeded) { yield }
end

private def request_with_length(written : String) : HTTP::Request
  HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Length" => written})
end

# The counters behind the unsigned limits of `ParamsConfig`: no subtraction
# passes below 0 and no sum passes the counter's largest value, so a request
# past a limit gets the limit error and never an `OverflowError`.
describe "Counters of the unsigned parameter limits" do
  describe "ParamBudget#reserve_array_slot!" do
    it "adds no padding for an index inside the array" do
      budget = budget_with { }
      budget.reserve_array_slot!([1_u8, 2_u8, 3_u8], "0", 0_u8).should eq 0
      budget.reserve_array_slot!([1_u8, 2_u8, 3_u8], "3", 0_u8).should eq 3
      budget.padding_used.should eq 0
    end

    it "accepts padding up to the limit across arrays and refuses one entry more" do
      budget = budget_with(&.max_array_padding = 5)
      budget.reserve_array_slot!([] of UInt8, "3", 0_u8).should eq 3
      budget.reserve_array_slot!([] of UInt8, "2", 0_u8).should eq 2
      budget.padding_used.should eq 5
      limit_error { budget.reserve_array_slot!([] of UInt8, "1", 0_u8) }.message
        .should eq "Request parameters exceed the max_array_padding limit of 5."
      budget.padding_used.should eq 5
    end

    it "refuses one index that needs more padding than the whole limit" do
      budget = budget_with(&.max_array_padding = 4)
      limit_error { budget.reserve_array_slot!([] of UInt8, "5", 0_u8) }.message
        .should eq "Request parameters exceed the max_array_padding limit of 4."
    end

    it "refuses more padding after the limit was lowered below what is used" do
      budget = budget_with { }
      budget.reserve_array_slot!([] of UInt8, "8", 0_u8)
      budget.limits.max_array_padding = 4
      limit_error { budget.reserve_array_slot!([] of UInt8, "1", 0_u8) }.message
        .should eq "Request parameters exceed the max_array_padding limit of 4."
    end

    it "refuses an index past a UInt32 with the index limit" do
      budget = budget_with { }
      {"4294967295", "4294967296"}.each do |digits|
        limit_error { budget.reserve_array_slot!([] of UInt8, digits, 0_u8) }.limit_name.should eq "max_array_index"
      end
    end
  end

  describe "ParamBudget#check_depth!" do
    it "accepts 1,024 segments at the largest limit and refuses 1,025" do
      budget = budget_with(&.max_nesting_depth = 1_024)
      budget.check_depth!(1_024)
      limit_error { budget.check_depth!(1_025) }.message
        .should eq "Request parameters exceed the max_nesting_depth limit of 1024."
    end
  end

  describe "ParamBudget#skip_bounded" do
    it "skips a body of exactly the limit and refuses one byte more" do
      budget = budget_with { }
      budget.skip_bounded(IO::Memory.new("x" * 9_000), 9_000, "max_file_bytes")
      limit_error { budget.skip_bounded(IO::Memory.new("x" * 9_001), 9_000, "max_file_bytes") }.message
        .should eq "Request parameters exceed the max_file_bytes limit of 9000."
    end

    it "refuses an endless body at the largest UInt32" do
      budget = budget_with { }
      limit_error { budget.skip_bounded(EndlessIO.new, UInt32::MAX, "max_file_bytes") }.limit_value.should eq 4_294_967_295
    end
  end

  describe BoundedIO do
    it "peeks one byte past the limit, and still one after the limit was passed" do
      io = BoundedIO.new(IO::Memory.new("abcdef"), 2, "max_bytes")
      io.peek.should eq "abc".to_slice
      limit_error { io.read(Bytes.new(3)) }
      io.bytes_read.should eq 3
      io.peek.should eq "d".to_slice
    end

    it "peeks one byte past a segment, and still one after the segment was passed" do
      io = BoundedIO.new(IO::Memory.new("abcdef"), 100, "max_bytes")
      io.begin_segment(1, "max_part_header_bytes")
      io.peek.should eq "ab".to_slice
      limit_error { io.read(Bytes.new(2)) }.limit_name.should eq "max_part_header_bytes"
      io.peek.should eq "c".to_slice
    end

    it "peeks everything at the largest UInt64" do
      BoundedIO.new(IO::Memory.new("abc"), UInt64::MAX, "max_bytes").peek.should eq "abc".to_slice
    end

    it "refuses a skip longer than a UInt32 with the segment limit" do
      io = BoundedIO.new(EndlessIO.new, UInt64::MAX, "max_bytes")
      io.begin_segment(UInt32::MAX, "max_part_header_bytes")
      io.skip(4_294_967_295_u32)
      limit_error { io.skip(4_294_967_296_u64) }.limit_value.should eq 4_294_967_295
    end
  end

  describe "FormScanner" do
    {4_095, 4_096, 4_097, 8_192}.each do |bytesize|
      it "reads a form of exactly #{bytesize} bytes and refuses one byte more" do
        budget = budget_with(&.max_form_body_bytes = bytesize.to_u32)
        budget.each_form_pair(IO::Memory.new("a=" + "x" * (bytesize - 2))) { |_, value| value.bytesize.should eq bytesize - 2 }
        limit_error { budget.each_form_pair(IO::Memory.new("a=" + "x" * (bytesize - 1))) { } }.message
          .should eq "Request parameters exceed the max_form_body_bytes limit of #{bytesize}."
      end
    end

    it "reads a form at the largest key, value and body settings" do
      budget = budget_with do |limits|
        limits.max_key_bytes = UInt32::MAX
        limits.max_value_bytes = UInt32::MAX
        limits.max_form_body_bytes = UInt32::MAX
      end
      budget.each_form_pair(IO::Memory.new("a=1")) { |key, value| {key, value}.should eq({"a", "1"}) }
      budget.param_count.should eq 1
    end
  end

  describe "HTTP::Request#declared_content_length" do
    it "reads 0 and the largest Int64, and no number outside them" do
      request_with_length("0").declared_content_length.should eq 0_u64
      request_with_length("9223372036854775807").declared_content_length.should eq 9_223_372_036_854_775_807_u64
      request_with_length("-1").declared_content_length.should be_nil
      request_with_length("9223372036854775808").declared_content_length.should be_nil
    end
  end

  describe "HTTP::Request#known_body_length" do
    it "is what is left of a body in memory, and 0 at and past its end" do
      body = IO::Memory.new("abc")
      request = HTTP::Request.new("POST", "/", body: body)
      {0 => 3_u64, 2 => 1_u64, 3 => 0_u64, 5 => 0_u64}.each do |position, left|
        body.pos = position
        request.known_body_length.should eq left
      end
    end

    it "is 0 without a body" do
      HTTP::Request.new("POST", "/").known_body_length.should eq 0_u64
    end
  end

  describe Amber::Router::File do
    it "stores an upload at the largest max_file_bytes a UInt32 holds" do
      headers = HTTP::Headers{"Content-Disposition" => %(form-data; name="upload"; filename="a.txt")}
      upload = Amber::Router::File.new(HTTP::FormData::Part.new(headers, IO::Memory.new("abc")), max_bytes: UInt32::MAX)
      begin
        upload.size.should eq 3
      ensure
        upload.delete_tempfile
      end
    end
  end

  describe ParameterLimitExceeded do
    it "holds a limit past the largest Int64" do
      error = ParameterLimitExceeded.new("max_bytes", UInt64::MAX)
      error.limit_value.should eq 18_446_744_073_709_551_615_u64
      error.message.should eq "Request parameters exceed the max_bytes limit of 18446744073709551615."
      ParameterLimitExceeded.new("too long", "max_bytes", UInt64::MAX).limit_value.should eq 18_446_744_073_709_551_615_u64
    end
  end

  describe Amber::Schema::CBOR do
    it "reads a document at its exact limit and at the largest UInt32, and refuses one byte more" do
      document = Bytes[0xa1, 0x61, 0x61, 0x01] # {"a": 1}
      {4_u32, UInt32::MAX}.each { |limit| Amber::Schema::CBOR.decode_object(document, limit)["a"].as_i.should eq 1 }
      limit_error { Amber::Schema::CBOR.decode_object(document, 3) }.message
        .should eq "Request parameters exceed the max_document_body_bytes limit of 3."
      limit_error { Amber::Schema::CBOR.decode_object(document, 0) }.limit_value.should eq 0
    end
  end
end
