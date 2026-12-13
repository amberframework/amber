require "spec"
require "./support/fake_github_connection"
require "../../../scripts/contributing/check_pull_request_gates"
require "../../../scripts/contributing/respond_to_issue_comment"
require "../../../scripts/contributing/remind_or_release_stale_claims"
require "../../../scripts/contributing/refresh_linked_pull_requests"

private def caller_policy : Contributing::RepositoryPolicy
  Contributing::RepositoryPolicy.new("main", "in progress", "none")
end

describe Contributing::RepositoryPolicy do
  describe "#initialize" do
    it "keeps Amber's branch, claim label and five checks by default" do
      policy = Contributing::RepositoryPolicy.new
      policy.branch.should eq "v2-dev"
      policy.claim_label.should eq "claimed"
      policy.description?.should be_true
      policy.author_gate?.should be_true
      policy.approval?.should be_true
    end

    context "at the boundary: valid repository settings" do
      it "accepts a one-letter branch and label and one extra check" do
        policy = Contributing::RepositoryPolicy.new("a", "a", "description")
        policy.description?.should be_true
        policy.author_gate?.should be_false
        policy.approval?.should be_false
      end

      it "accepts 255 branch characters, 50 label characters and all three gates" do
        policy = Contributing::RepositoryPolicy.new("a" * 255, "x" * 50, "approval,author-gate,description")
        policy.branch.size.should eq 255
        policy.claim_label.size.should eq 50
        Contributing::CheckPullRequestGates.list_of_contexts(policy).should eq Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.to_a
      end
    end

    context "just past the boundary: unsupported repository settings" do
      it "refuses an empty branch, an extra character or an ambiguous component" do
        ["", "a" * 256, "a..b", "a//b", "a/", ".a", "a.lock", "HEAD", "a?b", "a\n"].each do |branch|
          expect_raises(Contributing::CheckError, "Expected a branch of 1 to 255 ASCII characters with valid path components.") do
            Contributing::RepositoryPolicy.new(branch: branch)
          end
        end
      end

      it "refuses a missing label, character 51 and unsafe separators" do
        ["", "x" * 51, "a,b", "a\nb", "a "].each do |label|
          expect_raises(Contributing::CheckError, "Expected a claim label of 1 to 50 characters starting with a letter or digit.") do
            Contributing::RepositoryPolicy.new(claim_label: label)
          end
        end
      end

      it "rejects missing, unknown, repeated or conflicting gate names" do
        ["", "typo", "description,", "approval,approval", "none,approval", "all,description", "description,author-gate,approval,approval"].each do |gates|
          expect_raises(Contributing::CheckError, "Expected all, none or a unique list of description,author-gate,approval.") do
            Contributing::RepositoryPolicy.new(review_gates: gates)
          end
        end
      end
    end
  end

  describe "#read" do
    it "reads the caller's own policy even when the file is optional" do
      directory = File.join(__DIR__, "../../..")
      caller_policy.read(directory, "MAINTAINERS.md", false).should eq File.read(File.join(directory, "MAINTAINERS.md"))
    end

    context "at the boundary: a supplied required file or an absent optional file" do
      it "reads the supplied file and treats missing optional policies as empty" do
        directory = File.join(__DIR__, "support")
        caller_policy.read(directory, "fake_github_connection.cr", true).should contain "class FakeGithubConnection"
        [".github/pull_request_template.md", "docs/contributing/review_rules.yml", "SECURITY.md", "MAINTAINERS.md"].each do |path|
          caller_policy.read(directory, path, false).should eq ""
        end
      end
    end

    context "just past the boundary: a missing required policy" do
      it "names each required file when it is missing" do
        directory = File.join(__DIR__, "support")
        [".github/pull_request_template.md", "docs/contributing/review_rules.yml", "SECURITY.md", "MAINTAINERS.md"].each do |path|
          expect_raises(Contributing::CheckError, "Missing contributor policy file: #{path}") do
            caller_policy.read(directory, path, true)
          end
        end
      end
    end
  end
end

private def caller_gates(connection : ContributingSpec::FakeGithubConnection, body : String, policy : Contributing::RepositoryPolicy = caller_policy) : Contributing::CheckPullRequestGates
  pull_request = Contributing::Github::PullRequest.new(
    number: 1, user: Contributing::Github::User.new("alice"),
    head: Contributing::Github::CommitRef.new("work", "a" * 40),
    base: Contributing::Github::CommitRef.new("main", "b" * 40), body: body,
  )
  connection.pull_requests_by_number[1_u32] = pull_request
  gates = Contributing::CheckPullRequestGates.new(
    1, "example/caller", connection, "## Issue\n\n## Why\n", "rules_version: 8\n", "", "", "https://example.org", true, IO::Memory.new, pull_request, policy,
  )
  gates.perform
  gates
end

describe "caller issue gates" do
  it "refreshes an existing head on claim, release and scheduled recovery while skipping unrelated issues" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    caller_gates(connection, "## Issue\nCloses #12")
    output = IO::Memory.new
    policy = Contributing::RepositoryPolicy.new("main", "in progress", "all")
    directory = File.join(__DIR__, "support")
    unrelated = ContributingSpec.build_issue(13)
    refresh = Contributing::RefreshLinkedPullRequests.new(policy, directory, connection.issue(12), "example/caller", connection, "https://example.org", output)
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
    Contributing::ClaimIssueForCommenter.new(12, "alice", connection, output, caller_policy).perform
    Contributing::RefreshLinkedPullRequests.new(policy, directory, unrelated, "example/caller", connection, "https://example.org", output).perform
    connection.list_of_statuses.size.should eq 4
    refresh.perform
    connection.list_of_statuses.size.should eq 8
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
    Contributing::ReleaseIssueForCommenter.new(12, "alice", false, connection, output, caller_policy).perform
    refresh.perform
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
    connection.list_of_statuses.last[1].summary.should contain "#12 is not claimed"
    connection.add_assignee(12, "alice")
    refresh.perform
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
    connection.remove_assignee(12, "alice")
    Contributing::RefreshLinkedPullRequests.new(policy, directory, nil, "example/caller", connection, "https://example.org", output).perform
    connection.list_of_statuses.last[1].context.should eq "contributor-process/issue-claimed"
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
    connection.list_of_statuses.last[0].should eq "a" * 40
  end

  it "follows the holder, a repeated claim, a competitor, a refused release, a release and a new holder" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    output = IO::Memory.new
    body = "## Issue\nCloses #12"
    connection.issue(12).list_of_assignee_logins.should be_empty
    caller_gates(connection, body).list_of_results.map(&.passed?).should eq [true, false]
    connection.list_of_statuses.map(&.[1].state).should eq [
      Contributing::GateState::Pending, Contributing::GateState::Pending,
      Contributing::GateState::Success, Contributing::GateState::Failure,
    ]

    Contributing::ClaimIssueForCommenter.new(12, "alice", connection, output, caller_policy).perform
    connection.issue(12).list_of_assignee_logins.should eq ["alice"]
    connection.issue(12).has_label?("in progress").should be_true
    connection.posted_comments_by_number[12_u32].last.should contain "against `main`"
    caller_gates(connection, body).list_of_results.map(&.passed?).should eq [true, true]

    connection.remove_label(12, "in progress")
    connection.issue(12).has_label?("in progress").should be_false
    Contributing::ClaimIssueForCommenter.new(12, "alice", connection, output, caller_policy).perform
    connection.issue(12).has_label?("in progress").should be_true
    connection.posted_comments_by_number[12_u32].last.should contain "already hold"
    Contributing::ClaimIssueForCommenter.new(12, "bob", connection, output, caller_policy).perform
    connection.posted_comments_by_number[12_u32].last.should contain "already claimed by @alice"
    connection.issue(12).list_of_assignee_logins.should eq ["alice"]
    Contributing::ReleaseIssueForCommenter.new(12, "bob", false, connection, output, caller_policy).perform
    connection.posted_comments_by_number[12_u32].last.should contain "only the holder (@alice)"
    connection.issue(12).list_of_assignee_logins.should eq ["alice"]
    connection.issue(12).has_label?("in progress").should be_true

    Contributing::ReleaseIssueForCommenter.new(12, "alice", false, connection, output, caller_policy).perform
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("in progress").should be_false
    caller_gates(connection, body).list_of_results.map(&.passed?).should eq [true, false]
    Contributing::ClaimIssueForCommenter.new(12, "bob", connection, output, caller_policy).perform
    connection.issue(12).list_of_assignee_logins.should eq ["bob"]
    caller_gates(connection, body).list_of_results.map(&.passed?).should eq [true, false]
  end

  it "refuses a missing issue, hidden heading or short reason, and accepts exactly three words" do
    connection = ContributingSpec::FakeGithubConnection.new
    caller_gates(connection, "## Issue\nCloses #404").list_of_results.first.summary.should contain "does not exist"
    ["", "No issue:", "No issue: two words"].each do |reason|
      result = caller_gates(connection, "## Issue\n#{reason}").list_of_results.first
      result.context.should eq "contributor-process/issue-linked"
      result.state.should eq Contributing::GateState::Failure
      result.summary.should eq "Under ## Issue write `Closes #N` for the issue this fixes, or `No issue: <why>`."
      result.list_of_details.should contain "When no issue applies (a typo, a broken link), write one line `No issue: <why>` of at least 3 words; a maintainer judges the reason."
    end
    caller_gates(connection, "<!--\n## Issue\nNo issue: correct a typo\n-->").list_of_results.first.passed?.should be_false
    caller_gates(connection, "## Issue\nNo issue: correct a typo").list_of_results.map(&.passed?).should eq [true, true]
  end

  it "applies the selected description gate to caller PR 1 and skips the other review gates" do
    connection = ContributingSpec::FakeGithubConnection.new
    policy = Contributing::RepositoryPolicy.new("main", "claimed", "description")
    caller_gates(connection, "## Issue\nNo issue: correct a typo", policy).list_of_results.map(&.passed?).should eq [false, true, true]
  end
end
