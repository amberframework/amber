require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/check_issue_is_linked"

private def check(body : String, issues : Array(Contributing::Github::Issue)) : Contributing::GateResult
  linked = Contributing::LinkedIssuesInDescription.new(Contributing::PullRequestDescription.new(body), "amberframework/amber")
  issues_by_number = {} of UInt32 => Contributing::Github::Issue?
  linked.list_of_issue_numbers.each { |number| issues_by_number[number] = issues.find { |issue| issue.number == number } }
  Contributing::CheckIssueIsLinked.new(linked, issues_by_number).perform
end

describe Contributing::CheckIssueIsLinked do
  it "passes an open issue the description closes" do
    result = check("## Issue\nCloses #12.", [ContributingSpec.build_issue(12)])
    result.passed?.should be_true
    result.summary.should eq "Closes #12."
  end

  it "passes a No issue line with a reason" do
    check("## Issue\nNo issue: a broken link in the README", [] of Contributing::Github::Issue).passed?.should be_true
  end

  it "fails a description that links nothing and says how to link" do
    result = check("## Issue\nSee the discussion.", [] of Contributing::Github::Issue)
    result.state.failure?.should be_true
    result.summary.should contain "Closes #N"
    result.summary.should contain "No issue: <why>"
  end

  it "fails a No issue line with no real reason" do
    check("No issue: n/a", [] of Contributing::Github::Issue).state.failure?.should be_true
  end

  it "fails an issue number that does not exist" do
    check("Closes #404", [] of Contributing::Github::Issue).summary.should contain "#404 does not exist"
  end

  it "fails a number that is a pull request" do
    check("Closes #9", [ContributingSpec.build_issue(9, pull_request: true)]).summary.should contain "#9 is a pull request"
  end

  it "fails a closed issue" do
    check("Closes #7", [ContributingSpec.build_issue(7, state: "closed")]).summary.should contain "#7 is closed"
  end
end
