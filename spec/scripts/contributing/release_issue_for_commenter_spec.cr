require "spec"
require "../../../scripts/contributing/dry_run_github_connection"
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
  it "previews consecutive holder removals, reassignment and separate issues without writing to GitHub" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["one", "two"], list_of_label_names: ["claimed"])
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["one"])
    preview = Contributing::DryRunGithubConnection.new(connection, IO::Memory.new)
    preview.release_assignee(12, "one").should eq ["two"]
    preview.release_assignee(13, "one").should be_empty
    preview.release_assignee(12, "two").should be_empty
    preview.add_assignee(12, "one").should be_true
    preview.add_assignee(12, "three").should be_true
    preview.release_assignee(12, "one").should eq ["three"]
    output = IO::Memory.new
    fresh_preview = Contributing::DryRunGithubConnection.new(connection, output)
    Contributing::ReleaseIssueForCommenter.new(12, "maintainer", true, fresh_preview, output).perform
    output.to_s.should contain "would remove the label `claimed` from #12"
    output.to_s.should contain "Released @one, @two. This issue is open to anyone"
    connection.issue(12).list_of_assignee_logins.should eq ["one", "two"]
    connection.issue(12).has_label?("claimed").should be_true
    connection.list_of_writes.should be_empty
  end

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

# Simulate GitHub assigning the reserved issue between the initial read
# and the maintainer's confirmation, independently of the writer.
private class AssignmentDuringConfirmation < ContributingSpec::FakeGithubConnection
  def confirmed_assignee_logins(number : UInt32) : Array(String)
    issues_by_number[number] = ContributingSpec.build_issue(number, list_of_assignee_logins: ["new-holder"], list_of_label_names: ["claimed"])
    issues_by_number[number].list_of_assignee_logins
  end
end

describe "maintainer release of a reservation" do
  it "keeps a holder who arrives during confirmation and permits their later release" do
    connection = AssignmentDuringConfirmation.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_label_names: ["claimed"])
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_true
    action = Contributing::ReleaseIssueForCommenter.new(12, "maintainer", true, connection, IO::Memory.new)
    action.change_attempted?.should be_false
    action.perform
    connection.issue(12).list_of_assignee_logins.should eq ["new-holder"]
    connection.issue(12).has_label?("claimed").should be_true
    action.change_attempted?.should be_false
    connection.list_of_writes.should eq ["comment #12"]
    connection.posted_comments_by_number[12_u32].last.should eq "@maintainer, the assignment changed during confirmation. The claim remains in place. Check the current holders before retrying."

    release(connection, "new-holder")
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_false
  end
end
