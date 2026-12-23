require "../../spec_helper"

module Amber::Schema
  describe TypeCoercion do
    describe ".coerce" do
      context "String coercion" do
        it "keeps strings as-is" do
          value = JSON::Any.new("hello")
          result = TypeCoercion.coerce(value, "String")
          result.should_not be_nil
          result.not_nil!.as_s.should eq "hello"
        end

        it "converts numbers to strings" do
          value = JSON::Any.new(123)
          result = TypeCoercion.coerce(value, "String")
          result.should_not be_nil
          result.not_nil!.as_s.should eq "123"
        end

        it "converts booleans to strings" do
          value = JSON::Any.new(true)
          result = TypeCoercion.coerce(value, "String")
          result.should_not be_nil
          result.not_nil!.as_s.should eq "true"
        end
      end

      context "Int32 coercion" do
        it "keeps Int32 as-is" do
          value = JSON::Any.new(42)
          result = TypeCoercion.coerce(value, "Int32")
          result.should_not be_nil
          result.not_nil!.as_i.should eq 42
        end

        it "converts Int64 to Int32 if in range" do
          value = JSON::Any.new(42_i64)
          result = TypeCoercion.coerce(value, "Int32")
          result.should_not be_nil
          result.not_nil!.as_i.should eq 42
        end

        it "returns nil for Int64 out of Int32 range" do
          value = JSON::Any.new(Int64::MAX)
          result = TypeCoercion.coerce(value, "Int32")
          result.should be_nil
        end

        it "converts string to Int32" do
          value = JSON::Any.new("123")
          result = TypeCoercion.coerce(value, "Int32")
          result.should_not be_nil
          result.not_nil!.as_i.should eq 123
        end

        it "converts exact float to Int32" do
          value = JSON::Any.new(42.0)
          result = TypeCoercion.coerce(value, "Int32")
          result.should_not be_nil
          result.not_nil!.as_i.should eq 42
        end

        it "returns nil for non-exact float" do
          value = JSON::Any.new(42.5)
          result = TypeCoercion.coerce(value, "Int32")
          result.should be_nil
        end

        it "returns nil for invalid string" do
          value = JSON::Any.new("not a number")
          result = TypeCoercion.coerce(value, "Int32")
          result.should be_nil
        end

        it "returns nil for empty string" do
          value = JSON::Any.new("")
          result = TypeCoercion.coerce(value, "Int32")
          result.should be_nil
        end
      end

      context "Bool coercion" do
        it "keeps booleans as-is" do
          value = JSON::Any.new(true)
          result = TypeCoercion.coerce(value, "Bool")
          result.should_not be_nil
          result.not_nil!.as_bool.should be_true
        end

        it "converts 'true' string variations" do
          ["true", "TRUE", "True", "1", "yes", "YES", "y", "on", "t", "enabled", "active"].each do |str|
            value = JSON::Any.new(str)
            result = TypeCoercion.coerce(value, "Bool")
            result.should_not be_nil
            result.not_nil!.as_bool.should be_true
          end
        end

        it "converts 'false' string variations" do
          ["false", "FALSE", "False", "0", "no", "NO", "n", "off", "f", "disabled", "inactive"].each do |str|
            value = JSON::Any.new(str)
            result = TypeCoercion.coerce(value, "Bool")
            result.should_not be_nil
            result.not_nil!.as_bool.should be_false
          end
        end

        it "converts integer 1 to true" do
          value = JSON::Any.new(1)
          result = TypeCoercion.coerce(value, "Bool")
          result.should_not be_nil
          result.not_nil!.as_bool.should be_true
        end

        it "converts integer 0 to false" do
          value = JSON::Any.new(0)
          result = TypeCoercion.coerce(value, "Bool")
          result.should_not be_nil
          result.not_nil!.as_bool.should be_false
        end

        it "returns nil for other integers" do
          value = JSON::Any.new(42)
          result = TypeCoercion.coerce(value, "Bool")
          result.should be_nil
        end

        it "handles string with spaces" do
          value = JSON::Any.new("  true  ")
          result = TypeCoercion.coerce(value, "Bool")
          result.should_not be_nil
          result.not_nil!.as_bool.should be_true
        end
      end

      context "Time coercion" do
        it "parses ISO8601 format" do
          value = JSON::Any.new("2023-12-25T10:30:00Z")
          result = TypeCoercion.coerce(value, "Time")
          result.should_not be_nil
          # Result should be a valid ISO8601 string
          result.not_nil!.as_s.should match(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}/)
        end

        it "parses various date formats" do
          dates = [
            "2023-12-25",
            "25-12-2023",
            "12-25-2023",
            "25/12/2023",
            "12/25/2023",
            "2023-12-25 10:30:00",
            "2023/12/25 10:30:00",
          ]

          dates.each do |date_str|
            value = JSON::Any.new(date_str)
            result = TypeCoercion.coerce(value, "Time")
            result.should_not be_nil
          end
        end

        it "converts Unix timestamp" do
          timestamp = 1703502600_i64 # 2023-12-25 10:30:00 UTC
          value = JSON::Any.new(timestamp)
          result = TypeCoercion.coerce(value, "Time")
          result.should_not be_nil
          result.not_nil!.as_s.should match(/2023-12-25/)
        end

        it "returns nil for invalid time string" do
          value = JSON::Any.new("not a time")
          result = TypeCoercion.coerce(value, "Time")
          result.should be_nil
        end

        it "preserves RFC 3339 time-of-day and fractional seconds without truncating to midnight" do
          result = TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00.123456Z"), "Time")
          result.should_not be_nil
          result.try(&.as_s).should eq("2026-01-15T10:30:00.123456Z")

          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00.100Z"), "Time").try(&.as_s).should eq("2026-01-15T10:30:00.100Z")
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00.5Z"), "Time").try(&.as_s).should eq("2026-01-15T10:30:00.500Z")
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00.123400Z"), "Time").try(&.as_s).should eq("2026-01-15T10:30:00.123400Z")
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00.123456700Z"), "Time").try(&.as_s).should eq("2026-01-15T10:30:00.123456700Z")
          TypeCoercion.coerce(JSON::Any.new("2023-12-25 10:30:00.500"), "Time").try(&.as_s).should eq("2023-12-25T10:30:00.500Z")

          offset = TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00+02:00"), "Time")
          offset.try(&.as_s).should eq("2026-01-15T08:30:00Z")
        end
      end

      context "at the boundary: RFC 3339 section 5.6 time fields and Amber year limits" do
        it "normalizes the minimum and maximum clock values to a 20-byte UTC timestamp" do
          {
            "0000-01-01T00:00:00Z"      => "0000-01-01T00:00:00Z",
            "0000-12-31T23:59:59-00:01" => "0001-01-01T00:00:59Z",
            "0001-01-01T00:00:00+00:01" => "0000-12-31T23:59:00Z",
            "0002-01-01T00:00:00Z"      => "0002-01-01T00:00:00Z",
            "0999-12-31T23:59:59Z"      => "0999-12-31T23:59:59Z",
            "0999-12-31T23:59:59-00:01" => "1000-01-01T00:00:59Z",
            "1000-01-01T00:00:00+00:01" => "0999-12-31T23:59:00Z",
            "1000-01-01T00:00:00Z"      => "1000-01-01T00:00:00Z",
            "1000-01-01T00:00:00+00:00" => "1000-01-01T00:00:00Z",
            "9999-12-31T23:59:59Z"      => "9999-12-31T23:59:59Z",
            "2026-06-15T00:00:00+23:59" => "2026-06-14T00:01:00Z",
            "2026-06-15T00:00:00-23:59" => "2026-06-15T23:59:00Z",
            # The year range also holds after the offset moves the time to UTC.
            "1000-01-01T23:59:00+23:59" => "1000-01-01T00:00:00Z",
            "9999-12-31T00:00:59-23:59" => "9999-12-31T23:59:59Z",
          }.each do |input, normalized|
            result = TypeCoercion.coerce(JSON::Any.new(input), "Time").should_not be_nil
            result.should eq(JSON::Any.new(normalized))
            result.as_s.bytesize.should eq(20)
          end
        end

        it "preserves leap day and nanoseconds in year zero" do
          value = JSON::Any.new("0000-02-29T23:59:59.123456789Z")
          TypeCoercion.coerce(value, "Time").should eq(value)
        end

        it "normalizes the space-separated extension at both year and offset extremes" do
          {
            "1000-01-01 00:00:00 -2359" => "1000-01-01T23:59:00Z",
            "9999-12-31 23:59:59 +2359" => "9999-12-31T00:00:59Z",
            "1000-01-01 23:59:00 +2359" => "1000-01-01T00:00:00Z",
          }.each do |input, normalized|
            input.bytesize.should eq(25)
            result = TypeCoercion.coerce(JSON::Any.new(input), "Time").should_not be_nil
            result.should eq(JSON::Any.new(normalized))
            result.as_s.bytesize.should eq(20)
          end
        end
      end

      context "just past the boundary: unsupported years, clock fields and numeric offsets" do
        it "reports the exact second refusal before accepting year zero again" do
          {"2016-12-31T23:59:60Z", "2016-12-31T23:59:61Z"}.each do |input|
            value = JSON::Any.new(input)
            TypeCoercion.coerce(value, "Time").should be_nil
            TypeCoercion.coercion_error("at", value, "Time").message.should eq("Cannot coerce at from String (#{input}) to Time")
          end
          valid = JSON::Any.new("0000-01-01T00:00:00Z")
          TypeCoercion.coerce(valid, "Time").should eq(valid)
        end

        it "rejects malformed and missing fields before accepting the next valid timestamp" do
          valid = JSON::Any.new("2026-01-15T23:59:59Z")
          TypeCoercion.coerce(valid, "Time").should eq(valid)
          {
            "", "2026-01-15T23:59:Z", "2026-01-15T23:59:59+",
            "-001-12-31T23:59:59Z", "10000-01-01T00:00:00Z",
            "2026-01-15T24:00:00Z", "2026-01-15T23:60:00Z",
            # Amber currently accepts whole seconds through 59.
            "2026-01-15T23:59:60Z",
            "2026-01-15T23:59:59+24:00", "2026-01-15T23:59:59-24:00",
            "2026-01-15T23:59:59+23:60", "2026-01-15T23:59:59-23:60",
            "0999-12-31 23:59:59", "10000-01-01 00:00:00",
            "0999-12-31 23:59:59 +0000", "0999-12-31 23:59:59 -2359",
            "0999-12-31", "10000-01-01",
            # Accepted as written, but outside the range once moved to UTC.
            "0000-01-01T00:00:00+00:01", "9999-12-31T23:59:59-00:01",
            "0000-02-30T00:00:00Z", "0001-02-29T00:00:00Z",
            "000-01-01T00:00:00Z", "-01-01T00:00:00Z",
            "1000-01-01 00:00:00 +0001", "9999-12-31 23:59:59 -0001",
            "2026-01-15 23:59:59 +2400", "2026-01-15 23:59:59 -2400",
            "2026-01-15 23:59:59 +2360", "2026-01-15 23:59:59 -2360",
          }.each do |input|
            TypeCoercion.coerce(JSON::Any.new(input), "Time").should be_nil
          end
          TypeCoercion.coerce(valid, "Time").should eq(valid)
          TypeCoercion.coerce(JSON::Any.new("9999-12-31 23:59:59 +2359"), "Time")
            .should eq(JSON::Any.new("9999-12-31T00:00:59Z"))
        end
      end

      context "at the boundary: exact RFC 3339 subsecond and calendar date boundaries" do
        it "coerces 9-digit nanoseconds and exact date-only strings" do
          nano = TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00.123456789Z"), "Time")
          nano.try(&.as_s).should eq("2026-01-15T10:30:00.123456789Z")

          date_only = TypeCoercion.coerce(JSON::Any.new("2026-01-15"), "Time")
          date_only.try(&.as_s).should eq("2026-01-15T00:00:00Z")
        end
      end

      context "just past the boundary: invalid RFC 3339 times, offsets, and trailing garbage" do
        it "returns nil instead of truncating invalid timestamps, offsets, or suffixes" do
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T99:99:99Z"), "Time").should be_nil
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T24:00:00Z"), "Time").should be_nil
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00+24:00"), "Time").should be_nil
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00+02:60"), "Time").should be_nil
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00+99:99"), "Time").should be_nil
          TypeCoercion.coerce(JSON::Any.new("2026-01-15 10:30:00 +2400"), "Time").should be_nil
          TypeCoercion.coerce(JSON::Any.new("2026-01-15garbage"), "Time").should be_nil
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00Zgarbage"), "Time").should be_nil
        end
      end

      # RFC 9562 §4 defines the hyphenated representation. Amber also
      # accepts Crystal's compact hex form and the UUID URN.
      context "at the boundary: UUID text forms" do
        it "normalizes 32, 36 and 45 bytes to one lowercase UUID" do
          expected = JSON::Any.new("550e8400-e29b-41d4-a716-446655440000")
          ["550E8400E29B41D4A716446655440000",
           "550E8400-E29B-41D4-A716-446655440000",
           "urn:uuid:550E8400-E29B-41D4-A716-446655440000"].each do |text|
            TypeCoercion.coerce(JSON::Any.new(text), "UUID").should eq expected
          end
        end

        it "bounds allocations for the longest accepted form" do
          value = JSON::Any.new("urn:uuid:550E8400-E29B-41D4-A716-446655440000")
          expect_allocation_under(1_024_u64, "UUID URN coercion") do
            TypeCoercion.coerce(value, "UUID")
          end
        end
      end

      context "just past the boundary: UUID text forms" do
        it "refuses a missing value and one digit either side of each form" do
          TypeCoercion.coerce(JSON::Any.new(nil), "UUID").should be_nil
          ["550e8400e29b41d4a71644665544000",
           "550e8400e29b41d4a7164466554400000",
           "550e8400-e29b-41d4-a716-44665544000",
           "550e8400-e29b-41d4-a716-4466554400000",
           "urn:uuid:550e8400-e29b-41d4-a716-44665544000",
           "urn:uuid:550e8400-e29b-41d4-a716-4466554400000"].each do |text|
            TypeCoercion.coerce(JSON::Any.new(text), "UUID").should be_nil
          end
        end

        it "rejects malformed text of the right length between valid calls" do
          text = "550e8400-e29b-41d4-a716-446655440000"
          valid = JSON::Any.new(text)
          TypeCoercion.coerce(valid, "UUID").should eq valid
          ["550e8400e29b41d4a71644665544000g",
           "550e8400_e29b-41d4-a716-446655440000",
           "550e8400-e29b_41d4-a716-446655440000",
           "550e8400-e29b-41d4_a716-446655440000",
           "550e8400-e29b-41d4-a716_446655440000",
           "urn:guid:#{text}",
           "urn:uuid:550e8400_e29b-41d4-a716-446655440000",
           "urn:uuid:550e8400-e29b_41d4-a716-446655440000",
           "urn:uuid:550e8400-e29b-41d4_a716-446655440000",
           "urn:uuid:550e8400-e29b-41d4-a716_446655440000"].each do |input|
            TypeCoercion.coerce(JSON::Any.new(input), "UUID").should be_nil
          end
          TypeCoercion.coerce(valid, "UUID").should eq valid
        end

        it "refuses a URN with a two-byte character at a separator by its byte length" do
          text = "urn:uuid:550e8400\u00E9e29b-41d4-a716-446655440000"
          text.size.should eq 45
          text.bytesize.should eq 46
          TypeCoercion.coerce(JSON::Any.new(text), "UUID").should be_nil
        end
      end

      context "UUID coercion" do
        it "validates and returns valid UUID" do
          uuid_str = "550e8400-e29b-41d4-a716-446655440000"
          value = JSON::Any.new(uuid_str)
          result = TypeCoercion.coerce(value, "UUID")
          result.should_not be_nil
          result.not_nil!.as_s.should eq uuid_str
        end

        it "returns nil for invalid UUID" do
          value = JSON::Any.new("not-a-uuid")
          result = TypeCoercion.coerce(value, "UUID")
          result.should be_nil
        end

        it "returns nil for empty string" do
          value = JSON::Any.new("")
          result = TypeCoercion.coerce(value, "UUID")
          result.should be_nil
        end
      end

      context "integer coercion of floats" do
        it "accepts whole floats up to each end of the type" do
          TypeCoercion.coerce(JSON::Any.new(2_147_483_647.0), "Int32").try(&.as_i64).should eq Int32::MAX
          TypeCoercion.coerce(JSON::Any.new(-2_147_483_648.0), "Int32").try(&.as_i64).should eq Int32::MIN
          # The largest Float64 below 2 to the 63rd power.
          TypeCoercion.coerce(JSON::Any.new(9_223_372_036_854_774_784.0), "Int64").try(&.as_i64).should eq 9_223_372_036_854_774_784_i64
          TypeCoercion.coerce(JSON::Any.new(-9_223_372_036_854_775_808.0), "Int64").try(&.as_i64).should eq Int64::MIN
        end

        it "refuses the next float outside each end of the type" do
          [2_147_483_648.0, -2_147_483_649.0].each do |number|
            TypeCoercion.coerce(JSON::Any.new(number), "Int32").should be_nil
          end
          [9_223_372_036_854_775_808.0, -9_223_372_036_854_777_856.0].each do |number|
            TypeCoercion.coerce(JSON::Any.new(number), "Int64").should be_nil
          end
        end

        it "refuses huge, infinite, NaN and fractional floats" do
          [1e300, -1e300, Float64::INFINITY, -Float64::INFINITY, Float64::NAN, 1.5].each do |number|
            TypeCoercion.coerce(JSON::Any.new(number), "Int32").should be_nil
            TypeCoercion.coerce(JSON::Any.new(number), "Int64").should be_nil
          end
        end
      end

      context "Time coercion of Unix seconds" do
        it "accepts the first and the last second a Time can hold" do
          TypeCoercion.coerce(JSON::Any.new(-62_135_596_800_i64), "Time").should eq(JSON::Any.new("0001-01-01T00:00:00Z"))
          TypeCoercion.coerce(JSON::Any.new(253_402_300_799_i64), "Time").should eq(JSON::Any.new("9999-12-31T23:59:59Z"))
        end

        it "refuses one second outside each end, and the ends of Int64" do
          [-62_135_596_801_i64, 253_402_300_800_i64, Int64::MIN, Int64::MAX].each do |seconds|
            TypeCoercion.coerce(JSON::Any.new(seconds), "Time").should be_nil
          end
        end
      end

      context "Time coercion of a date and time with no zone" do
        it "reads it as UTC and keeps the time" do
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30:00"), "Time").should eq(JSON::Any.new("2026-01-15T10:30:00Z"))
          TypeCoercion.coerce(JSON::Any.new("2026-01-15T10:30"), "Time").should eq(JSON::Any.new("2026-01-15T10:30:00Z"))
          TypeCoercion.coerce(JSON::Any.new("2026-01-15 10:30:00.123456"), "Time").should eq(JSON::Any.new("2026-01-15T10:30:00.123456Z"))
        end

        it "refuses an impossible time, an impossible date and text after the time" do
          ["2026-01-15T99:99", "2026-01-15T10:30garbage", "2026-02-30T10:30"].each do |text|
            TypeCoercion.coerce(JSON::Any.new(text), "Time").should be_nil
          end
        end
      end

      context "Time coercion of dates without leading zeros" do
        it "accepts one-digit fields" do
          TypeCoercion.coerce(JSON::Any.new("1/5/2026"), "Time").should eq(JSON::Any.new("2026-01-05T00:00:00Z"))
          TypeCoercion.coerce(JSON::Any.new("2026-1-5"), "Time").should eq(JSON::Any.new("2026-01-05T00:00:00Z"))
          TypeCoercion.coerce(JSON::Any.new("2026-1-5 9:05:07"), "Time").should eq(JSON::Any.new("2026-01-05T09:05:07Z"))
        end

        it "refuses text after the date or time" do
          ["1/5/2026x", "1/5/20261", "2026-01-15garbage", "2026-1-5 9:05:070"].each do |text|
            TypeCoercion.coerce(JSON::Any.new(text), "Time").should be_nil
          end
        end
      end

      context "Array coercion" do
        it "keeps arrays and coerces elements" do
          value = JSON::Any.new([JSON::Any.new("1"), JSON::Any.new("2"), JSON::Any.new("3")])
          result = TypeCoercion.coerce(value, "Array(Int32)")
          result.should_not be_nil
          array = result.not_nil!.as_a
          array.size.should eq 3
          array[0].as_i.should eq 1
          array[1].as_i.should eq 2
          array[2].as_i.should eq 3
        end

        it "parses JSON array string" do
          value = JSON::Any.new("[1, 2, 3]")
          result = TypeCoercion.coerce(value, "Array(Int32)")
          result.should_not be_nil
          array = result.not_nil!.as_a
          array.size.should eq 3
        end

        it "parses comma-separated values for simple types" do
          value = JSON::Any.new("1,2,3")
          result = TypeCoercion.coerce(value, "Array(Int32)")
          result.should_not be_nil
          array = result.not_nil!.as_a
          array.size.should eq 3
          array[0].as_i.should eq 1
        end

        it "wraps single value in array" do
          value = JSON::Any.new("42")
          result = TypeCoercion.coerce(value, "Array(Int32)")
          result.should_not be_nil
          array = result.not_nil!.as_a
          array.size.should eq 1
          array[0].as_i.should eq 42
        end

        it "rejects the entire array when an element cannot be coerced" do
          value = JSON::Any.new([JSON::Any.new("1"), JSON::Any.new("invalid"), JSON::Any.new("3")])
          result = TypeCoercion.coerce(value, "Array(Int32)")
          result.should be_nil
        end
      end

      context "Hash coercion" do
        it "keeps hashes and coerces values" do
          value = JSON::Any.new({"a" => JSON::Any.new("1"), "b" => JSON::Any.new("2")})
          result = TypeCoercion.coerce(value, "Hash(String, Int32)")
          result.should_not be_nil
          hash = result.not_nil!.as_h
          hash.size.should eq 2
          hash["a"].as_i.should eq 1
          hash["b"].as_i.should eq 2
        end

        it "parses JSON object string" do
          value = JSON::Any.new(%({"a": 1, "b": 2}))
          result = TypeCoercion.coerce(value, "Hash(String, Int32)")
          result.should_not be_nil
          hash = result.not_nil!.as_h
          hash.size.should eq 2
        end

        it "rejects the entire hash when a value cannot be coerced" do
          value = JSON::Any.new({"a" => JSON::Any.new("1"), "b" => JSON::Any.new("invalid"), "c" => JSON::Any.new("3")})
          result = TypeCoercion.coerce(value, "Hash(String, Int32)")
          result.should be_nil
        end
      end

      context "nil handling" do
        it "returns nil for nil values" do
          value = JSON::Any.new(nil)
          TypeCoercion.coerce(value, "String").should be_nil
          TypeCoercion.coerce(value, "Int32").should be_nil
          TypeCoercion.coerce(value, "Bool").should be_nil
        end
      end

      context "fail-closed scalar coercion" do
        it "does not stringify structured objects" do
          TypeCoercion.coerce(
            JSON::Any.new({"admin" => JSON::Any.new(true)}),
            "String"
          ).should be_nil
        end

        it "rejects non-finite floating-point strings" do
          TypeCoercion.coerce(JSON::Any.new("NaN"), "Float64").should be_nil
          TypeCoercion.coerce(JSON::Any.new("Infinity"), "Float64").should be_nil
        end
      end

      context "JSON::Any and Array(JSON::Any) coercion" do
        it "preserves JSON::Any values, mixed Array(JSON::Any) elements, and root-qualified built-in types" do
          raw = JSON::Any.new([JSON::Any.new("a"), JSON::Any.new(1_i64), JSON::Any.new(nil)])
          TypeCoercion.coerce(JSON::Any.new("raw"), "JSON::Any").should eq(JSON::Any.new("raw"))
          TypeCoercion.coerce(raw, "Array(JSON::Any)").should eq(raw)

          uuid = UUID.random.to_s
          TypeCoercion.coerce(JSON::Any.new(uuid), "::UUID").should eq(JSON::Any.new(uuid))
          TypeCoercion.coerce(JSON::Any.new([JSON::Any.new(uuid)]), "::Array(::UUID)").should eq(JSON::Any.new([JSON::Any.new(uuid)]))
          TypeCoercion.coerce(JSON::Any.new({"a" => JSON::Any.new("7")}), "::Hash(::String, ::Int32)").should eq(JSON::Any.new({"a" => JSON::Any.new(7)}))
          TypeCoercion.coerce(JSON::Any.new({"a" => JSON::Any.new(nil)}), "::Hash(::String, ::JSON::Any)").should eq(JSON::Any.new({"a" => JSON::Any.new(nil)}))
        end
      end

      context "at the boundary: empty Array(JSON::Any) and JSON array string" do
        it "accepts an empty array and parses a JSON array string" do
          empty = JSON::Any.new([] of JSON::Any)
          TypeCoercion.coerce(empty, "Array(JSON::Any)").should eq(empty)
          TypeCoercion.coerce(JSON::Any.new(%([1, "x", null])), "Array(JSON::Any)").try(&.as_a.size).should eq(3)
        end
      end

      context "just past the boundary: non-array value for Array(JSON::Any)" do
        it "returns nil for a hash or invalid JSON string" do
          TypeCoercion.coerce(JSON::Any.new({"k" => JSON::Any.new("v")}), "Array(JSON::Any)").should be_nil
          TypeCoercion.coerce(JSON::Any.new("{bad"), "Array(JSON::Any)").should be_nil
        end
      end
    end

    describe "custom coercion" do
      it "allows registering custom coercion functions" do
        # Register a custom type that doubles integers
        TypeCoercion.register("DoubledInt") do |value|
          if int_val = value.as_i?
            JSON::Any.new(int_val * 2)
          end
        end

        value = JSON::Any.new(21)
        result = TypeCoercion.coerce(value, "DoubledInt")
        result.should_not be_nil
        result.not_nil!.as_i.should eq 42

        # Clean up
        TypeCoercion.clear_custom_coercions
      end
    end

    describe ".can_coerce?" do
      it "returns true for valid coercions" do
        TypeCoercion.can_coerce?(JSON::Any.new("123"), "Int32").should be_true
        TypeCoercion.can_coerce?(JSON::Any.new("true"), "Bool").should be_true
        TypeCoercion.can_coerce?(JSON::Any.new("2023-12-25"), "Time").should be_true
      end

      it "returns false for invalid coercions" do
        TypeCoercion.can_coerce?(JSON::Any.new("not a number"), "Int32").should be_false
        TypeCoercion.can_coerce?(JSON::Any.new("maybe"), "Bool").should be_false
        TypeCoercion.can_coerce?(JSON::Any.new("not a time"), "Time").should be_false
      end
    end

    # Typed UUID fields and the `format: "uuid"` check share this routine (#1955).
    describe ".parse_uuid?" do
      it "returns the same UUID for the compact, hyphenated and URN spellings" do
        expected = UUID.new("550e8400-e29b-41d4-a716-446655440000")
        ["550e8400e29b41d4a716446655440000",
         "550E8400-E29B-41D4-A716-446655440000",
         "urn:uuid:550e8400-e29b-41d4-a716-446655440000"].each do |text|
          TypeCoercion.parse_uuid?(text).should eq expected
        end
      end

      context "at the boundary: the 45-byte URN form" do
        it "returns the UUID the payload spells" do
          TypeCoercion.parse_uuid?("urn:uuid:550e8400-e29b-41d4-a716-446655440000").should eq UUID.new("550e8400-e29b-41d4-a716-446655440000")
        end
      end

      context "just past the boundary: the URN form" do
        it "returns nil for a wrong separator at each of the four positions" do
          ["urn:uuid:550e8400_e29b-41d4-a716-446655440000",
           "urn:uuid:550e8400-e29b_41d4-a716-446655440000",
           "urn:uuid:550e8400-e29b-41d4_a716-446655440000",
           "urn:uuid:550e8400-e29b-41d4-a716_446655440000"].each do |text|
            TypeCoercion.parse_uuid?(text).should be_nil
          end
        end

        it "returns nil for one byte short, an uppercase prefix and empty text" do
          TypeCoercion.parse_uuid?("urn:uuid:550e8400-e29b-41d4-a716-44665544000").should be_nil
          TypeCoercion.parse_uuid?("URN:UUID:550e8400-e29b-41d4-a716-446655440000").should be_nil
          TypeCoercion.parse_uuid?("").should be_nil
        end
      end
    end

    describe ".coercion_error" do
      it "provides descriptive error information" do
        value = JSON::Any.new("not a number")
        error = TypeCoercion.coercion_error("age", value, "Int32")

        error.field.should eq "age"
        error.source_type.should eq "String"
        error.target_type.should eq "Int32"
        error.value.should eq "not a number"
        error.message.should eq "Cannot coerce age from String (not a number) to Int32"
      end
    end
  end
end
