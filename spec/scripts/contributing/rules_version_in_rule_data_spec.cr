require "spec"
require "../../../scripts/contributing/rules_version_in_rule_data"

describe Contributing::RulesVersionInRuleData do
  it "reads the top-level rules_version, not a rule's indented one" do
    data = "pack: amber/review\nrules_version: 7 # bumped\nrules:\n  - id: x\n    rules_version: 3\n"
    Contributing::RulesVersionInRuleData.new(data).rules_version.should eq 7
  end

  it "reads the repository's own rule data" do
    path = File.expand_path("../../../docs/contributing/review_rules.yml", __DIR__)
    Contributing::RulesVersionInRuleData.new(File.read(path)).rules_version.should_not be_nil
  end

  it "gives nil for data with no top-level rules_version" do
    Contributing::RulesVersionInRuleData.new("rules:\n  - rules_version: 3\n").rules_version.should be_nil
  end
end
