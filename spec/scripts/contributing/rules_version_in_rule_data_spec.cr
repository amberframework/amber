require "spec"
require "../../../scripts/contributing/stated_rules_version"
require "../../../scripts/contributing/rules_version_in_rule_data"

describe Contributing::RulesVersionInRuleData do
  it "reads the top-level rules_version, not a rule's indented one" do
    rule_text = "pack: amber/review\nrules_version: 7 # bumped\nrules:\n  - id: x\n    rules_version: 3\n"
    Contributing::RulesVersionInRuleData.new(rule_text).rules_version.should eq 7
  end

  it "accepts version zero in both sources and rejects its negative predecessor" do
    Contributing::RulesVersionInRuleData.new("rules_version: 0").rules_version.should eq 0_u32
    Contributing::StatedRulesVersion.leading_number?("0").should eq 0_u32
    Contributing::RulesVersionInRuleData.new("rules_version: -1").rules_version.should be_nil
    Contributing::StatedRulesVersion.leading_number?("-1").should be_nil
    Contributing::StatedRulesVersion.leading_number?("").should be_nil
  end

  it "reads the largest UInt32 version and rejects one past it or a negative version" do
    Contributing::RulesVersionInRuleData.new("rules_version: 4294967295").rules_version.should eq 4_294_967_295_u32
    Contributing::RulesVersionInRuleData.new("rules_version: 4294967296").rules_version.should be_nil
    Contributing::RulesVersionInRuleData.new("rules_version: -1").rules_version.should be_nil
    Contributing::StatedRulesVersion.leading_number?("4294967295").should eq 4_294_967_295_u32
    Contributing::StatedRulesVersion.leading_number?("4294967296").should be_nil
  end

  it "reads the repository's own rule data" do
    path = File.expand_path("../../../docs/contributing/review_rules.yml", __DIR__)
    Contributing::RulesVersionInRuleData.new(File.read(path)).rules_version.should_not be_nil
  end

  it "gives nil for data with no top-level rules_version" do
    Contributing::RulesVersionInRuleData.new("rules:\n  - rules_version: 3\n").rules_version.should be_nil
  end
end
