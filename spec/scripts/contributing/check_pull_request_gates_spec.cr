require "spec"
require "./support/fake_github_connection"
require "../../../scripts/contributing/check_pull_request_gates"

private def template_text : String
  "## Issue\nCloses #<!-- number -->.\n\n## What\n<!-- what -->\n\n## Rules version applied\nreview_rules.yml rules_version: <!-- number -->\n"
end

private def head_sha : String
  "a" * 40
end

private def connection_with_pull_request(body : String, base_branch : String = "v2-dev") : ContributingSpec::FakeGithubConnection
  connection = ContributingSpec::FakeGithubConnection.new
  connection.pull_requests_by_number[99] = Contributing::Github::PullRequest.new(
    number: 99,
    user: Contributing::Github::User.new("contributor"),
    head: Contributing::Github::CommitRef.new("fix/12-short-name", head_sha),
    base: Contributing::Github::CommitRef.new(base_branch, "c" * 40),
    body: body,
  )
  connection.issues_by_number[12] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
  connection.changed_files_by_number[99] << Contributing::Github::ChangedFile.new("src/amber/router/router.cr")
  connection
end

private def run_gates(connection : ContributingSpec::FakeGithubConnection, sets_statuses : Bool = true) : Contributing::CheckPullRequestGates
  gates = Contributing::CheckPullRequestGates.new(
    pull_request_number: 99,
    repository: "amberframework/amber",
    connection: connection,
    template_text: template_text,
    rule_data_text: "rules_version: 5\n",
    security_policy_text: "## Paths that always get a maintainer's review\n\n- `src/amber/pipes/csrf.cr`\n",
    maintainers_text: "| GitHub account | Role |\n|---|---|\n| @maintainer | Maintainer |\n",
    run_url: "https://github.com/amberframework/amber/actions/runs/1",
    sets_statuses: sets_statuses,
    output: IO::Memory.new,
  )
  gates.perform
  gates
end

private def ready_comment : Contributing::Github::Comment
  ContributingSpec.build_comment("pre-review result\nRules version: 5\nHead: #{"a" * 40}; base v2-dev at #{"c" * 40}\nVerdict: READY")
end

describe Contributing::CheckPullRequestGates do
  it "passes all five gates for a complete pull request and sets each as a status on the head" do
    connection = connection_with_pull_request("## Issue\nCloses #12.\n\n## What\nNone\n\n## Rules version applied\nreview_rules.yml rules_version: 5\n")
    connection.comments_by_number[99] << ready_comment
    gates = run_gates(connection)

    gates.list_of_results.map(&.passed?).should eq [true, true, true, true, true]
    Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.each do |context|
      connection.newest_status(context).try(&.state).should eq Contributing::GateState::Success
    end
    connection.list_of_statuses.all? { |status| status[0] == head_sha }.should be_true
  end

  it "sets every status to pending before judging, so a run that stops leaves the merge blocked" do
    connection = connection_with_pull_request("")
    run_gates(connection)
    connection.list_of_statuses.first(5).map { |status| status[1].state }.uniq.should eq [Contributing::GateState::Pending]
  end

  it "fails the description, link and claim gates for an empty description" do
    gates = run_gates(connection_with_pull_request(""))
    gates.list_of_results.first(3).map(&.passed?).should eq [false, false, false]
  end

  it "judges a pull request to another branch not at all" do
    connection = connection_with_pull_request("", base_branch: "master")
    run_gates(connection).list_of_results.should be_empty
    connection.list_of_statuses.should be_empty
  end

  it "only prints when told not to set statuses" do
    connection = connection_with_pull_request("")
    run_gates(connection, sets_statuses: false).list_of_results.size.should eq 5
    connection.list_of_statuses.should be_empty
  end

  it "passes the maintainer gate on a listed maintainer's approval of the head" do
    connection = connection_with_pull_request("## Issue\nCloses #12.\n")
    connection.changed_files_by_number[99] << Contributing::Github::ChangedFile.new("src/amber/pipes/csrf.cr")
    connection.reviews_by_number[99] << Contributing::Github::Review.new("APPROVED", Contributing::Github::User.new("maintainer"), head_sha)
    run_gates(connection).list_of_results.last.passed?.should be_true
  end
end
