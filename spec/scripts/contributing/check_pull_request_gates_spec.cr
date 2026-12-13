require "spec"
require "../../../scripts/contributing/github/event"
require "../../../scripts/contributing/commands_in_comment"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/check_pull_request_gates"

private def template_text : String
  "## Issue\nCloses #<!-- number -->.\n\n## What\n<!-- what -->\n\n## Rules version applied\nreview_rules.yml rules_version: <!-- number -->\n"
end

private def head_sha : String
  "a" * 40
end

# A repository whose pull request gets a force-push, to a commit that changes
# only a README, right after the gates read its head.
private class ConnectionWithAPushDuringTheRun < ContributingSpec::FakeGithubConnection
  def pull_request(number : UInt32) : Contributing::Github::PullRequest
    pull_request_before_the_push = super
    pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
      number: number,
      user: pull_request_before_the_push.user,
      head: Contributing::Github::CommitRef.new("fix/12-short-name", "b" * 40),
      base: pull_request_before_the_push.base,
      body: pull_request_before_the_push.body,
    )
    pull_request_before_the_push
  end
end

# A repository whose API stops answering reads, as when the hourly allowance
# runs out.
private class ConnectionThatFailsToReadThePullRequest < ContributingSpec::FakeGithubConnection
  def pull_request(number : UInt32) : Contributing::Github::PullRequest
    raise Contributing::GithubRequestFailed.new(403, "GET pull request #{number} answered 403")
  end
end

# The first number the checks judge in full.
private def first_number_of_the_process : UInt32
  Contributing::CheckPullRequestGates::NEWEST_NUMBER_BEFORE_THE_PROCESS + 1_u32
end

private def complete_description : String
  "## Issue\nCloses #12.\n\n## What\nNone\n\n## Rules version applied\nreview_rules.yml rules_version: 5\n"
end

private def add_pull_request_on_the_same_head(connection : ContributingSpec::FakeGithubConnection, number : UInt32, body : String) : Nil
  connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
    number: number,
    user: Contributing::Github::User.new("contributor"),
    head: Contributing::Github::CommitRef.new("copy-#{number}", head_sha),
    base: Contributing::Github::CommitRef.new("v2-dev", "c" * 40),
    body: body,
  )
  connection.comments_by_number[number] << ready_comment
end

private def connection_with_pull_request(body : String, base_branch : String = "v2-dev", pull_request_number : UInt32 = first_number_of_the_process, connection : ContributingSpec::FakeGithubConnection = ContributingSpec::FakeGithubConnection.new) : ContributingSpec::FakeGithubConnection
  connection.pull_requests_by_number[pull_request_number] = Contributing::Github::PullRequest.new(
    number: pull_request_number,
    user: Contributing::Github::User.new("contributor"),
    head: Contributing::Github::CommitRef.new("fix/12-short-name", head_sha),
    base: Contributing::Github::CommitRef.new(base_branch, "c" * 40),
    body: body,
  )
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
  connection.changed_files_by_sha[head_sha] << Contributing::Github::ChangedFile.new("src/amber/router/router.cr")
  connection
end

private def run_gates(connection : ContributingSpec::FakeGithubConnection, sets_statuses : Bool = true, pull_request_number : UInt32 = first_number_of_the_process, pull_request_in_event : Contributing::Github::PullRequest? = nil) : Contributing::CheckPullRequestGates
  gates = Contributing::CheckPullRequestGates.new(
    pull_request_number: pull_request_number,
    repository: "amberframework/amber",
    connection: connection,
    template_text: template_text,
    rule_data_text: "rules_version: 5\n",
    security_policy_text: "## Paths that always get a maintainer's review\n\n- `src/amber/pipes/csrf.cr`, `docs/guides/**`\n",
    maintainers_text: "| GitHub account | Role |\n|---|---|\n| @maintainer | Maintainer |\n",
    run_url: "https://github.com/amberframework/amber/actions/runs/1",
    sets_statuses: sets_statuses,
    output: IO::Memory.new,
    pull_request_in_event: pull_request_in_event,
  )
  gates.perform
  gates
end

private def ready_comment : Contributing::Github::Comment
  ContributingSpec.build_comment("pre-review result\nRules version: 5\nHead: #{"a" * 40}; base v2-dev at #{"c" * 40}\nVerdict: READY")
end

describe Contributing::CheckPullRequestGates do
  it "passes all five gates for a complete pull request and sets each as a status on the head" do
    connection = connection_with_pull_request(complete_description)
    connection.comments_by_number[first_number_of_the_process] << ready_comment
    gates = run_gates(connection)

    gates.list_of_results.map(&.passed?).should eq [true, true, true, true, true]
    Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.each do |context|
      connection.newest_status(context).try(&.state).should eq Contributing::GateState::Success
    end
    connection.list_of_statuses.all? { |status| status[0] == head_sha }.should be_true
  end

  it "sets every status to pending before judging, so a run that stops shows no old answer" do
    connection = connection_with_pull_request("")
    run_gates(connection)
    connection.list_of_statuses.first(5).map(&.[1].state).uniq!.should eq [Contributing::GateState::Pending]
  end

  it "sets the event's head to pending before the first read, so a failed read leaves no old answer" do
    connection = connection_with_pull_request(complete_description, connection: ConnectionThatFailsToReadThePullRequest.new)
    pull_request_in_event = connection.pull_requests_by_number[first_number_of_the_process]
    expect_raises(Contributing::GithubRequestFailed, "answered 403") do
      run_gates(connection, pull_request_in_event: pull_request_in_event)
    end
    connection.list_of_statuses.map { |status| {status[0], status[1].context, status[1].state} }.should eq(
      Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.map { |context| {head_sha, context, Contributing::GateState::Pending} }.to_a)
  end

  it "sets pending once when the event's head is still the head, and on the new head after a push" do
    connection = connection_with_pull_request(complete_description)
    pull_request_in_event = connection.pull_requests_by_number[first_number_of_the_process]
    run_gates(connection, pull_request_in_event: pull_request_in_event)
    connection.list_of_statuses.count(&.[1].state.pending?).should eq 5

    connection = connection_with_pull_request(complete_description)
    older_pull_request_in_event = Contributing::Github::PullRequest.new(
      number: first_number_of_the_process,
      user: pull_request_in_event.user,
      head: Contributing::Github::CommitRef.new("fix/12-short-name", "b" * 40),
      base: pull_request_in_event.base,
    )
    run_gates(connection, pull_request_in_event: older_pull_request_in_event)
    list_of_pending_shas = connection.list_of_statuses.select(&.[1].state.pending?).map(&.[0])
    list_of_pending_shas.should eq ["b" * 40] * 5 + [head_sha] * 5
  end

  {301, 404, 410}.each do |status_code|
    it "says in plain words that a linked issue is not here when GitHub answers #{status_code}" do
      connection = connection_with_pull_request(complete_description)
      connection.failing_status_codes_by_issue_number[12] = status_code
      run_gates(connection)
      status = connection.newest_status(Contributing::CheckIssueIsLinked::CONTEXT)
      status.try(&.state).should eq Contributing::GateState::Failure
      status.try(&.status_description).should eq "#12 does not exist in this repository (it may have been moved or deleted): link the issue this pull request fixes."
    end
  end

  it "raises on any other answer for a linked issue, and leaves the statuses pending" do
    connection = connection_with_pull_request(complete_description)
    connection.failing_status_codes_by_issue_number[12] = 502
    expect_raises(Contributing::GithubRequestFailed, "answered 502") { run_gates(connection) }
    connection.newest_status(Contributing::CheckIssueIsLinked::CONTEXT).try(&.state).should eq Contributing::GateState::Pending
    connection.newest_status(Contributing::CheckIssueIsLinked::CONTEXT).try(&.summary).should eq "Checking... If this stays, comment /recheck on the pull request."
  end

  it "fails the description, link and claim gates for an empty description" do
    gates = run_gates(connection_with_pull_request(""))
    gates.list_of_results.first(3).map(&.passed?).should eq [false, false, false]
  end

  it "judges a pull request to another branch not at all" do
    connection = connection_with_pull_request("", base_branch: "master")
    pull_request_in_event = connection.pull_requests_by_number[first_number_of_the_process]
    run_gates(connection, pull_request_in_event: pull_request_in_event).list_of_results.should be_empty
    connection.list_of_statuses.should be_empty
  end

  it "only prints when told not to set statuses" do
    connection = connection_with_pull_request("")
    run_gates(connection, sets_statuses: false).list_of_results.size.should eq 5
    connection.list_of_statuses.should be_empty
  end

  it "passes the maintainer gate on a listed maintainer's approval of the head" do
    connection = connection_with_pull_request("## Issue\nCloses #12.\n")
    connection.changed_files_by_sha[head_sha] << Contributing::Github::ChangedFile.new("src/amber/pipes/csrf.cr")
    connection.reviews_by_number[first_number_of_the_process] << Contributing::Github::Review.new("APPROVED", Contributing::Github::User.new("maintainer"), head_sha)
    run_gates(connection).list_of_results.last.passed?.should be_true
  end

  it "judges the files of the commit it sets statuses on, when a push replaces the head during the run" do
    connection = connection_with_pull_request(complete_description, connection: ConnectionWithAPushDuringTheRun.new)
    connection.changed_files_by_sha[head_sha] << Contributing::Github::ChangedFile.new("src/amber/pipes/csrf.cr")
    connection.changed_files_by_sha["b" * 40] << Contributing::Github::ChangedFile.new("README.md")
    run_gates(connection)
    connection.newest_status(Contributing::CheckAlwaysReviewedPathsAreApproved::CONTEXT).try(&.state).should eq Contributing::GateState::Failure
    connection.list_of_statuses.all? { |status| status[0] == head_sha }.should be_true
  end

  it "reads all 10 linked issues, and none of 11" do
    ten_issues = (101..110).map { |number| "Closes ##{number}" }.join('\n')
    connection = connection_with_pull_request(ten_issues)
    run_gates(connection)
    connection.list_of_issue_numbers_read.size.should eq 10

    connection = connection_with_pull_request("#{ten_issues}\nCloses #111")
    gates = run_gates(connection)
    connection.list_of_issue_numbers_read.should be_empty
    gates.list_of_results[1].summary.should contain "more than 10 issues"
    gates.list_of_results[2].state.failure?.should be_true
  end

  context "when open pull requests share the head commit" do
    it "fails a gate another one fails, naming it" do
      connection = connection_with_pull_request(complete_description)
      connection.comments_by_number[first_number_of_the_process] << ready_comment
      add_pull_request_on_the_same_head(connection, first_number_of_the_process + 1, "")
      gates = run_gates(connection)
      gates.list_of_results.map(&.passed?).should eq [false, false, false, true, true]
      gates.list_of_results.first.summary.should contain "##{first_number_of_the_process + 1} has the same head commit"
    end

    it "gives the same answer when the run is the other pull request's" do
      connection = connection_with_pull_request("")
      connection.comments_by_number[first_number_of_the_process] << ready_comment
      add_pull_request_on_the_same_head(connection, first_number_of_the_process + 1, complete_description)
      gates = run_gates(connection, pull_request_number: first_number_of_the_process + 1)
      gates.list_of_results.map(&.passed?).should eq [false, false, false, true, true]
    end

    it "passes when all 3 pass, and fails every gate at 4" do
      connection = connection_with_pull_request(complete_description)
      connection.comments_by_number[first_number_of_the_process] << ready_comment
      (1..2).each { |offset| add_pull_request_on_the_same_head(connection, first_number_of_the_process + offset, complete_description) }
      run_gates(connection).list_of_results.all?(&.passed?).should be_true

      add_pull_request_on_the_same_head(connection, first_number_of_the_process + 3, complete_description)
      gates = run_gates(connection)
      gates.list_of_results.map(&.passed?).should eq [false, false, false, false, false]
      gates.list_of_results.first.summary.should contain "More than 3 open pull requests"
    end
  end

  context "for a change to Markdown files" do
    it "passes the author gate with docs only and no pre-review result" do
      connection = connection_with_pull_request(complete_description)
      connection.changed_files_by_sha[head_sha] = [Contributing::Github::ChangedFile.new("docs/beta-installation.md")]
      result = run_gates(connection).list_of_results[3]
      result.passed?.should be_true
      result.summary.should contain "docs only"
    end

    it "needs the result when one changed file is not Markdown" do
      connection = connection_with_pull_request(complete_description)
      connection.changed_files_by_sha[head_sha] << Contributing::Github::ChangedFile.new("docs/beta-installation.md")
      run_gates(connection).list_of_results[3].state.failure?.should be_true
    end

    it "needs the result when a Markdown file was renamed from code" do
      connection = connection_with_pull_request(complete_description)
      connection.changed_files_by_sha[head_sha] = [Contributing::Github::ChangedFile.new("docs/router.md", "src/amber/router/router.cr")]
      run_gates(connection).list_of_results[3].state.failure?.should be_true
    end

    it "needs the result for a Markdown file SECURITY.md lists" do
      connection = connection_with_pull_request(complete_description)
      connection.changed_files_by_sha[head_sha] = [Contributing::Github::ChangedFile.new("docs/guides/routing.md")]
      run_gates(connection).list_of_results[3].state.failure?.should be_true
    end

    it "passes at 299 files, and needs the result and an approval at 300" do
      list_of_files = (1..299).map { |number| Contributing::Github::ChangedFile.new("docs/page_#{number}.md") }
      connection = connection_with_pull_request(complete_description)
      connection.changed_files_by_sha[head_sha] = list_of_files
      run_gates(connection).list_of_results.last(2).map(&.passed?).should eq [true, true]

      connection.changed_files_by_sha[head_sha] = list_of_files + [Contributing::Github::ChangedFile.new("docs/page_300.md")]
      run_gates(connection).list_of_results.last(2).map(&.passed?).should eq [false, false]
    end
  end

  context "for a pull request opened before the process" do
    it "passes the description and author gates at the last earlier number, and judges the rest" do
      last_earlier_number = first_number_of_the_process - 1
      connection = connection_with_pull_request("", pull_request_number: last_earlier_number)
      connection.changed_files_by_sha[head_sha] << Contributing::Github::ChangedFile.new("src/amber/pipes/csrf.cr")
      gates = run_gates(connection, pull_request_number: last_earlier_number)
      gates.list_of_results.map(&.passed?).should eq [true, false, false, true, false]
      gates.list_of_results.first.summary.should contain "opened before the process"
    end

    it "judges the next number in full" do
      run_gates(connection_with_pull_request("")).list_of_results.map(&.passed?).should eq [false, false, false, false, true]
    end
  end
end

describe "pre-review dispatch and judgment" do
  it "reruns for a complete fenced report through READY, NOT READY and an old head" do
    connection = connection_with_pull_request(complete_description)
    number = first_number_of_the_process
    [
      {head_sha, "READY", Contributing::GateState::Success, "pre-review READY"},
      {head_sha, "NOT READY", Contributing::GateState::Failure, "verdict is NOT READY"},
      {"b" * 40, "READY", Contributing::GateState::Failure, "newest pre-review result is for bbbbbbb"},
    ].each do |head, verdict, state, message|
      report = "```text\npre-review result\nRules version: 5\nHead: #{head}\nVerdict: #{verdict}\n```"
      Contributing::CommandsInComment.new(report).requests_status_check?.should be_true
      connection.comments_by_number[number] << ContributingSpec.build_comment(report)
      run_gates(connection)
      status = connection.newest_status(Contributing::CheckAuthorGateIsReadyForHead::CONTEXT)
      status.should_not be_nil
      if status
        status.state.should eq state
        status.summary.should contain message
      end
    end
  end
end

describe "fenced review evidence transitions" do
  it "updates status on longer CRLF closers and removes the previous success on withdrawal" do
    connection = connection_with_pull_request(complete_description)
    number = first_number_of_the_process
    ["```", "~~~"].each do |marker|
      ["READY", "NOT READY"].each do |verdict|
        report = "#{marker}text\r\npre-review result\r\nRules version: 5\r\nHead: #{head_sha}\r\nVerdict: #{verdict}\r\n#{marker}#{marker}\r\n"
        Contributing::CommandsInComment.new(report).requests_status_check?.should be_true
        connection.comments_by_number[number] << ContributingSpec.build_comment(report)
        run_gates(connection)
        result = connection.list_of_statuses.last(2).first[1]
        result.context.should eq Contributing::CheckAuthorGateIsReadyForHead::CONTEXT
        result.passed?.should eq(verdict == "READY")
      end
      connection.comments_by_number[number].clear
      connection.comments_by_number[number] << ready_comment
      run_gates(connection)
      connection.list_of_statuses.last(2).first[1].passed?.should be_true
      event = Contributing::Github::Event.from_json(%({"action":"edited","changes":{"body":{"from":"pre-review result"}},"comment":{"id":1,"user":{"login":"contributor"},"created_at":"2026-12-08T00:00:00Z","body":"> pre-review result"}}))
      event.requests_status_check?.should be_true
      connection.comments_by_number[number].clear
      connection.comments_by_number[number] << ContributingSpec.build_comment("> pre-review result")
      run_gates(connection)
      connection.list_of_statuses.last(2).first[1].state.should eq Contributing::GateState::Failure
      connection.list_of_statuses.last(2).first[1].summary.should contain "No pre-review result"
    end
  end
end

describe "whitespace around fenced report tags" do
  it "replaces READY with a newer NOT READY for both markers and ignores unrelated languages" do
    ["```", "~~~"].each do |marker|
      [" ", "\t", "  \t "].each do |space|
        connection = connection_with_pull_request(complete_description)
        number = first_number_of_the_process
        [
          {"text", "READY", true, Contributing::GateState::Success},
          {"#{space}text#{space}", "NOT READY", true, Contributing::GateState::Failure},
          {"#{space}crystal", "READY", false, Contributing::GateState::Failure},
          {space, "READY", true, Contributing::GateState::Success},
        ].each do |tag, verdict, actionable, state|
          report = "#{marker}#{tag}\npre-review result\nRules version: 5\nHead: #{head_sha}\nVerdict: #{verdict}\n#{marker}"
          Contributing::CommandsInComment.new(report).requests_status_check?.should eq actionable
          connection.comments_by_number[number] << ContributingSpec.build_comment(report)
          run_gates(connection)
          status = connection.newest_status(Contributing::CheckAuthorGateIsReadyForHead::CONTEXT)
          status.should_not be_nil
          status.state.should eq state if status
        end
      end
    end
  end
end
