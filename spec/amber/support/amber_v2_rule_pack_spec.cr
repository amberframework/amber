require "yaml"
require "mica/regex"
require "../../spec_helper"

private struct AmberV2RulePackCheck
  include YAML::Serializable

  getter kind : String
  getter pattern : String
end

private struct AmberV2RulePackEntry
  include YAML::Serializable

  getter id : String
  getter check : AmberV2RulePackCheck
end

private struct AmberV2RulePackDocument
  include YAML::Serializable

  getter rules : Array(AmberV2RulePackEntry)
end

private def load_amber_v2_rule_patterns : Hash(String, String)
  pack_path = File.expand_path("../../../.amber-lsp/packs/amber_v2.yml", __DIR__)
  document = AmberV2RulePackDocument.from_yaml(File.read(pack_path))
  patterns = {} of String => String
  document.rules.each do |rule|
    patterns[rule.id] = rule.check.pattern if rule.check.kind == "line_regex"
  end
  patterns
end

private def assert_pack_pattern(patterns : Hash(String, String), rule_id : String, line : String, expected : Bool) : Nil
  source = patterns[rule_id]
  Regex.new(source).matches?(line).should eq(expected)
  mica = Mica::Regex::Expression.new(source, compile_limits: Mica::Regex::CompileLimits::TRUSTED_PATTERN)
  (!mica.match(line, limits: Mica::Regex::SearchLimits::REQUEST).nil?).should eq(expected)
end

describe ".amber-lsp/packs/amber_v2.yml" do
  patterns = load_amber_v2_rule_patterns

  it "matches forbidden V2 patterns inside standard statements on both PCRE2 and Mica" do
    assert_pack_pattern(patterns, "amber/models-inherit-grant", "class User < Granite::Base", true)
    assert_pack_pattern(patterns, "amber/security-headers-pipe", "  plug Amber::Pipe::SecureHeaders.new", true)
    assert_pack_pattern(patterns, "amber/views-are-ecr", "  render \"users/index.slang\"", true)
    assert_pack_pattern(patterns, "amber/json-perimeter", "  payload = JSON.parse(body)", true)
    assert_pack_pattern(patterns, "amber/narrow-nil", "  user = current_user.not_nil!", true)
  end

  context "at the boundary: statements starting directly with the forbidden token" do
    it "matches indented, unindented, and interpolated statements starting with the forbidden token" do
      assert_pack_pattern(patterns, "amber/models-inherit-grant", "  Granite::Base.all", true)
      assert_pack_pattern(patterns, "amber/models-inherit-grant", "Granite::Base.all", true)
      assert_pack_pattern(patterns, "amber/security-headers-pipe", "  Amber::Pipe::SecureHeaders.new", true)
      assert_pack_pattern(patterns, "amber/views-are-ecr", "  \".slang\"", true)
      assert_pack_pattern(patterns, "amber/json-perimeter", "  JSON.parse(body)", true)
      assert_pack_pattern(patterns, "amber/json-perimeter", "  JSON::Any.new(1)", true)
      assert_pack_pattern(patterns, "amber/json-perimeter", "  .as_s", true)
      assert_pack_pattern(patterns, "amber/narrow-nil", "  .not_nil!", true)
      assert_pack_pattern(patterns, "amber/narrow-nil", "  \"\#{user.not_nil!}\"", true)
    end
  end

  context "just past the boundary: full-line and inline Crystal comments" do
    it "does not match forbidden tokens inside comments" do
      assert_pack_pattern(patterns, "amber/models-inherit-grant", "  # Granite::Base.all", false)
      assert_pack_pattern(patterns, "amber/models-inherit-grant", "# Granite::Base.all", false)
      assert_pack_pattern(patterns, "amber/models-inherit-grant", "  x = 1 # Granite::Base.all", false)
      assert_pack_pattern(patterns, "amber/security-headers-pipe", "  # Amber::Pipe::SecureHeaders.new", false)
      assert_pack_pattern(patterns, "amber/views-are-ecr", "  # render \"index.slang\"", false)
      assert_pack_pattern(patterns, "amber/views-are-ecr", "  render \"index.ecr\" # replaced .slang\"", false)
      assert_pack_pattern(patterns, "amber/json-perimeter", "  # JSON.parse(body)", false)
      assert_pack_pattern(patterns, "amber/json-perimeter", "  x = 1 # JSON.parse(body)", false)
      assert_pack_pattern(patterns, "amber/narrow-nil", "  # user.not_nil!", false)
      assert_pack_pattern(patterns, "amber/narrow-nil", "  user = nil # avoid .not_nil!", false)
      assert_pack_pattern(patterns, "amber/narrow-nil", "  \#{user.not_nil!}", false)
    end
  end
end
