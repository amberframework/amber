require "spec"
require "yaml"

private CITATION_WORKFLOW = File.expand_path("../../../.github/workflows/citations-match-head.yml", __DIR__)
private CITATION_RULES    = File.expand_path("../../../docs/contributing/review_rules.yml", __DIR__)

describe "amber-review/citations-match-head" do
  it "blocks at version 11 and names the program that checks the head" do
    rules = YAML.parse(File.read(CITATION_RULES))
    rules["rules_version"].as_i64.should be >= 11
    rule = rules["rules"].as_a.find { |candidate| candidate["id"].as_s == "amber-review/citations-match-head" }
    raise "Missing citations-match-head rule" unless rule
    rule["rules_version"].as_i64.should be >= 11
    rule["enforced_from"].as_s.should eq "enforced"
    rule["becomes_enforced_when"]?.should be_nil
    rule["review_severity"].as_s.should eq "MAJOR"
    rule["check"]["program"].as_s.should eq "check_cited_lines"
  end

  it "checks description edits and new commits with a read-only, pinned base build before checking out the head" do
    workflow = YAML.parse(File.read(CITATION_WORKFLOW))
    events = workflow["on"]["pull_request"]
    events["branches"].as_a.map(&.as_s).should eq ["v2-dev"]
    events["types"].as_a.map(&.as_s).should eq %w[opened edited synchronize reopened ready_for_review]
    workflow["permissions"].as_h.size.should eq 1
    workflow["permissions"]["contents"].as_s.should eq "read"
    job = workflow["jobs"]["citations-match-head"]
    job["permissions"]?.should be_nil
    steps = job["steps"].as_a
    base, build, head, check = steps
    steps.size.should eq 4
    {base, head}.each do |checkout|
      checkout["uses"].as_s.should match(/\Aactions\/checkout@[0-9a-f]{40}\z/)
      checkout["with"]["persist-credentials"].as_bool.should be_false
    end
    base["with"]["ref"].as_s.should eq "${{ github.event.pull_request.base.sha || github.sha }}"
    base["with"]["path"].as_s.should eq "trusted"
    build["working-directory"].as_s.should eq "trusted"
    build["run"].as_s.should contain "crystal build scripts/contributing/bin/check_cited_lines.cr"
    head["with"]["ref"].as_s.should eq "${{ github.event.pull_request.head.sha || github.sha }}"
    head["with"]["path"].as_s.should eq "head"
    head["with"]["fetch-depth"].as_i64.should eq 0
    check["run"].as_s.should_not contain "${{"
    File.read(CITATION_WORKFLOW).downcase.should_not contain "token"
  end
end
