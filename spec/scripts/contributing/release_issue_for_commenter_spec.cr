require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/release_issue_for_commenter"

private def release(connection : ContributingSpec::FakeGithubConnection, login : String, maintainer : Bool = false) : Nil
  Contributing::ReleaseIssueForCommenter.new(12, login, maintainer, connection, IO::Memory.new).perform
end

private def claimed_connection : ContributingSpec::FakeGithubConnection
  connection = ContributingSpec::FakeGithubConnection.new
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
  connection
end

describe Contributing::ReleaseIssueForCommenter do
  it "lets the holder release: unassigns them, removes the label and says the issue is open" do
    connection = claimed_connection
    release(connection, "holder")
    connection.issues_by_number[12_u32].list_of_assignees.should be_empty
    connection.issues_by_number[12_u32].has_label?("claimed").should be_false
    connection.posted_comments_by_number[12_u32].last.should contain "open to anyone"
  end

  it "lets a maintainer release someone else's claim" do
    connection = claimed_connection
    release(connection, "maintainer", maintainer: true)
    connection.issues_by_number[12_u32].list_of_assignees.should be_empty
  end

  it "refuses anyone else and names the holder" do
    connection = claimed_connection
    release(connection, "visitor")
    connection.issues_by_number[12_u32].assigned_to?("holder").should be_true
    connection.posted_comments_by_number[12_u32].last.should contain "only the holder (@holder)"
  end

  it "keeps the label while another holder remains" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder", "helper"], list_of_label_names: ["claimed"])
    release(connection, "helper")
    connection.issues_by_number[12_u32].has_label?("claimed").should be_true
    connection.issues_by_number[12_u32].list_of_assignee_logins.should eq ["holder"]
    connection.posted_comments_by_number[12_u32].last.should eq "Released @helper. This issue remains claimed by @holder."
  end

  it "says there is nothing to release on an unclaimed issue" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    release(connection, "visitor")
    connection.list_of_writes.should eq ["comment #12"]
  end
end
