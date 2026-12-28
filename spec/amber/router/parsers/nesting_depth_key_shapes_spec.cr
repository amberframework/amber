require "../../../spec_helper"

# `max_nesting_depth` holds for every shape of key a parser splits. A key
# with dots and only one of the two bracket characters is split on its dots,
# so its dot-separated parts count toward the depth.
private def limits_with_depth(depth : UInt16) : Amber::Configuration::ParamsConfig
  limits = Amber::Configuration::ParamsConfig.new
  limits.max_nesting_depth = depth
  limits
end

private def deep_dotted(part_count : Int32) : String
  (0...part_count).map { |index| "p#{index}" }.join('.')
end

describe "max_nesting_depth across key shapes" do
  list_of_deep_keys = {
    "dots with an unmatched `[`"      => "#{deep_dotted(10)}[x",
    "dots with an unmatched `]`"      => "#{deep_dotted(10)}]x",
    "dots ending in an unmatched `[`" => "#{deep_dotted(10)}[",
    "dots after an unmatched `[`"     => "a[#{deep_dotted(10)}",
    "dots after an unmatched `]`"     => "a]#{deep_dotted(10)}",
    "dots only"                       => deep_dotted(10),
    "brackets only"                   => "a" + "[b]" * 9,
  }

  list_of_deep_keys.each do |shape, key|
    it "rejects a key deeper than the limit: #{shape}" do
      limits = limits_with_depth(4)

      error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
        Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("#{URI.encode_www_form(key)}=1"), limits)
      end
      error.limit_name.should eq "max_nesting_depth"

      error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
        Amber::Schema::Parser::QueryParser.parse_params_to_nested(HTTP::Params.parse("#{URI.encode_www_form(key)}=1"), limits)
      end
      error.limit_name.should eq "max_nesting_depth"

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
        Amber::Router::Parsers::ParamBudget.new(limits).check_key_shape!(key)
      end
    end
  end

  it "never builds a structure deeper than the limit, whatever the key" do
    limits = limits_with_depth(4)
    fragments = ["a", ".", "[", "]", "b.c", "[d]", "[", "x]"]
    random = Random.new(20261207)

    2_000.times do
      key = String.build { |io| random.rand(1..12).times { io << fragments.sample(random) } }
      [Amber::Schema::Parser::JSONParser, Amber::Schema::Parser::QueryParser].each do |parser|
        parsed = begin
          if parser == Amber::Schema::Parser::JSONParser
            Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params{key => "1"}, limits)
          else
            Amber::Schema::Parser::QueryParser.parse_params_to_nested(HTTP::Params{key => "1"}, limits)
          end
        rescue Amber::Exceptions::ParameterLimitExceeded
          next
        end
        depth_of(JSON::Any.new(parsed)).should be <= 4
      end
    end
  end

  it "treats a key made only of brackets as a plain key in both parsers" do
    limits = limits_with_depth(4)
    ["[", "]", "[]", "][", "[[]]"].each do |key|
      Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params{key => "1"}, limits)
      Amber::Schema::Parser::QueryParser.parse_params_to_nested(HTTP::Params{key => "1"}, limits)
    end
  end

  it "accepts keys at the limit in each shape" do
    limits = limits_with_depth(4)
    ["a.b.c.d", "a[b][c][d]", "a.b.c[x", "user[first.name.with.dots]", "a.b[c]"].each do |key|
      Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params{key => "1"}, limits)
      Amber::Schema::Parser::QueryParser.parse_params_to_nested(HTTP::Params{key => "1"}, limits)
    end
  end
end

# Levels of objects and arrays above the innermost value.
private def depth_of(value : JSON::Any) : Int32
  if hash = value.as_h?
    1 + (hash.values.max_of? { |child| depth_of(child) } || 0)
  elsif array = value.as_a?
    1 + (array.max_of? { |child| depth_of(child) } || 0)
  else
    0
  end
end
