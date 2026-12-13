require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/check_issue_is_claimed_by_author"

private def check(body : String, issues : Array(Contributing::Github::Issue), author_login : String = "contributor") : Contributing::GateResult
  linked = Contributing::LinkedIssuesInDescription.new(Contributing::PullRequestDescription.new(body), "amberframework/amber")
  issues_by_number = {} of UInt32 => Contributing::Github::Issue?
  linked.list_of_issue_numbers.each { |number| issues_by_number[number] = issues.find { |issue| issue.number == number } }
  Contributing::CheckIssueIsClaimedByAuthor.new(linked, issues_by_number, author_login).perform
end

describe Contributing::CheckIssueIsClaimedByAuthor do
  it "passes when the author holds every linked issue" do
    issues = [ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"]), ContributingSpec.build_issue(13, list_of_assignee_logins: ["helper", "contributor"])]
    check("Closes #12. Fixes #13.", issues).passed?.should be_true
  end

  it "passes a description that states why no issue applies" do
    check("No issue: a broken link in the README", [] of Contributing::Github::Issue).passed?.should be_true
  end

  it "fails an unclaimed issue and says to comment /claim, then /recheck" do
    result = check("Closes #12.", [ContributingSpec.build_issue(12)])
    result.state.failure?.should be_true
    result.summary.should contain "`/claim`"
    result.summary.should contain "`/recheck`"
  end

  it "fails an issue someone else holds and names the holder" do
    result = check("Closes #12.", [ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"])])
    result.state.failure?.should be_true
    result.summary.should contain "@holder"
  end

  it "fails one unclaimed issue among several" do
    issues = [ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"]), ContributingSpec.build_issue(13)]
    check("Closes #12. Closes #13.", issues).summary.should contain "#13 is not claimed"
  end

  it "fails a description with no link and points at the link gate" do
    check("Nothing here.", [] of Contributing::Github::Issue).summary.should contain "issue-linked"
  end
end
