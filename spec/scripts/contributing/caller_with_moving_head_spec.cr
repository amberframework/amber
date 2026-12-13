require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/refresh_linked_pull_requests"

# A push lands between the first listing and the live read of its representative.
class ContributingSpec::CallerWithMovingHead < ContributingSpec::FakeGithubConnection
  property? fail_second_listing : Bool = false
  getter destinations = {} of UInt32 => String

  def initialize(@next_head : String, @next_state : String = "open", @next_branch : String = "main", @moving_number : UInt32 = 1_u32)
  end

  def list_of_open_pull_requests_to(branch_name : String) : Array(Contributing::Github::PullRequest)
    self.remaining_requests -= 1_u32
    if fail_second_listing? && list_of_branches_read.size == 1
      raise Contributing::GithubRequestFailed.new(502, "Second listing failed")
    end
    super
  end

  def issue(number : UInt32) : Contributing::Github::Issue
    self.remaining_requests -= 1_u32
    super
  end

  def set_status(sha : String, result : Contributing::GateResult, target_url : String) : Nil
    self.remaining_requests -= 1_u32
    super
  end

  def pull_request(number : UInt32) : Contributing::Github::PullRequest
    self.remaining_requests -= 1_u32
    destination = destinations[number]?
    if destination || number == @moving_number
      pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
        number: number,
        user: Contributing::Github::User.new("alice"),
        head: Contributing::Github::CommitRef.new("work", destination || @next_head),
        base: Contributing::Github::CommitRef.new(@next_branch, "base"),
        body: "Closes #12",
        state: @next_state,
      )
    end
    super
  end
end

private def prepare_shared_head(connection : ContributingSpec::FakeGithubConnection) : Nil
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
  connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
  [1_u32, 2_u32].each do |number|
    connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
      number: number, user: Contributing::Github::User.new("alice"),
      head: Contributing::Github::CommitRef.new("work", "original"),
      base: Contributing::Github::CommitRef.new("main", "base"),
      body: number == 1 ? "Closes #12" : "Closes #13",
    )
  end
  connection.list_of_statuses.should be_empty
end

private def refresh_moving_head(connection : ContributingSpec::CallerWithMovingHead) : Nil
  policy = Contributing::RepositoryPolicy.new("main", "claimed", "none")
  Contributing::RefreshLinkedPullRequests.new(policy, __DIR__, [12_u32], "example/caller", connection, "https://example.org", IO::Memory.new).perform
end

describe "refresh during a change of head" do
  it "retains both recovery numbers when the replacement listing fails" do
    connection = ContributingSpec::CallerWithMovingHead.new("moved")
    prepare_shared_head(connection)
    connection.fail_second_listing = true
    output = IO::Memory.new
    policy = Contributing::RepositoryPolicy.new("main", "claimed", "none")
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2. Comment /recheck on each after recovery.") do
      Contributing::RefreshLinkedPullRequests.new(policy, __DIR__, [12_u32], "example/caller", connection, "https://example.org", output).perform
    end
    output.to_s.should contain "Could not reload open pull requests: Second listing failed"
    connection.list_of_statuses.should be_empty
    connection.fail_second_listing = false
    Contributing::RefreshLinkedPullRequests.new(policy, __DIR__, [12_u32, 13_u32], "example/caller", connection, "https://example.org", IO::Memory.new).perform
    connection.list_of_statuses.size.should eq 8
    connection.list_of_statuses[3][1].state.should eq Contributing::GateState::Failure
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
  end

  it "retains the other group and writes nothing if the membership confirmation fails" do
    connection = ContributingSpec::CallerWithMovingHead.new("moved")
    prepare_shared_head(connection)
    connection.pull_requests_by_number[3_u32] = Contributing::Github::PullRequest.new(
      number: 3, user: Contributing::Github::User.new("alice"),
      head: Contributing::Github::CommitRef.new("other", "separate"),
      base: Contributing::Github::CommitRef.new("main", "base"), body: "Closes #12",
    )
    connection.fail_second_listing = true
    connection.failing_status_codes_by_issue_number[12_u32] = 502
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 3, 1, 2. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.list_of_statuses.should be_empty
    connection.list_of_issue_numbers_read.should be_empty
  end

  it "reports both original requests when the live read leaves no allowance for a replacement listing" do
    connection = ContributingSpec::CallerWithMovingHead.new("moved")
    prepare_shared_head(connection)
    connection.remaining_requests = 37_u32
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.list_of_branches_read.should eq ["main"]
    connection.remaining_requests.should eq 34_u32
    connection.list_of_statuses.should be_empty
  end

  it "defers the full batch when the allowance cannot establish every membership" do
    [38_u32, 39_u32].each do |allowance|
      connection = ContributingSpec::CallerWithMovingHead.new("moved")
      prepare_shared_head(connection)
      connection.remaining_requests = allowance
      if allowance == 38
        expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2. Comment /recheck on each after recovery.") do
          refresh_moving_head(connection)
        end
        connection.list_of_branches_read.should eq ["main"]
        connection.remaining_requests.should eq 35_u32
      else
        expect_raises(Contributing::CheckError, "Refresh failed for pull requests 2, 1. Comment /recheck on each after recovery.") do
          refresh_moving_head(connection)
        end
        connection.list_of_branches_read.should eq ["main", "main"]
        connection.remaining_requests.should eq 34_u32
      end
      connection.list_of_statuses.should be_empty
    end
  end

  it "judges the moved head and the sibling left on the original commit" do
    connection = ContributingSpec::CallerWithMovingHead.new("moved")
    prepare_shared_head(connection)
    connection.remaining_requests = 45_u32
    refresh_moving_head(connection)
    connection.remaining_requests.should eq 28_u32
    connection.list_of_branches_read.should eq ["main", "main", "main"]
    connection.list_of_statuses.size.should eq 8
    connection.list_of_statuses[3][0].should eq "moved"
    connection.list_of_statuses[3][1].state.should eq Contributing::GateState::Failure
    connection.list_of_statuses.last[0].should eq "original"
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
  end

  it "rechecks the first holder when its nonrepresentative sibling moves, closes or retargets" do
    [
      ContributingSpec::CallerWithMovingHead.new("moved", moving_number: 2),
      ContributingSpec::CallerWithMovingHead.new("original", "closed", moving_number: 2),
      ContributingSpec::CallerWithMovingHead.new("original", "open", "other", 2),
    ].each do |connection|
      prepare_shared_head(connection)
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
      connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13)
      refresh_moving_head(connection)
      connection.list_of_branches_read.should eq ["main", "main", "main"]
      connection.list_of_pull_requests_read.first(2).should eq [1_u32, 2_u32]
      connection.list_of_statuses[3][0].should eq "original"
      connection.list_of_statuses[3][1].state.should eq Contributing::GateState::Success
      if connection.pull_requests_by_number[2_u32].head.sha == "moved"
        connection.list_of_statuses.size.should eq 8
        connection.list_of_statuses.last[0].should eq "moved"
        connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
      else
        connection.list_of_statuses.size.should eq 4
      end
    end
  end

  it "finishes the original sibling when the selected request closes or changes target" do
    [ContributingSpec::CallerWithMovingHead.new("original", "closed"), ContributingSpec::CallerWithMovingHead.new("original", "open", "other")].each do |connection|
      prepare_shared_head(connection)
      refresh_moving_head(connection)
      connection.list_of_branches_read.should eq ["main", "main", "main"]
      connection.list_of_statuses.size.should eq 4
      connection.list_of_statuses.last[0].should eq "original"
      connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
    end
  end
end

private def converging_heads(order : Array(UInt32)) : ContributingSpec::CallerWithMovingHead
  connection = ContributingSpec::CallerWithMovingHead.new("destination")
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["bob"])
  order.each do |number|
    connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
      number: number,
      user: Contributing::Github::User.new(number == 1 ? "alice" : "bob"),
      head: Contributing::Github::CommitRef.new("work", number == 1 ? "original" : "destination"),
      base: Contributing::Github::CommitRef.new("main", "base"),
      body: "Closes #12",
    )
  end
  connection
end

describe "a PR joining another affected commit" do
  it "waits for both authors before writing the destination in either listing order" do
    [[1_u32, 2_u32], [2_u32, 1_u32]].each do |order|
      connection = converging_heads(order)
      connection.list_of_statuses.should be_empty
      refresh_moving_head(connection)
      connection.list_of_branches_read.should eq ["main", "main", "main"]
      connection.list_of_statuses.map(&.[0]).should eq ["destination", "destination", "destination", "destination"]
      connection.list_of_statuses.map(&.[1].state).should eq [
        Contributing::GateState::Pending, Contributing::GateState::Pending,
        Contributing::GateState::Success, Contributing::GateState::Failure,
      ]
      connection.list_of_statuses.last[1].context.should eq "contributor-process/issue-claimed"
    end
  end

  it "reports both numbers without publishing a stale pass when the replacement listing fails" do
    connection = converging_heads([2_u32, 1_u32])
    connection.fail_second_listing = true
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.list_of_statuses.should be_empty
    connection.fail_second_listing = false
    refresh_moving_head(connection)
    connection.list_of_statuses.size.should eq 4
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
  end

  it "preserves the destination in the recovery list when the two live reads exhaust the retry allowance" do
    connection = converging_heads([1_u32, 2_u32])
    connection.remaining_requests = 38_u32
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.remaining_requests.should eq 35_u32
    connection.list_of_branches_read.should eq ["main"]
    connection.list_of_statuses.should be_empty
  end
end

private def two_moving_siblings : ContributingSpec::CallerWithMovingHead
  connection = ContributingSpec::CallerWithMovingHead.new("B")
  connection.destinations[2_u32] = "C"
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["bob"])
  [1_u32, 2_u32, 3_u32].each do |number|
    connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
      number: number, body: "Closes #12", user: Contributing::Github::User.new(number == 3 ? "bob" : "alice"),
      head: Contributing::Github::CommitRef.new("work", number == 3 ? "C" : "A"),
      base: Contributing::Github::CommitRef.new("main", "base"),
    )
  end
  connection
end

describe "two PRs leaving a shared commit during the same ownership refresh" do
  it "defers both destinations until every sibling has a live read" do
    connection = two_moving_siblings
    connection.list_of_statuses.should be_empty
    refresh_moving_head(connection)
    connection.list_of_pull_requests_read.first(3).should eq [1_u32, 2_u32, 3_u32]
    connection.list_of_branches_read.should eq ["main", "main", "main"]
    connection.list_of_statuses.map(&.[0]).should eq ["B", "B", "B", "B", "C", "C", "C", "C"]
    connection.list_of_statuses[3][1].state.should eq Contributing::GateState::Failure
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
  end

  it "does not publish for the destination when membership runs out of allowance" do
    connection = two_moving_siblings
    connection.remaining_requests = 37_u32
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 3, 1, 2. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.list_of_statuses.should be_empty
    connection.list_of_pull_requests_read.should eq [1_u32, 2_u32]
  end

  it "publishes nothing and names every affected PR on a failed retry" do
    connection = two_moving_siblings
    connection.fail_second_listing = true
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2, 3. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.list_of_statuses.should be_empty
    connection.list_of_pull_requests_read.should eq [1_u32, 2_u32, 3_u32]
  end
end

# A PR outside the selected set moves during the first representative read.
class ContributingSpec::UnrelatedArrival < ContributingSpec::CallerWithMovingHead
  property? repeat_page : Bool = false

  def list_of_open_pull_requests_to(branch_name : String) : Array(Contributing::Github::PullRequest)
    requests = super
    requests << requests.first if repeat_page? && list_of_branches_read.size == 2
    requests
  end

  def pull_request(number : UInt32) : Contributing::Github::PullRequest
    if number == 1 && list_of_pull_requests_read.empty?
      pull_requests_by_number[2_u32] = Contributing::Github::PullRequest.new(
        number: 2, body: "Closes #13", user: Contributing::Github::User.new("bob"),
        head: Contributing::Github::CommitRef.new("topic", "destination"),
        base: Contributing::Github::CommitRef.new("main", "base"),
      )
    end
    super
  end
end

private def unrelated_arrival(order : Array(UInt32)) : ContributingSpec::UnrelatedArrival
  connection = ContributingSpec::UnrelatedArrival.new("unused", moving_number: 9_u32)
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
  connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13)
  order.each do |number|
    connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
      number: number, user: Contributing::Github::User.new(number == 1 ? "alice" : "bob"),
      body: number == 1 ? "Closes #12" : "Closes #13",
      head: Contributing::Github::CommitRef.new("topic", number == 1 ? "destination" : "unrelated"),
      base: Contributing::Github::CommitRef.new("main", "base"),
    )
  end
  connection
end

describe "unrelated arrival during verification" do
  it "reconciles both listing orders before publishing any ownership result" do
    [[1_u32, 2_u32], [2_u32, 1_u32]].each do |order|
      connection = unrelated_arrival(order)
      connection.pull_requests_by_number[2_u32].head.sha.should eq "unrelated"
      connection.list_of_statuses.should be_empty
      refresh_moving_head(connection)
      connection.pull_requests_by_number[2_u32].head.sha.should eq "destination"
      connection.list_of_branches_read.should eq ["main", "main", "main", "main"]
      connection.list_of_pull_requests_read.should eq [1_u32] + order
      connection.list_of_statuses.map(&.[0]).should eq ["destination"] * 4
      connection.list_of_statuses.map(&.[1].state).should eq [
        Contributing::GateState::Pending, Contributing::GateState::Pending,
        Contributing::GateState::Success, Contributing::GateState::Failure,
      ]
      connection.list_of_statuses.last[1].context.should eq "contributor-process/issue-claimed"
    end
  end

  it "fails closed on a missing confirmation and recovers on the next refresh" do
    connection = unrelated_arrival([1_u32, 2_u32])
    connection.fail_second_listing = true
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.list_of_statuses.should be_empty
    connection.fail_second_listing = false
    refresh_moving_head(connection)
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
  end
end

describe "membership confirmation boundaries" do
  it "defers the head when the confirmation page repeats a request" do
    connection = unrelated_arrival([1_u32, 2_u32])
    connection.repeat_page = true
    output = IO::Memory.new
    policy = Contributing::RepositoryPolicy.new("main", "claimed", "none")
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1. Comment /recheck on each after recovery.") do
      Contributing::RefreshLinkedPullRequests.new(policy, __DIR__, [12_u32], "example/caller", connection, "https://example.org", output).perform
    end
    output.to_s.should contain "Duplicate pull request in a membership listing."
    connection.list_of_statuses.should be_empty
  end

  it "charges both snapshots and reserves 38 requests after discovery for three live siblings" do
    connection = ContributingSpec::CallerWithMovingHead.new("unused", moving_number: 9_u32)
    prepare_shared_head(connection)
    connection.pull_requests_by_number[3_u32] = Contributing::Github::PullRequest.new(
      number: 3, body: "Closes #12", user: Contributing::Github::User.new("alice"),
      head: Contributing::Github::CommitRef.new("topic", "original"),
      base: Contributing::Github::CommitRef.new("main", "base"),
    )
    connection.remaining_requests = 38_u32
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2, 3. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.remaining_requests.should eq 37_u32
    connection.list_of_statuses.should be_empty
    connection.list_of_pull_requests_read.should be_empty
    connection.remaining_requests = 39_u32
    refresh_moving_head(connection)
    connection.list_of_branches_read.should eq ["main", "main", "main"]
    connection.remaining_requests.should eq 27_u32
    connection.list_of_statuses.size.should eq 4
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
  end
end
