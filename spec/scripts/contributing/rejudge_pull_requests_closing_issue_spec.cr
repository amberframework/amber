require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/rejudge_pull_requests_closing_issue"
require "../../../scripts/contributing/respond_to_issue_comment"

# Judges only the two issue gates, so a spec needs no template or rule data.
private def issue_gates_policy : Contributing::RepositoryPolicy
  Contributing::RepositoryPolicy.new("v2-dev", "claimed", "none")
end

# The first number the checks judge in full.
private def first_number_of_the_process : UInt32
  Contributing::CheckPullRequestGates::NEWEST_NUMBER_BEFORE_THE_PROCESS + 1_u32
end

private def add_pull_request(connection : ContributingSpec::FakeGithubConnection, number : UInt32, body : String, author_login : String = "contributor", base_branch : String = "v2-dev") : Nil
  connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
    number: number,
    user: Contributing::Github::User.new(author_login),
    head: Contributing::Github::CommitRef.new("fix/12-#{number}", number.to_s.rjust(40, 'a')),
    base: Contributing::Github::CommitRef.new(base_branch, "c" * 40),
    body: body,
  )
end

private def rejudge(connection : ContributingSpec::FakeGithubConnection, holder_login : String = "contributor") : Contributing::RejudgePullRequestsClosingIssue
  policy = issue_gates_policy
  build_gates = ->(number : UInt32, pull_request : Contributing::Github::PullRequest) do
    Contributing::CheckPullRequestGates.new(
      pull_request_number: number,
      repository: "amberframework/amber",
      connection: connection,
      template_text: "",
      rule_data_text: "",
      security_policy_text: "",
      maintainers_text: "",
      run_url: "https://github.com/amberframework/amber/actions/runs/1",
      sets_statuses: true,
      output: IO::Memory.new,
      policy: policy,
    )
  end
  rejudge = Contributing::RejudgePullRequestsClosingIssue.new(12, holder_login, "amberframework/amber", connection, build_gates, IO::Memory.new, policy)
  rejudge.perform
  rejudge
end

private def issue_claimed_statuses_on(connection : ContributingSpec::FakeGithubConnection, number : UInt32) : Array(Contributing::GateResult)
  sha = connection.pull_requests_by_number[number].head.sha
  connection.list_of_statuses.select { |status| status[0] == sha && status[1].context == Contributing::CheckIssueIsClaimedByAuthor::CONTEXT }.map(&.[1])
end

private def claimed_issue_connection : ContributingSpec::FakeGithubConnection
  connection = ContributingSpec::FakeGithubConnection.new
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
  connection
end

describe Contributing::RejudgePullRequestsClosingIssue do
  it "sets issue-claimed to success on the holder's pull request that closes the issue (golden case)" do
    connection = claimed_issue_connection
    add_pull_request(connection, first_number_of_the_process, "Closes #12.")
    rejudge(connection).list_of_rejudged_numbers.should eq [first_number_of_the_process]
    statuses = issue_claimed_statuses_on(connection, first_number_of_the_process)
    statuses.last.state.should eq Contributing::GateState::Success
    statuses.last.summary.should eq "Every linked issue is claimed by @contributor."
  end

  it "turns a status judged before the claim landed into success" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    add_pull_request(connection, first_number_of_the_process, "Closes #12.")
    rejudge(connection)
    issue_claimed_statuses_on(connection, first_number_of_the_process).last.summary.should start_with "#12 is not claimed"
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
    rejudge(connection)
    issue_claimed_statuses_on(connection, first_number_of_the_process).last.state.should eq Contributing::GateState::Success
  end

  it "judges every one of the holder's pull requests that closes the issue, among other issues" do
    connection = claimed_issue_connection
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
    add_pull_request(connection, first_number_of_the_process, "Closes #12.")
    add_pull_request(connection, first_number_of_the_process + 1, "Closes #13. Fixes #12.")
    rejudge(connection).list_of_rejudged_numbers.sort.should eq [first_number_of_the_process, first_number_of_the_process + 1]
  end

  describe "leaves alone" do
    it "a pull request that only refers to the issue" do
      connection = claimed_issue_connection
      add_pull_request(connection, first_number_of_the_process, "Refs #12.")
      rejudge(connection).list_of_rejudged_numbers.should be_empty
      connection.list_of_statuses.should be_empty
    end

    it "a pull request by someone other than the holder" do
      connection = claimed_issue_connection
      add_pull_request(connection, first_number_of_the_process, "Closes #12.", author_login: "someone-else")
      rejudge(connection).list_of_rejudged_numbers.should be_empty
      connection.list_of_statuses.should be_empty
    end

    it "a pull request to another branch" do
      connection = claimed_issue_connection
      add_pull_request(connection, first_number_of_the_process, "Closes #12.", base_branch: "master")
      rejudge(connection).list_of_rejudged_numbers.should be_empty
      connection.list_of_statuses.should be_empty
    end

    it "a pull request that closes a neighboring issue (#120, #1)" do
      connection = claimed_issue_connection
      add_pull_request(connection, first_number_of_the_process, "Closes #120. Closes #1.")
      rejudge(connection).list_of_rejudged_numbers.should be_empty
    end
  end
end

private def respond(connection : ContributingSpec::FakeGithubConnection, body : String, author_login : String = "contributor") : Contributing::RespondToIssueComment
  response = Contributing::RespondToIssueComment.new(12, false, ContributingSpec.build_comment(body, author_login: author_login), Contributing::ListedMaintainers.new("| @lead | Project lead |\n"), connection, IO::Memory.new)
  response.perform
  response
end

describe "a claim's hand-off to RejudgePullRequestsClosingIssue" do
  it "holds after a /claim that assigns the commenter" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    respond(connection, "/claim").claim_held?.should be_true
  end

  it "holds after a /claim from the issue's holder" do
    respond(claimed_issue_connection, "/claim").claim_held?.should be_true
  end

  it "does not hold after a /claim on an issue someone else holds" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
    respond(connection, "/claim").claim_held?.should be_false
  end

  it "does not hold after a /claim on a closed issue" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, state: "closed")
    respond(connection, "/claim").claim_held?.should be_false
  end

  it "does not hold when GitHub refuses the assignment" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    connection.list_of_logins_github_refuses_to_assign << "contributor"
    respond(connection, "/claim").claim_held?.should be_false
  end

  it "does not hold after a /release" do
    respond(claimed_issue_connection, "/release").claim_held?.should be_false
  end
end
