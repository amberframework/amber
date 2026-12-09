require "spec"
require "yaml"

# The boundary rules block a merge from rules version 8 (the project lead's
# ruling, 2026-12-09). Each must be `enforced`, carry no
# `becomes_enforced_when`, and say rules version 8 or later.
private BLOCKING_BOUNDARY_RULE_IDS = %w[
  amber-review/boundary-smallest-valid
  amber-review/boundary-largest-valid
  amber-review/boundary-below-smallest
  amber-review/boundary-above-largest
  amber-review/specific-error-asserted
  amber-review/operation-breaking-boundaries-first
]

private FIRST_BLOCKING_RULES_VERSION = 8

private RULE_DATA_PATH = File.expand_path("../../../docs/contributing/review_rules.yml", __DIR__)

# Each problem that keeps a boundary rule in *rule_data* from blocking, one line each.
private def list_of_non_blocking_boundary_rules(rule_data : String) : Array(String)
  list_of_rules = YAML.parse(rule_data)["rules"].as_a
  BLOCKING_BOUNDARY_RULE_IDS.compact_map do |id|
    rule = list_of_rules.find { |candidate| candidate["id"].as_s == id }
    next "#{id}: missing" unless rule
    enforced_from = rule["enforced_from"]?.try(&.as_s?)
    next "#{id}: enforced_from is #{enforced_from.inspect}" unless enforced_from == "enforced"
    next "#{id}: still has becomes_enforced_when" if rule["becomes_enforced_when"]?
    rule_version = rule["rules_version"]?.try(&.as_i?) || 0
    next "#{id}: rules_version #{rule_version} is before #{FIRST_BLOCKING_RULES_VERSION}" if rule_version < FIRST_BLOCKING_RULES_VERSION
    nil
  end
end

private def rule_data_with(enforced_from : String = "enforced", rules_version : Int32 = 8, extra : String = "") : String
  String.build do |text|
    text << "rules_version: 8\nrules:\n"
    BLOCKING_BOUNDARY_RULE_IDS.each do |id|
      text << "  - id: " << id << "\n"
      text << "    rules_version: " << rules_version << "\n"
      text << "    enforced_from: " << enforced_from << "\n"
      text << extra
    end
  end
end

describe "the boundary rules in docs/contributing/review_rules.yml" do
  it "are all blocking in the repository's own rule data" do
    list_of_non_blocking_boundary_rules(File.read(RULE_DATA_PATH)).should eq [] of String
  end

  it "are at a top-level rules_version of 8 or later" do
    YAML.parse(File.read(RULE_DATA_PATH))["rules_version"].as_i.should be >= FIRST_BLOCKING_RULES_VERSION
  end

  context "at the boundary: every rule enforced at rules version 8" do
    it "reports no problem" do
      list_of_non_blocking_boundary_rules(rule_data_with).should eq [] of String
    end
  end

  context "just past the boundary: a rule at rules version 7" do
    it "names each rule and its version" do
      list_of_non_blocking_boundary_rules(rule_data_with(rules_version: 7)).should eq(
        BLOCKING_BOUNDARY_RULE_IDS.map { |id| "#{id}: rules_version 7 is before 8" })
    end
  end

  context "just past the boundary: a rule still advisory" do
    it "names each rule and its enforced_from" do
      list_of_non_blocking_boundary_rules(rule_data_with(enforced_from: "advisory")).should eq(
        BLOCKING_BOUNDARY_RULE_IDS.map { |id| %(#{id}: enforced_from is "advisory") })
    end
  end

  it "reports a rule that is enforced but keeps a switch date" do
    rule_data_with_switch_date = rule_data_with(extra: "    becomes_enforced_when: \"one release after the rules land\"\n")
    list_of_non_blocking_boundary_rules(rule_data_with_switch_date).first.should eq "amber-review/boundary-smallest-valid: still has becomes_enforced_when"
  end

  it "reports a rule that is missing" do
    list_of_non_blocking_boundary_rules("rules_version: 8\nrules: []\n").should eq(
      BLOCKING_BOUNDARY_RULE_IDS.map { |id| "#{id}: missing" })
  end
end
