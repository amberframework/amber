require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/refresh_linked_pull_requests"

# A push lands between the first listing and the live read of its representative.
class ContributingSpec::CallerWithMovingHead < ContributingSpec::FakeGithubConnection
  def initialize(@next_head : String, @next_state : String = "open", @next_branch : String = "main")
  end

  def list_of_open_pull_requests_to(branch_name : String) : Array(Contributing::Github::PullRequest)
    self.remaining_requests -= 1_u32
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
    if number == 1
      pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
        number: number,
        user: Contributing::Github::User.new("alice"),
        head: Contributing::Github::CommitRef.new("work", @next_head),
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
  it "reports both original requests when the live read leaves no allowance for a replacement listing" do
    connection = ContributingSpec::CallerWithMovingHead.new("moved")
    prepare_shared_head(connection)
    connection.remaining_requests = 37_u32
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.list_of_branches_read.should eq ["main"]
    connection.remaining_requests.should eq 35_u32
    connection.list_of_statuses.should be_empty
  end

  it "checks the allowance again for the original sibling after judging the moved request" do
    connection = ContributingSpec::CallerWithMovingHead.new("moved")
    prepare_shared_head(connection)
    connection.remaining_requests = 38_u32
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 2. Comment /recheck on each after recovery.") do
      refresh_moving_head(connection)
    end
    connection.list_of_branches_read.should eq ["main", "main"]
    connection.remaining_requests.should eq 29_u32
    connection.list_of_statuses.size.should eq 4
    connection.list_of_statuses.last[0].should eq "moved"
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
  end

  it "judges the moved head and the sibling left on the original commit" do
    connection = ContributingSpec::CallerWithMovingHead.new("moved")
    prepare_shared_head(connection)
    connection.remaining_requests = 44_u32
    refresh_moving_head(connection)
    connection.remaining_requests.should eq 29_u32
    connection.list_of_branches_read.should eq ["main", "main"]
    connection.list_of_statuses.size.should eq 8
    connection.list_of_statuses[3][0].should eq "moved"
    connection.list_of_statuses[3][1].state.should eq Contributing::GateState::Failure
    connection.list_of_statuses.last[0].should eq "original"
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
  end

  it "finishes the original sibling when the selected request closes or changes target" do
    [ContributingSpec::CallerWithMovingHead.new("original", "closed"), ContributingSpec::CallerWithMovingHead.new("original", "open", "other")].each do |connection|
      prepare_shared_head(connection)
      refresh_moving_head(connection)
      connection.list_of_branches_read.should eq ["main", "main"]
      connection.list_of_statuses.size.should eq 4
      connection.list_of_statuses.last[0].should eq "original"
      connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
    end
  end
end
