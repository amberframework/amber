require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/respond_to_issue_comment"

private def respond(connection : ContributingSpec::FakeGithubConnection, comment : Contributing::Github::Comment, on_a_pull_request : Bool = false) : Nil
  Contributing::RespondToIssueComment.new(12, on_a_pull_request, comment, Contributing::ListedMaintainers.new("| @lead | Project lead |\n"), connection, IO::Memory.new).perform
end

private def open_issue_connection : ContributingSpec::FakeGithubConnection
  connection = ContributingSpec::FakeGithubConnection.new
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
  connection
end

describe Contributing::RespondToIssueComment do
  it "claims for a /claim line" do
    connection = open_issue_connection
    respond(connection, ContributingSpec.build_comment("/claim"))
    connection.issues_by_number[12_u32].assigned_to?("contributor").should be_true
  end

  it "releases for a /release line from a listed maintainer" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
    respond(connection, ContributingSpec.build_comment("/release", author_login: "lead"))
    connection.issues_by_number[12_u32].list_of_assignees.should be_empty
  end

  it "does nothing for a bot's comment" do
    connection = open_issue_connection
    respond(connection, ContributingSpec.build_comment("/claim", author_login: "github-actions[bot]", bot: true))
    connection.list_of_writes.should be_empty
  end

  it "does nothing on a pull request" do
    connection = open_issue_connection
    respond(connection, ContributingSpec.build_comment("/claim"), on_a_pull_request: true)
    connection.list_of_writes.should be_empty
  end

  it "does nothing for a comment that only mentions the command" do
    connection = open_issue_connection
    respond(connection, ContributingSpec.build_comment("How do I /claim this?"))
    connection.list_of_writes.should be_empty
  end

  it "keeps the claim when an organization member MAINTAINERS.md does not list comments /release" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
    respond(connection, ContributingSpec.build_comment("/release", author_login: "member", author_association: "MEMBER"))
    connection.issues_by_number[12_u32].assigned_to?("holder").should be_true
  end
end
