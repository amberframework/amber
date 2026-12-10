require "spec"
require "./support/fake_github_connection"
require "../../../scripts/contributing/set_statuses_from_recorded_run"

private RUN_HEAD = "a" * 40
private NUMBER   = 1852

private def run_for(head_sha : String = RUN_HEAD) : Contributing::Github::WorkflowRun
  Contributing::Github::WorkflowRun.new(
    id: 7_i64, event: "pull_request", head_sha: head_sha, head_branch: "fix/12-a-fix",
    head_repository: Contributing::Github::Repository.new("newcomer/amber"))
end

private def connection_with_pull_request(head_sha : String = RUN_HEAD, body : String = "", base_branch : String = "v2-dev", state : String = "open") : ContributingSpec::FakeGithubConnection
  connection = ContributingSpec::FakeGithubConnection.new
  connection.pull_requests_by_number[NUMBER] = Contributing::Github::PullRequest.new(
    number: NUMBER,
    user: Contributing::Github::User.new("newcomer"),
    head: Contributing::Github::CommitRef.new("fix/12-a-fix", head_sha, Contributing::Github::Repository.new("newcomer/amber")),
    base: Contributing::Github::CommitRef.new(base_branch, "c" * 40),
    body: body,
    state: state,
    author_association: "FIRST_TIME_CONTRIBUTOR",
  )
  connection.changed_files_by_sha[head_sha] << Contributing::Github::ChangedFile.new("src/amber/router/router.cr")
  connection
end

# A record claiming every check passed, as a pull request that rewrote the
# recording workflow could upload.
private def record_claiming_success(event_action : String = "synchronize") : String
  statuses = Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.map do |context|
    Contributing::RecordedGateResults::RecordedStatus.new(context, "success", "All good.")
  end.to_a
  Contributing::RecordedGateResults.new(NUMBER, RUN_HEAD, event_action, statuses).to_json
end

private def set_statuses(recorded_text : String?, connection : ContributingSpec::FakeGithubConnection, run : Contributing::Github::WorkflowRun = run_for, output : IO = IO::Memory.new) : Nil
  build_gates = ->(number : Int32, pull_request : Contributing::Github::PullRequest) do
    Contributing::CheckPullRequestGates.new(
      pull_request_number: number,
      repository: "amberframework/amber",
      connection: connection,
      template_text: "## Issue\nCloses #<!-- number -->.\n\n## Rules version applied\nreview_rules.yml rules_version: <!-- number -->\n",
      rule_data_text: "rules_version: 5\n",
      security_policy_text: "## Paths that always get a maintainer's review\n\n- `src/amber/pipes/csrf.cr`\n",
      maintainers_text: "| GitHub account | Role |\n|---|---|\n| @maintainer | Maintainer |\n",
      run_url: "https://github.com/amberframework/amber/actions/runs/8",
      sets_statuses: true,
      output: output,
      pull_request_in_event: pull_request,
    )
  end
  Contributing::SetStatusesFromRecordedRun.new(recorded_text, run, "amberframework/amber", connection, build_gates, output).perform
end

describe Contributing::SetStatusesFromRecordedRun do
  it "sets the statuses v2-dev's code judges, not the ones the record claims" do
    connection = connection_with_pull_request(body: "")
    output = IO::Memory.new
    set_statuses(record_claiming_success, connection, output: output)

    connection.newest_status("contributor-process/description").try(&.state).should eq Contributing::GateState::Failure
    connection.list_of_statuses.all? { |status| status[0] == RUN_HEAD }.should be_true
    output.to_s.should contain "Note: the pull request run recorded success for contributor-process/description; v2-dev's code set failure."
  end

  it "sets every status pending first, then the judged result" do
    connection = connection_with_pull_request
    set_statuses(record_claiming_success, connection)
    connection.list_of_statuses.first(5).map { |status| status[1].state }.uniq.should eq [Contributing::GateState::Pending]
    connection.list_of_statuses.size.should eq 10
  end

  it "judges the current head when the pull request moved on past the run's head, so the newest push gets statuses" do
    connection = connection_with_pull_request(head_sha: "b" * 40)
    output = IO::Memory.new
    set_statuses(record_claiming_success, connection, output: output)
    connection.list_of_statuses.size.should eq 10
    connection.list_of_statuses.all? { |status| status[0] == "b" * 40 }.should be_true
    output.to_s.should contain "#1852 moved on to #{"b" * 40} after run 7 judged #{RUN_HEAD}; judging the current head."
  end

  it "sets nothing and raises when the record is refused" do
    connection = connection_with_pull_request
    expect_raises(Contributing::RecordedResultsRefused, "the recorded head") do
      set_statuses(record_claiming_success, connection, run_for(head_sha: "d" * 40))
    end
    connection.list_of_statuses.should be_empty
    connection.list_of_writes.should be_empty
  end

  it "sets nothing when the run recorded no results" do
    connection = connection_with_pull_request
    output = IO::Memory.new
    set_statuses(nil, connection, output: output)
    connection.list_of_statuses.should be_empty
    output.to_s.should eq "Run 7 recorded no results; nothing to set.\n"
  end

  it "greets a first-time contributor's pull request when the record says it was just opened" do
    connection = connection_with_pull_request
    set_statuses(record_claiming_success("opened"), connection)
    connection.posted_comments_by_number[NUMBER].size.should eq 1
    connection.posted_comments_by_number[NUMBER].first.should start_with Contributing::GreetFirstTimePullRequest::MARKER
  end

  it "greets a just-opened pull request that moved on before its run was approved" do
    connection = connection_with_pull_request(head_sha: "b" * 40)
    set_statuses(record_claiming_success("opened"), connection)
    connection.posted_comments_by_number[NUMBER].size.should eq 1
  end

  it "greets no pull request to another branch, whatever its record says" do
    connection = connection_with_pull_request(base_branch: "master")
    output = IO::Memory.new
    set_statuses(record_claiming_success("opened"), connection, output: output)
    connection.list_of_writes.should be_empty
    connection.list_of_statuses.should be_empty
    output.to_s.should contain "#1852 is open and targets master; the greeting is for open pull requests to v2-dev."
  end

  it "greets no closed pull request" do
    connection = connection_with_pull_request(state: "closed")
    set_statuses(record_claiming_success("opened"), connection)
    connection.list_of_writes.should be_empty
  end

  it "greets nobody for a push to a pull request" do
    connection = connection_with_pull_request
    set_statuses(record_claiming_success("synchronize"), connection)
    connection.list_of_writes.should be_empty
  end
end
