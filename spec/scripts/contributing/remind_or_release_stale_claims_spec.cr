require "spec"
require "../../../scripts/contributing/unconfirmed_assignment"
require "../../../scripts/contributing/dry_run_github_connection"
require "../../../scripts/contributing/refresh_linked_pull_requests"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/remind_or_release_stale_claims"

private def now : Time
  ContributingSpec::NOW
end

private def connection_with_claim(claimed_days_ago : Int32) : ContributingSpec::FakeGithubConnection
  connection = ContributingSpec::FakeGithubConnection.new
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
  connection.timeline_events_by_number[12_u32] << Contributing::Github::TimelineEvent.new(
    "assigned", created_at: now - claimed_days_ago.days, assignee: Contributing::Github::User.new("holder"))
  connection
end

private def question_event(days_ago : Int32, author : Contributing::Github::User = Contributing::Github::User.new("github-actions[bot]", "Bot")) : Contributing::Github::TimelineEvent
  Contributing::Github::TimelineEvent.new(
    "commented", created_at: now - days_ago.days, user: author,
    body: "#{Contributing::ClaimRules.question_marker("holder")}\n@holder, are you still working on this?")
end

private def sweep(connection : ContributingSpec::FakeGithubConnection) : Nil
  Contributing::RemindOrReleaseStaleClaims.new(connection, now, IO::Memory.new).perform
end

describe Contributing::RemindOrReleaseStaleClaims do
  it "leaves a claim alone while its holder was active within 7 days" do
    connection = connection_with_claim(6)
    sweep(connection)
    connection.list_of_writes.should be_empty
  end

  it "asks the holder in public, naming the release date, after 7 quiet days" do
    connection = connection_with_claim(7)
    sweep(connection)
    connection.list_of_writes.should eq ["comment #12"]
    question = connection.posted_comments_by_number[12_u32].last
    question.should contain Contributing::ClaimRules.question_marker("holder")
    question.should contain "@holder, are you still working on this?"
    question.should contain "2026-12-15"
  end

  it "counts a comment from the holder as activity" do
    connection = connection_with_claim(20)
    connection.timeline_events_by_number[12_u32] << Contributing::Github::TimelineEvent.new(
      "commented", created_at: now - 2.days, user: Contributing::Github::User.new("holder"), body: "Still on it.")
    sweep(connection)
    connection.list_of_writes.should be_empty
  end

  it "counts an update to the holder's pull request that links the issue as activity" do
    connection = connection_with_claim(20)
    pull_request = ContributingSpec.build_issue(50, author_login: "holder", updated_at: now - 1.day, pull_request: true)
    connection.timeline_events_by_number[12_u32] << Contributing::Github::TimelineEvent.new(
      "cross-referenced", created_at: now - 19.days, source: Contributing::Github::TimelineSource.new(pull_request))
    sweep(connection)
    connection.list_of_writes.should be_empty
  end

  it "waits while the question is under 7 days old" do
    connection = connection_with_claim(10)
    connection.timeline_events_by_number[12_u32] << question_event(3)
    sweep(connection)
    connection.list_of_writes.should be_empty
  end

  it "releases the holder and removes the label 7 days after an unanswered question" do
    connection = connection_with_claim(14)
    connection.timeline_events_by_number[12_u32] << question_event(7)
    sweep(connection)
    connection.issues_by_number[12_u32].list_of_assignees.should be_empty
    connection.issues_by_number[12_u32].has_label?("claimed").should be_false
    connection.posted_comments_by_number[12_u32].last.should contain "Released @holder's claim"
  end

  it "names the active holder when a different holder expires" do
    connection = connection_with_claim(14)
    connection.add_assignee(12, "helper")
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.timeline_events_by_number[12_u32] << Contributing::Github::TimelineEvent.new(
      "commented", created_at: now - 1.day, user: Contributing::Github::User.new("helper"), body: "Working on this.")
    connection.issue(12).list_of_assignee_logins.should eq ["holder", "helper"]
    sweep(connection)
    connection.issue(12).list_of_assignee_logins.should eq ["helper"]
    connection.issue(12).has_label?("claimed").should be_true
    connection.posted_comments_by_number[12_u32].last.should eq "Released @holder's claim. This issue remains claimed by @helper."
  end

  it "preserves a new assignment made during unassignment and reports the actual remaining holder" do
    connection = connection_with_claim(14)
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.new_holder_during_removal = "newcomer"
    connection.issue(12).list_of_assignee_logins.should eq ["holder"]
    sweep(connection)
    connection.issue(12).list_of_assignee_logins.should eq ["newcomer"]
    connection.issue(12).has_label?("claimed").should be_true
    connection.posted_comments_by_number[12_u32].last.should eq "Released @holder's claim. This issue remains claimed by @newcomer."
  end

  it "reports an ignored removal and retains the active claim for retry" do
    connection = connection_with_claim(14)
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.ignore_removal = true
    output = IO::Memory.new
    run = Contributing::RemindOrReleaseStaleClaims.new(connection, now, output)
    expect_raises(Contributing::CheckError, "Could not review the claims on #12") { run.perform }
    output.to_s.should contain "GitHub still lists @holder on #12."
    run.list_of_released_issue_numbers.should be_empty
    connection.posted_comments_by_number[12_u32].should be_empty
    connection.issue(12).assigned_to?("holder").should be_true
    connection.issue(12).has_label?("claimed").should be_true
    connection.ignore_removal = false
    sweep(connection)
    connection.issue(12).has_label?("claimed").should be_false
  end

  it "recovers a completed removal after losing its response and clears the label before replying" do
    connection = connection_with_claim(14)
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.lose_removal_response = true
    sweep(connection)
    connection.list_of_writes.should eq ["unassign #12 @holder", "unlabel #12 claimed", "comment #12"]
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_false
    connection.posted_comments_by_number[12_u32].last.should contain "open to anyone"
  end

  it "passes an uncertain removal to the writer, then rechecks the reservation on a later sweep" do
    connection = connection_with_claim(14)
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.lose_removal_response = true
    connection.fail_confirmation_after_removal = true
    output = IO::Memory.new
    run = Contributing::RemindOrReleaseStaleClaims.new(connection, now, output)
    expect_raises(Contributing::CheckError, "Could not review the claims on #12") { run.perform }
    run.list_of_released_issue_numbers.should be_empty
    run.list_of_unconfirmed_issue_numbers.should eq [12_u32]
    run.list_of_issues_to_refresh.should eq [12_u32]
    connection.posted_comments_by_number[12_u32].should be_empty
    connection.failing_status_codes_by_issue_number.delete(12_u32)
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_true
    retry_sweep = Contributing::RemindOrReleaseStaleClaims.new(connection, now, output)
    retry_sweep.perform
    retry_sweep.list_of_issues_to_refresh.should eq [12_u32]
    connection.pull_requests_by_number[22_u32] = Contributing::Github::PullRequest.new(
      number: 22, user: Contributing::Github::User.new("holder"), body: "Closes #12",
      head: Contributing::Github::CommitRef.new("work", "abc"), base: Contributing::Github::CommitRef.new("main", "base"),
    )
    policy = Contributing::RepositoryPolicy.new("main", "claimed", "none")
    Contributing::RefreshLinkedPullRequests.new(policy, __DIR__, retry_sweep.list_of_issues_to_refresh, "example/caller", connection, "https://example.org", output).perform
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
    connection.list_of_statuses.last[1].summary.should contain "#12 is not claimed"
    connection.issue(12).has_label?("claimed").should be_true
  end

  it "previews expiry of both holders and one final label removal without changing the repository" do
    connection = connection_with_claim(14)
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder", "helper"], list_of_label_names: ["claimed"])
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.timeline_events_by_number[12_u32] << Contributing::Github::TimelineEvent.new(
      "commented", created_at: now - 7.days, user: Contributing::Github::User.new("github-actions[bot]", "Bot"),
      body: Contributing::ClaimRules.question_marker("helper"),
    )
    output = IO::Memory.new
    preview = Contributing::DryRunGithubConnection.new(connection, output)
    run = Contributing::RemindOrReleaseStaleClaims.new(preview, now, output)
    run.perform
    run.list_of_issues_to_refresh.should eq [12_u32]
    output.to_s.should contain "This issue remains claimed by @helper."
    output.to_s.should contain "would remove the label `claimed` from #12"
    output.to_s.should contain "This issue is open to anyone"
    connection.issue(12).list_of_assignee_logins.should eq ["holder", "helper"]
    connection.issue(12).has_label?("claimed").should be_true
    connection.list_of_writes.should be_empty
  end

  it "keeps the claim when the holder answered the question" do
    connection = connection_with_claim(14)
    connection.timeline_events_by_number[12_u32] << question_event(8)
    connection.timeline_events_by_number[12_u32] << Contributing::Github::TimelineEvent.new(
      "commented", created_at: now - 5.days, user: Contributing::Github::User.new("holder"), body: "Yes, still working.")
    sweep(connection)
    connection.list_of_writes.should be_empty
  end

  it "ignores the marker in a comment a person wrote, so nobody can start the clock" do
    connection = connection_with_claim(8)
    connection.timeline_events_by_number[12_u32] << question_event(7, Contributing::Github::User.new("prankster"))
    sweep(connection)
    connection.issues_by_number[12_u32].assigned_to?("holder").should be_true
    connection.list_of_writes.should eq ["comment #12"]
  end

  it "leaves a label with no assignee to a maintainer" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_label_names: ["claimed"])
    sweep(connection)
    connection.list_of_writes.should be_empty
  end

  it "reviews the other claims when GitHub fails on one, then raises naming it" do
    connection = connection_with_claim(7)
    connection.issues_by_number[11_u32] = ContributingSpec.build_issue(11, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
    connection.issue_number_with_a_failing_timeline = 12
    expect_raises(Contributing::CheckError, "#12") { sweep(connection) }
    connection.list_of_writes.should eq ["comment #11"]
  end
end

describe "caller stale claims" do
  it "asks at seven quiet days and releases exactly seven days later using the caller label" do
    connection = connection_with_claim(14)
    policy = Contributing::RepositoryPolicy.new("alpha", "in progress", "none")
    connection.remove_label(12, "claimed")
    connection.add_label(12, "in progress")
    output = IO::Memory.new
    Contributing::RemindOrReleaseStaleClaims.new(connection, now - 7.days - 1.second, output, policy).perform
    connection.posted_comments_by_number[12_u32].should be_empty
    Contributing::RemindOrReleaseStaleClaims.new(connection, now - 7.days, output, policy).perform
    connection.posted_comments_by_number[12_u32].first.should contain Contributing::ClaimRules.question_marker("holder")
    connection.timeline_events_by_number[12_u32] << question_event(7)
    waiting = Contributing::RemindOrReleaseStaleClaims.new(connection, now - 1.second, output, policy)
    waiting.perform
    waiting.list_of_released_issue_numbers.should be_empty
    connection.issue(12).assigned_to?("holder").should be_true
    connection.issue(12).has_label?("in progress").should be_true
    expired = Contributing::RemindOrReleaseStaleClaims.new(connection, now, output, policy)
    expired.perform
    expired.list_of_released_issue_numbers.should eq [12_u32]
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("in progress").should be_false
  end
end

private def run_scheduled_handoff(connection : ContributingSpec::FakeGithubConnection, expected_output : String, fails : Bool = false) : Nil
  output = IO::Memory.new
  policy = Contributing::RepositoryPolicy.new("main", "claimed", "none")
  sweep = Contributing::RemindOrReleaseStaleClaims.new(connection, now, output, policy)
  File.tempfile("contributor-output") do |file|
    if fails
      expect_raises(Contributing::CheckError, "Could not review the claims on #12") do
        sweep.perform_and_record(file.path)
      end
      connection.failing_status_codes_by_issue_number.delete(12_u32)
    else
      sweep.perform_and_record(file.path)
    end
    recorded = File.read(file.path)
    recorded.should eq "released_issues=#{expected_output}\n"
    numbers = Contributing::RefreshLinkedPullRequests.issue_numbers_from_output(recorded.chomp.lchop("released_issues="))
    Contributing::RefreshLinkedPullRequests.new(policy, __DIR__, numbers, "example/caller", connection, "https://example.org", output).perform
  ensure
    file.delete
  end
end

private def add_scheduled_request(connection : ContributingSpec::FakeGithubConnection, number : UInt32) : Nil
  connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
    number: number, user: Contributing::Github::User.new("holder"), body: "Closes ##{number}",
    head: Contributing::Github::CommitRef.new("work", "head-#{number}"), base: Contributing::Github::CommitRef.new("main", "base"),
  )
end

private def check_scheduled_writes(connection : ContributingSpec::FakeGithubConnection, numbers : Array(UInt32)) : Nil
  expected = [] of {String, String, Contributing::GateState}
  numbers.each do |number|
    head = "head-#{number}"
    expected << {head, "contributor-process/issue-linked", Contributing::GateState::Pending}
    expected << {head, "contributor-process/issue-claimed", Contributing::GateState::Pending}
    expected << {head, "contributor-process/issue-linked", Contributing::GateState::Success}
    expected << {head, "contributor-process/issue-claimed", Contributing::GateState::Failure}
  end
  connection.list_of_statuses.map { |entry| {entry[0], entry[1].context, entry[1].state} }.should eq expected
end

describe "scheduled release handoff" do
  it "writes and consumes two releases through the actual output file" do
    connection = connection_with_claim(14)
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
    [12_u32, 13_u32].each do |number|
      connection.timeline_events_by_number[number] << question_event(7)
      add_scheduled_request(connection, number)
    end
    run_scheduled_handoff(connection, "12,13")
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(13).list_of_assignee_logins.should be_empty
    connection.list_of_branches_read.should eq ["main", "main"]
    check_scheduled_writes(connection, [12_u32, 13_u32])
  end

  it "writes an uncertain release despite the exception and rechecks it after API recovery" do
    connection = connection_with_claim(14)
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.lose_removal_response = true
    connection.fail_confirmation_after_removal = true
    add_scheduled_request(connection, 12)
    run_scheduled_handoff(connection, "12", fails: true)
    check_scheduled_writes(connection, [12_u32])
    connection.issue(12).has_label?("claimed").should be_true
  end

  it "writes an empty value for no releases and leaves all heads alone" do
    connection = connection_with_claim(1)
    add_scheduled_request(connection, 12)
    run_scheduled_handoff(connection, "")
    connection.list_of_branches_read.should be_empty
    connection.list_of_statuses.should be_empty
  end

  it "accepts the two positive edges once and rejects bad entries before refreshing" do
    Contributing::RefreshLinkedPullRequests.issue_numbers_from_output("1,4294967295,1").should eq [1_u32, 4_294_967_295_u32]
    ["0", "-1", "4294967296", "1,", "1,,2", "invalid"].each do |released|
      expect_raises(Contributing::CheckError, "Expected released issue numbers from 1 to 4294967295.") do
        Contributing::RefreshLinkedPullRequests.issue_numbers_from_output(released)
      end
    end
  end
end

# The repository applied the DELETE. Its first readback identifies the issue
# but omits the assignees. Subsequent reads reflect the actual removal.
class ContributingSpec::MissingRemovalConfirmation < ContributingSpec::FakeGithubConnection
  getter? omitted_assignment : Bool = false

  def issue(number : UInt32) : Contributing::Github::Issue
    current = super
    if !@omitted_assignment && current.list_of_assignee_logins.empty?
      @omitted_assignment = true
      return Contributing::Github::Issue.from_json(%({"number":12,"created_at":"2026-12-08T00:00:00Z","updated_at":"2026-12-08T00:00:00Z"}))
    end
    current
  end
end

describe "missing assignment data after a lost removal" do
  it "distinguishes missing assignment evidence from an explicit empty list" do
    connection = ContributingSpec::MissingRemovalConfirmation.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    expect_raises(Contributing::UnconfirmedAssignment, "GitHub omitted the assignees for #12.") do
      connection.confirmed_assignee_logins(12)
    end
    connection.confirmed_assignee_logins(12).should be_empty
    connection.list_of_writes.should be_empty
  end

  it "hands off the uncertain issue and refreshes its ownership after the read recovers" do
    connection = ContributingSpec::MissingRemovalConfirmation.new
    original = connection_with_claim(14)
    connection.issues_by_number[12_u32] = original.issues_by_number[12_u32]
    connection.timeline_events_by_number[12_u32] << original.timeline_events_by_number[12_u32].first
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.lose_removal_response = true
    add_scheduled_request(connection, 12)
    connection.issue(12).assigned_to?("holder").should be_true
    connection.omitted_assignment?.should be_false
    run_scheduled_handoff(connection, "12", fails: true)
    connection.omitted_assignment?.should be_true
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_true
    connection.list_of_writes.should eq ["unassign #12 @holder"]
    check_scheduled_writes(connection, [12_u32])
  end

  it "leaves a confirmed refusal out of the uncertain handoff" do
    connection = connection_with_claim(14)
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.ignore_removal = true
    connection.lose_removal_response = true
    add_scheduled_request(connection, 12)
    run_scheduled_handoff(connection, "", fails: true)
    connection.issue(12).assigned_to?("holder").should be_true
    connection.issue(12).has_label?("claimed").should be_true
    connection.list_of_statuses.should be_empty
  end
end

# A holder releases and reclaims the same issue after discovery. GitHub
# still reports the same login, but its assignment has a new timestamp.
class ContributingSpec::RenewalDuringSweep < ContributingSpec::FakeGithubConnection
  getter? renewed : Bool = false

  def list_of_timeline_events(number : UInt32) : Array(Contributing::Github::TimelineEvent)
    snapshot = super.dup
    unless @renewed
      @renewed = true
      timeline_events_by_number[number] << Contributing::Github::TimelineEvent.new(
        "unassigned", created_at: ContributingSpec::NOW - 1.second, assignee: Contributing::Github::User.new("holder"))
      timeline_events_by_number[number] << Contributing::Github::TimelineEvent.new(
        "assigned", created_at: ContributingSpec::NOW, assignee: Contributing::Github::User.new("holder"))
    end
    snapshot
  end
end

describe "renewal during expiration" do
  it "keeps the renewed holder until both grace periods have elapsed again" do
    connection = ContributingSpec::RenewalDuringSweep.new
    original = connection_with_claim(14)
    connection.issues_by_number[12_u32] = original.issues_by_number[12_u32]
    connection.timeline_events_by_number[12_u32] << original.timeline_events_by_number[12_u32].first
    connection.timeline_events_by_number[12_u32] << question_event(7)
    connection.renewed?.should be_false
    connection.issue(12).assigned_to?("holder").should be_true
    run_scheduled_handoff(connection, "")
    connection.renewed?.should be_true
    connection.list_of_writes.should be_empty
    connection.issue(12).assigned_to?("holder").should be_true
    connection.issue(12).has_label?("claimed").should be_true
    Contributing::RemindOrReleaseStaleClaims.new(connection, now + 7.days - 1.second, IO::Memory.new).perform
    connection.list_of_writes.should be_empty
    Contributing::RemindOrReleaseStaleClaims.new(connection, now + 7.days, IO::Memory.new).perform
    connection.list_of_writes.should eq ["comment #12"]
    connection.timeline_events_by_number[12_u32] << Contributing::Github::TimelineEvent.new(
      "commented", created_at: now + 7.days, user: Contributing::Github::User.new("github-actions[bot]", "Bot"),
      body: Contributing::ClaimRules.question_marker("holder"))
    Contributing::RemindOrReleaseStaleClaims.new(connection, now + 14.days - 1.second, IO::Memory.new).perform
    connection.issue(12).assigned_to?("holder").should be_true
    Contributing::RemindOrReleaseStaleClaims.new(connection, now + 14.days, IO::Memory.new).perform
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_false
  end
end
