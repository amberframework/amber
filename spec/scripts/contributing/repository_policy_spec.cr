require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/check_pull_request_gates"
require "../../../scripts/contributing/respond_to_issue_comment"
require "../../../scripts/contributing/remind_or_release_stale_claims"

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
        caller_policy.read(directory, "caller/MAINTAINERS.md", true).should contain "@caller-lead"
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

  it "requires both issue checks to reject out-of-range closing references even alongside a valid link or exemption" do
    connection = ContributingSpec::FakeGithubConnection.new
    [1_u32, 4_294_967_295_u32].each do |number|
      connection.issues_by_number[number] = ContributingSpec.build_issue(number, list_of_assignee_logins: ["alice"])
      caller_gates(connection, "## Issue\nCloses ##{number}").list_of_results.map(&.passed?).should eq [true, true]
    end
    connection.list_of_issue_numbers_read.clear
    ["0", "4294967296"].each do |invalid|
      ["", "No issue: correct a typo", "Closes #1", "Fixes #4294967295"].each do |other|
        gates = caller_gates(connection, "## Issue\n#{other}\nCloses ##{invalid}")
        gates.list_of_results.map(&.context).should eq ["contributor-process/issue-linked", "contributor-process/issue-claimed"]
        gates.list_of_results.each do |result|
          result.state.should eq Contributing::GateState::Failure
          result.summary.should eq "Closing references must use issue numbers from 1 to 4294967295."
        end
      end
    end
    connection.list_of_issue_numbers_read.should be_empty
  end

  it "applies the selected description gate to caller PR 1 and skips the other review gates" do
    connection = ContributingSpec::FakeGithubConnection.new
    policy = Contributing::RepositoryPolicy.new("main", "claimed", "description")
    caller_gates(connection, "## Issue\nNo issue: correct a typo", policy).list_of_results.map(&.passed?).should eq [false, true, true]
  end
end

describe "claim label cutover" do
  it "reconciles a release after backfill without discarding an intentional reservation" do
    connection = ContributingSpec::FakeGithubConnection.new
    output = IO::Memory.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"], list_of_label_names: ["claimed"])
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_label_names: ["claimed"])
    # The maintainer inventories 13 as a reservation before applying either replacement.
    connection.add_label(12, caller_policy.claim_label)
    connection.add_label(13, caller_policy.claim_label)
    Contributing::ReleaseIssueForCommenter.new(12, "alice", false, connection, output).perform
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_false
    connection.issue(12).has_label?(caller_policy.claim_label).should be_true
    # Reconcile the completed release with the inventory while the writer is drained.
    connection.remove_label(12, caller_policy.claim_label)
    connection.remove_label(13, "claimed")
    Contributing::ClaimIssueForCommenter.new(12, "bob", connection, output, caller_policy).perform
    connection.issue(12).list_of_assignee_logins.should eq ["bob"]
    connection.issue(12).has_label?(caller_policy.claim_label).should be_true
    Contributing::ClaimIssueForCommenter.new(13, "bob", connection, output, caller_policy).perform
    connection.posted_comments_by_number[13_u32].last.should contain "label with no assignee"
    connection.issue(13).list_of_assignee_logins.should be_empty
    connection.issue(13).has_label?(caller_policy.claim_label).should be_true
  end
end

describe "confirmed reservation release" do
  it "removes only the caller's label, hands off the change and permits a new claim" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_label_names: ["in progress", "triage"])
    connection.issues_by_number[12_u32].list_of_assignee_logins.should be_empty
    connection.issues_by_number[12_u32].has_label?("in progress").should be_true
    comment = ContributingSpec.build_comment("/release", author_login: "lead")
    release = Contributing::RespondToIssueComment.new(12, false, comment, Contributing::ListedMaintainers.new("| @lead |"), connection, IO::Memory.new, caller_policy)
    File.tempfile("reservation") do |file|
      release.perform_and_record(file.path)
      File.read(file.path).should eq "claim_changed=true\n"
    ensure
      file.delete
    end
    connection.list_of_issue_numbers_read.should eq [12_u32, 12_u32]
    connection.list_of_writes.should eq ["unlabel #12 in progress", "comment #12"]
    connection.issue(12).has_label?("in progress").should be_false
    connection.issue(12).has_label?("triage").should be_true
    connection.issue(12).list_of_assignee_logins.should be_empty
    Contributing::ClaimIssueForCommenter.new(12, "alice", connection, IO::Memory.new, caller_policy).perform
    connection.issue(12).list_of_assignee_logins.should eq ["alice"]
    connection.issue(12).has_label?("in progress").should be_true
    connection.issue(12).has_label?("triage").should be_true
  end
end

describe "claim label capitalization" do
  it "protects mixed-case reservations and preserves other labels during release and reassignment" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_label_names: ["In Progress", "In Progress!"])
    issue = connection.issue(12)
    issue.has_label?("IN PROGRESS").should be_true
    issue.has_label?("In Progres").should be_false
    issue.has_label?("in progress ").should be_false
    output = IO::Memory.new
    Contributing::ClaimIssueForCommenter.new(12, "alice", connection, output, caller_policy).perform
    connection.list_of_writes.should eq ["comment #12"]
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.list_of_open_issues_labeled("in progress").size.should eq 1
    Contributing::ReleaseIssueForCommenter.new(12, "lead", true, connection, output, caller_policy).perform
    connection.issue(12).has_label?("In Progress").should be_false
    connection.issue(12).has_label?("In Progress!").should be_true
    connection.list_of_open_issues_labeled("in progress").should be_empty
    Contributing::ClaimIssueForCommenter.new(12, "bob", connection, output, caller_policy).perform
    connection.issue(12).list_of_assignee_logins.should eq ["bob"]
    connection.issue(12).has_label?("In Progress").should be_true
  end
end

describe "issue-only caller sharing a commit" do
  it "sets exactly two statuses through three open PRs and refuses the fourth" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
    body = "## Issue\nCloses #12"
    linked = "contributor-process/issue-linked"
    claimed = "contributor-process/issue-claimed"
    [1_u32, 2_u32, 3_u32, 4_u32].each do |number|
      connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
        number: number, user: Contributing::Github::User.new("alice"),
        head: Contributing::Github::CommitRef.new("work", "a" * 40),
        base: Contributing::Github::CommitRef.new("main", "b" * 40), body: body,
      )
      connection.list_of_statuses.clear
      gates = caller_gates(connection, body)
      expected = number == 4 ? Contributing::GateState::Failure : Contributing::GateState::Success
      connection.list_of_statuses.map { |entry| {entry[1].context, entry[1].state} }.should eq [
        {linked, Contributing::GateState::Pending}, {claimed, Contributing::GateState::Pending},
        {linked, expected}, {claimed, expected},
      ]
      gates.list_of_results.map(&.context).should eq [linked, claimed]
      if number == 4
        gates.list_of_results.each do |result|
          result.summary.should eq "More than 3 open pull requests share this head commit. Close the copies, then `/recheck`."
        end
      end
    end
  end
end
