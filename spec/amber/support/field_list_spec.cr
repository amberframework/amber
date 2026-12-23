require "../../spec_helper"

# RFC 9110 §5.6: lists (§5.6.1), tokens (§5.6.2), quoted strings with quoted
# pairs (§5.6.4) and parameters (§5.6.6), read by one parser (#1992, #1993).
private def list_elements(value : String) : {Array(String), Bool}
  list_of_elements = [] of String
  is_well_formed = Amber::Support::FieldList.each_element(value) { |element| list_of_elements << String.new(element) }
  {list_of_elements, is_well_formed}
end

private def element_parts(element : String) : {String, String}
  name, parameters = Amber::Support::FieldList.name_and_parameters(element.to_slice)
  {String.new(name), String.new(parameters)}
end

private def shared_parameters?(parameters : String) : Bool
  Amber::Support::FieldList.valid_parameters?(parameters.to_slice, :shared)
end

private def transfer_parameters?(parameters : String) : Bool
  Amber::Support::FieldList.valid_parameters?(parameters.to_slice, :transfer_coding)
end

private FIELD_LIST_TCHARS = "!#$%&'*+-.^_`|~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

describe Amber::Support::FieldList do
  describe ".each_element" do
    context "at the boundary: commas inside quoted strings" do
      it "keeps a quoted comma inside one element" do
        list_elements(%(chunked;x="a,b")).should eq({[%(chunked;x="a,b")], true})
      end

      it "keeps a quoted comma inside an element before another" do
        list_elements(%(gzip;q="1,2", chunked)).should eq({[%(gzip;q="1,2"), "chunked"], true})
      end

      it "keeps a comma after an escaped quote inside the quoted string" do
        list_elements(%(chunked;x="a\\",b")).should eq({[%(chunked;x="a\\",b")], true})
      end

      it "ends the quoted string after an escaped backslash" do
        list_elements(%(a;x="b\\\\",c)).should eq({[%(a;x="b\\\\"), "c"], true})
      end
    end

    context "just past the boundary: a quoted string never closed" do
      it "returns false for an open quote" do
        elements, is_well_formed = list_elements(%(chunked;x="a))
        is_well_formed.should be_false
        elements.should eq([] of String)
      end

      it "returns false when the closing quote is escaped" do
        elements, is_well_formed = list_elements(%(chunked;x="a\\"))
        is_well_formed.should be_false
        elements.should eq([] of String)
      end

      it "returns false for a backslash as the last byte inside quotes" do
        elements, is_well_formed = list_elements(%(chunked;x="a\\))
        is_well_formed.should be_false
        elements.should eq([] of String)
      end

      it "yields the elements before the unterminated one, then returns false" do
        elements, is_well_formed = list_elements(%(gzip, chunked;x="a, b))
        is_well_formed.should be_false
        elements.should eq(["gzip"])
      end
    end

    context "empty elements and optional whitespace" do
      {
        {"a, , b", ["a", "b"]},
        {",a", ["a"]},
        {"a,", ["a"]},
        {",,a,,", ["a"]},
        {" \ta \t,\t b \t", ["a", "b"]},
        {"a,b", ["a", "b"]},
      }.each do |value, expected|
        it "reads #{value.inspect} as #{expected.inspect}" do
          list_elements(value).should eq({expected, true})
        end
      end

      {",", " ", ", ,\t,", ""}.each do |value|
        it "yields nothing for #{value.inspect} and returns true" do
          list_elements(value).should eq({[] of String, true})
        end
      end
    end

    it "keeps a backslash outside quotes as an ordinary byte" do
      list_elements(%(a\\,b)).should eq({["a\\", "b"], true})
    end

    it "allocates nothing while it reads, splits and checks a long list" do
      value = (["gzip;q=\"1,2\""] * 64).join(", ") + ", chunked"
      count = 0_u32
      scan = -> do
        Amber::Support::FieldList.each_element(value) do |element|
          name, parameters = Amber::Support::FieldList.name_and_parameters(element)
          count += 1_u32 if Amber::Support::FieldList.token?(name) &&
                            Amber::Support::FieldList.valid_parameters?(parameters, :transfer_coding) &&
                            !Amber::Support::FieldList.same_token?(name, "identity")
        end
      end
      # 1000 scans per sample: one 16-byte object per scan would read at
      # least 8 KiB in every sample. The helper keeps the smallest sample, so
      # an allocation by another fiber of the suite is left out.
      bytes_allocated_per_call(1_000) { scan.call }.should eq 0_u64
      count.should eq 65_u32 * (1_u32 + 1_000_u32 * AllocationHelper::MEASUREMENT_SAMPLES)
    end
  end

  describe ".name_and_parameters" do
    it "splits chunked;x=1 into its name and its parameters" do
      element_parts("chunked;x=1").should eq({"chunked", ";x=1"})
    end

    context "at the boundary: names with and without parameters" do
      {
        {"chunked", {"chunked", ""}},
        {"chunked;x=1", {"chunked", ";x=1"}},
        {"chunked \t; x=1", {"chunked", "; x=1"}},
        {"chunked;", {"chunked", ";"}},
        {"x;a=\"b;c\";d=e", {"x", ";a=\"b;c\";d=e"}},
        {"gzip chunked", {"gzip chunked", ""}},
        {";x=1", {"", ";x=1"}},
      }.each do |element, expected|
        it "splits #{element.inspect} into #{expected.inspect}" do
          element_parts(element).should eq expected
        end
      end
    end

    context "just past the boundary: an element whose name is empty or not a token" do
      {";x=1", " ;x=1", "gzip chunked", "\"gzip\";x=1"}.each do |element|
        it "gives #{element.inspect} a name that is not a token" do
          name, _ = Amber::Support::FieldList.name_and_parameters(element.to_slice)
          Amber::Support::FieldList.token?(name).should be_false
        end
      end
    end
  end

  describe ".valid_parameters?" do
    context "at the boundary: well-formed parameters" do
      {"", ";x=1", %(;x=""), %(;x="a,b"), %(;x="a\\"b"), "; x=1", "; x=1 ; y=2", %(;x="\t é")}.each do |parameters|
        it "accepts #{parameters.inspect} under both grammars" do
          shared_parameters?(parameters).should be_true
          transfer_parameters?(parameters).should be_true
        end
      end
    end

    context "empty parameters (RFC 9110 §5.6.6 allows them, RFC 9112 §7 does not)" do
      {";", ";;x=1", ";x=1;", "; ;x=1"}.each do |parameters|
        it "accepts #{parameters.inspect} as shared and refuses it as transfer parameters" do
          shared_parameters?(parameters).should be_true
          transfer_parameters?(parameters).should be_false
        end
      end
    end

    context "whitespace around = (BWS in RFC 9112 §7 only)" do
      {";x =1", ";x= 1", "; x = 1 "}.each do |parameters|
        it "refuses #{parameters.inspect} as shared and accepts it as transfer parameters" do
          shared_parameters?(parameters).should be_false
          transfer_parameters?(parameters).should be_true
        end
      end
    end

    context "just past the boundary: malformed parameters" do
      {";x", ";x=", ";=1", ";x=a b", ";x y=1", %(;x="a), %(;x="a"b), %(;x=a"b"), ";x=1=2", ";x@=1", ";x=é", %(;x="a\u0001"), %(;x="a\\\u0001")}.each do |parameters|
        it "refuses #{parameters.inspect} under both grammars" do
          shared_parameters?(parameters).should be_false
          transfer_parameters?(parameters).should be_false
        end
      end
    end
  end

  describe ".token?" do
    it "accepts a coding name" do
      Amber::Support::FieldList.token?("chunked".to_slice).should be_true
    end

    context "at the boundary: every tchar" do
      it "accepts every tchar alone and all of them together" do
        FIELD_LIST_TCHARS.each_byte do |byte|
          Amber::Support::FieldList.tchar?(byte).should be_true
          Amber::Support::FieldList.token?(Bytes[byte]).should be_true
        end
        Amber::Support::FieldList.token?(FIELD_LIST_TCHARS.to_slice).should be_true
      end
    end

    context "just past the boundary: any other byte, an empty name or a space" do
      it "refuses every byte from 0x00 to 0xFF that is not a tchar" do
        (0_u16..0xFF_u16).each do |code|
          byte = code.to_u8
          next if FIELD_LIST_TCHARS.to_slice.includes?(byte)
          Amber::Support::FieldList.tchar?(byte).should be_false
          Amber::Support::FieldList.token?(Bytes[0x61_u8, byte]).should be_false
        end
      end

      it "refuses an empty name and a name with a space" do
        Amber::Support::FieldList.token?(Bytes.empty).should be_false
        Amber::Support::FieldList.token?("gzip chunked".to_slice).should be_false
      end
    end
  end

  describe ".same_token?" do
    it "finds chunked equal to chunked" do
      Amber::Support::FieldList.same_token?("chunked".to_slice, "chunked").should be_true
    end

    context "at the boundary: any ASCII letter case on either side" do
      {"chunked", "CHUNKED", "Chunked", "cHuNkEd"}.each do |name|
        it "finds #{name.inspect} equal to chunked and CHUNKED" do
          Amber::Support::FieldList.same_token?(name.to_slice, "chunked").should be_true
          Amber::Support::FieldList.same_token?(name.to_slice, "CHUNKED").should be_true
        end
      end
    end

    context "just past the boundary: one byte longer, shorter or different, or a non-letter fold" do
      {"chunkedx", "chunke", "chunkee", "chunked "}.each do |name|
        it "finds #{name.inspect} different from chunked" do
          Amber::Support::FieldList.same_token?(name.to_slice, "chunked").should be_false
        end
      end

      it "folds only ASCII letters" do
        Amber::Support::FieldList.same_token?("[".to_slice, "{").should be_false
        Amber::Support::FieldList.same_token?("\u00C9".to_slice, "\u00E9").should be_false
      end
    end
  end

  describe ".quoted_string_text" do
    it "reads \"abc\" as abc" do
      Amber::Support::FieldList.quoted_string_text(%("abc").to_slice).should eq "abc"
    end

    context "at the boundary: empty, escaped and separator-holding quoted strings" do
      {
        {"\"\"", ""},
        {"\"a\\\"b\"", "a\"b"},
        {"\"\\\\\"", "\\"},
        {"\"\\1\\9\\2\"", "192"},
        {"\"a,b;c\"", "a,b;c"},
      }.each do |quoted, text|
        it "reads #{quoted.inspect} as #{text.inspect}" do
          Amber::Support::FieldList.quoted_string?(quoted.to_slice).should be_true
          Amber::Support::FieldList.quoted_string_text(quoted.to_slice).should eq text
        end
      end
    end

    context "just past the boundary: text that is not one quoted string" do
      {"\"a", "a\"", "\"a\\\"", "\"a\"\"b\""}.each do |text|
        it "is refused by quoted_string? before it can be read: #{text.inspect}" do
          Amber::Support::FieldList.quoted_string?(text.to_slice).should be_false
        end
      end
    end
  end

  describe ".lists?" do
    it "finds close in keep-alive, close" do
      Amber::Support::FieldList.lists?("keep-alive, close", "close").should be_true
    end

    context "at the boundary: an element that is the word" do
      {"x-hop", "X-Hop", "close, x-HOP", "\tx-hop ,", "a, , x-hop", "a;b=\"c,d\", x-hop"}.each do |value|
        it "finds x-hop in #{value.inspect}" do
          Amber::Support::FieldList.lists?(value, "x-hop").should be_true
        end
      end
    end

    context "just past the boundary: no element is the word" do
      {"", ",", "x-hop-not", "x-ho", "x-hop;x=1", "\"x-hop\"", "a;b=\"x-hop\"", "a;b=\", x-hop", "x-hop, a;b=\"c"}.each do |value|
        it "does not find x-hop in #{value.inspect}" do
          Amber::Support::FieldList.lists?(value, "x-hop").should be_false
        end
      end
    end
  end

  describe ".quoted_string?" do
    it "accepts a quoted word" do
      Amber::Support::FieldList.quoted_string?(%("a").to_slice).should be_true
    end

    context "at the boundary: empty, escaped and separator-holding quoted strings" do
      {"\"\"", %("a\\"b"), %("a,b;c"), %("\\\\"), %("\t \u00E9")}.each do |text|
        it "accepts #{text.inspect}" do
          Amber::Support::FieldList.quoted_string?(text.to_slice).should be_true
        end
      end
    end

    context "just past the boundary: unterminated, unescaped or control bytes" do
      {"\"", %("a), %(a"), %("a"b"), %("a\\"), %("a"x), %("\u007F"), %("\u0000")}.each do |text|
        it "refuses #{text.inspect}" do
          Amber::Support::FieldList.quoted_string?(text.to_slice).should be_false
        end
      end
    end
  end
end
