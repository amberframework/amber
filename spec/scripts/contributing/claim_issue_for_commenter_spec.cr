require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/claim_issue_for_commenter"

private def claim(connection : ContributingSpec::FakeGithubConnection, login : String = "contributor") : Nil
  Contributing::ClaimIssueForCommenter.new(12, login, connection, IO::Memory.new).perform
end

describe Contributing::ClaimIssueForCommenter do
  it "assigns the commenter, adds the claimed label and replies with the next step and the lapse rule" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    claim(connection)

    issue = connection.issues_by_number[12_u32]
    issue.assigned_to?("contributor").should be_true
    issue.has_label?("claimed").should be_true
    reply = connection.posted_comments_by_number[12_u32].last
    reply.should contain "@contributor now holds this issue"
    reply.should contain "Closes #12"
    reply.should contain "7 days"
    reply.should contain "/release"
  end

  it "refuses politely when someone else holds the issue, names them, and changes nothing" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
    claim(connection)

    connection.issues_by_number[12_u32].assigned_to?("contributor").should be_false
    connection.list_of_writes.should eq ["comment #12"]
    connection.posted_comments_by_number[12_u32].last.should contain "already claimed by @holder"
  end

  it "refuses a closed issue" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, state: "closed")
    claim(connection)
    connection.list_of_writes.should eq ["comment #12"]
    connection.posted_comments_by_number[12_u32].last.should contain "closed"
  end

  it "refuses an issue labeled claimed with no assignee" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_label_names: ["claimed"])
    claim(connection)
    connection.list_of_writes.should eq ["comment #12"]
  end

  it "tells the holder they already hold it, without assigning twice" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
    claim(connection)
    connection.list_of_writes.should eq ["comment #12"]
    connection.posted_comments_by_number[12_u32].last.should contain "already hold"
  end

  it "records nothing when GitHub will not assign the commenter, and says so" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    connection.list_of_logins_github_refuses_to_assign << "contributor"
    claim(connection)
    connection.issues_by_number[12_u32].has_label?("claimed").should be_false
    connection.posted_comments_by_number[12_u32].last.should contain "did not accept"
  end
end
