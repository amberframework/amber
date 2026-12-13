require "spec"
require "../../support/contributing/fake_github_connection"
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
  it "refreshes an existing head on claim, release and scheduled recovery while skipping unrelated issues" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    caller_gates(connection, "## Issue\nCloses #12")
    output = IO::Memory.new
    policy = Contributing::RepositoryPolicy.new("main", "in progress", "all")
    directory = File.join(__DIR__, "support")
    refresh = Contributing::RefreshLinkedPullRequests.new(policy, directory, [12_u32], "example/caller", connection, "https://example.org", output)
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
    Contributing::ClaimIssueForCommenter.new(12, "alice", connection, output, caller_policy).perform
    Contributing::RefreshLinkedPullRequests.new(policy, directory, [13_u32], "example/caller", connection, "https://example.org", output).perform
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
    Contributing::RefreshLinkedPullRequests.new(policy, directory, [12_u32], "example/caller", connection, "https://example.org", output).perform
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

private def add_caller_request(connection : ContributingSpec::FakeGithubConnection, number : UInt32, issue : UInt32, head : String) : Nil
  connection.pull_requests_by_number[number] = Contributing::Github::PullRequest.new(
    number: number,
    user: Contributing::Github::User.new("alice"),
    head: Contributing::Github::CommitRef.new("work-#{number}", head),
    base: Contributing::Github::CommitRef.new("main", "c" * 40),
    body: "## Issue\nCloses ##{issue}",
  )
end

private def refresh_caller(connection : ContributingSpec::FakeGithubConnection, list_of_issues : Array(UInt32), output : IO = IO::Memory.new) : Nil
  Contributing::RefreshLinkedPullRequests.new(caller_policy, __DIR__, list_of_issues, "example/caller", connection, "https://example.org", output).perform
end

describe Contributing::RefreshLinkedPullRequests do
  it "combines all siblings even when the first request links a different issue, then refreshes each affected head once" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13)
    add_caller_request(connection, 1, 13, "shared")
    add_caller_request(connection, 2, 12, "shared")
    add_caller_request(connection, 3, 12, "shared")
    add_caller_request(connection, 4, 13, "unrelated")
    add_caller_request(connection, 5, 12, "second")
    refresh_caller(connection, [] of UInt32)
    connection.list_of_branches_read.should be_empty
    refresh_caller(connection, [12_u32, 12_u32])
    connection.list_of_branches_read.should eq ["main", "main"]
    connection.list_of_pull_requests_read.should eq [2_u32, 1_u32, 3_u32, 5_u32]
    connection.list_of_statuses.map(&.[0]).should eq ["shared", "shared", "shared", "shared", "second", "second", "second", "second"]
    connection.list_of_statuses[3][1].state.should eq Contributing::GateState::Failure
    connection.list_of_statuses[3][1].summary.should contain "#1 has the same head"
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
    connection.add_assignee(13, "alice")
    refresh_caller(connection, [13_u32])
    connection.list_of_statuses.size.should eq 16
    connection.list_of_statuses[11][0].should eq "shared"
    connection.list_of_statuses[11][1].state.should eq Contributing::GateState::Success
  end

  it "uses one shared confirmation for 125 heads and skips confirmation when none match" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    (1_u32..125_u32).each do |number|
      add_caller_request(connection, number, 12, "head-#{number}")
    end
    refresh_caller(connection, [13_u32])
    connection.list_of_pull_requests_read.should be_empty
    connection.list_of_statuses.should be_empty
    refresh_caller(connection, [12_u32])
    connection.list_of_branches_read.should eq ["main", "main", "main"]
    connection.list_of_pull_requests_read.size.should eq 125
    connection.list_of_issue_numbers_read.size.should eq 125
    connection.list_of_statuses.size.should eq 500
    connection.list_of_statuses.last[0].should eq "head-125"
  end

  it "names every sibling on a low allowance or issue failure and continues with other heads" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    add_caller_request(connection, 1, 12, "pair")
    add_caller_request(connection, 2, 12, "pair")
    connection.remaining_requests = 35_u32
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2. Comment /recheck on each after recovery.") do
      refresh_caller(connection, [12_u32])
    end
    connection.list_of_statuses.should be_empty
    connection.remaining_requests = 36_u32
    connection.failing_status_codes_by_issue_number[12_u32] = 502
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
    add_caller_request(connection, 3, 13, "other")
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2. Comment /recheck on each after recovery.") do
      refresh_caller(connection, [12_u32, 13_u32])
    end
    connection.list_of_statuses.last[0].should eq "other"
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
  end

  it "accounts for the third live read and refuses four live requests before looking up their issues" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    [1_u32, 2_u32, 3_u32].each { |number| add_caller_request(connection, number, 12, "shared") }
    connection.remaining_requests = 37_u32
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1, 2, 3. Comment /recheck on each after recovery.") do
      refresh_caller(connection, [12_u32])
    end
    connection.list_of_pull_requests_read.should be_empty
    connection.remaining_requests = 38_u32
    refresh_caller(connection, [12_u32])
    connection.list_of_pull_requests_read.should eq [1_u32, 2_u32, 3_u32]
    connection.list_of_issue_numbers_read.size.should eq 3
    add_caller_request(connection, 4, 12, "shared")
    refresh_caller(connection, [12_u32])
    connection.list_of_pull_requests_read.last(4).should eq [1_u32, 2_u32, 3_u32, 4_u32]
    connection.list_of_statuses.last[1].summary.should contain "More than 3 open pull requests"
    connection.list_of_issue_numbers_read.size.should eq 3
  end

  it "starts at 35 remaining requests, refuses 34 or a missing allowance, and resumes when replenished" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    add_caller_request(connection, 1, 12, "first")
    [34_u32, 0_u32].each do |remaining|
      connection.remaining_requests = remaining
      output = IO::Memory.new
      expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1. Comment /recheck on each after recovery.") do
        refresh_caller(connection, [12_u32], output)
      end
      output.to_s.should contain "#1: fewer than 35 API requests remain."
      connection.list_of_statuses.should be_empty
    end
    connection.remaining_requests = 35_u32
    refresh_caller(connection, [12_u32])
    connection.list_of_statuses.size.should eq 4
  end

  it "keeps checking later heads after a failed issue read and repairs the failed head on retry" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
    add_caller_request(connection, 1, 12, "first")
    add_caller_request(connection, 2, 13, "second")
    connection.failing_status_codes_by_issue_number[12_u32] = 502
    expect_raises(Contributing::CheckError, "Refresh failed for pull requests 1. Comment /recheck on each after recovery.") do
      refresh_caller(connection, [12_u32, 13_u32])
    end
    connection.list_of_statuses.size.should eq 6
    connection.list_of_statuses[1][1].state.should eq Contributing::GateState::Pending
    connection.list_of_statuses.last[0].should eq "second"
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
    connection.failing_status_codes_by_issue_number.delete(12_u32)
    refresh_caller(connection, [12_u32])
    connection.list_of_statuses.last[0].should eq "first"
    connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
  end
end

describe "caller issue examples" do
  it "ignores example links and exemptions without hiding genuine zero or overflow" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[1_u32] = ContributingSpec.build_issue(1, list_of_assignee_logins: ["alice"])
    ["0", "4294967296"].each do |number|
      example = "Closes ##{number}\nNo issue: correct a typo"
      ["~~~text\n#{example}\n~~~", "````\n```\n#{example}\n````", "> Closes ##{number}\n> No issue: correct a typo", "`Closes ##{number}`"].each do |quoted|
        caller_gates(connection, "## Issue\n#{quoted}").list_of_results.map(&.passed?).should eq [false, false]
        # An unprefixed line continues a quoted paragraph until a blank line.
        if quoted.starts_with?('>')
          caller_gates(connection, "## Issue\n#{quoted}\nCloses #1").list_of_results.map(&.passed?).should eq [false, false]
        else
          caller_gates(connection, "## Issue\n#{quoted}\nCloses #1").list_of_results.map(&.passed?).should eq [true, true]
        end
        caller_gates(connection, "## Issue\n#{quoted}\n\nCloses #1").list_of_results.map(&.passed?).should eq [true, true]
        caller_gates(connection, "## Issue\nNo issue: document closing references\n#{quoted}").list_of_results.map(&.passed?).should eq [true, true]
        caller_gates(connection, "## Issue\n#{quoted}\n\n#{example}").list_of_results.map(&.passed?).should eq [false, false]
      end
    end
  end
end

describe "example boundaries in mandatory checks" do
  it "keeps both checks independent of inline and list-contained examples" do
    connection = ContributingSpec::FakeGithubConnection.new
    body = "## Issue\nCloses `the dialog` #12\n- ~~~\n  Closes #0\n  ~~~"
    caller_gates(connection, body).list_of_results.map(&.passed?).should eq [false, false]
    caller_gates(connection, "#{body}\nNo issue: Correct `README.md` spelling").list_of_results.map(&.passed?).should eq [true, true]
    connection.list_of_issue_numbers_read.should be_empty
  end
end

describe "prose boundaries across physical lines" do
  it "never joins a closing verb across a block or uses a reference inside a multiline example" do
    [
      "The dialog closes\n~~~text\nExample output\n~~~\n#12 describes a related problem.",
      "The dialog closes\n```\nExample\n```\n#12.",
      "The dialog closes\n> Example\n#12.",
      "Example `first line\nCloses #12\nNo issue: correct a typo\nlast line`.",
      "Example ``first\n`\nCloses #12\nlast``",
      "> An example\nCloses #12\nNo issue: correct a typo",
      "Literal `first\n    continued\nCloses #12\nNo issue: correct a typo\nlast`",
      "> An example\n    - use this reference\nCloses #12\nNo issue: correct a typo",
    ].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
      description = Contributing::PullRequestDescription.new(example)
      Contributing::LinkedIssuesInDescription.new(description, "example/caller").list_of_issue_numbers.should be_empty
      caller_gates(connection, example).list_of_results.map(&.passed?).should eq [false, false]
      connection.list_of_issue_numbers_read.should be_empty
      body = "#{example}\n\nCloses #13"
      caller_gates(connection, body).list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [13_u32]
    end
  end

  it "keeps contiguous references and real links after unmatched openers" do
    ["Closes #12", "An unmatched ` marker\nCloses #12", "An unmatched `\n\nCloses #12\n`"].each do |body|
      description = Contributing::PullRequestDescription.new(body)
      Contributing::LinkedIssuesInDescription.new(description, "example/caller").list_of_issue_numbers.should eq [12_u32]
    end
  end
end

describe "allowance between verifying and publishing a group" do
  it "refuses one request short and publishes at the exact budget for one through four PRs" do
    [
      {1_u32, 14_u32, "1"}, {2_u32, 24_u32, "1, 2"},
      {3_u32, 34_u32, "1, 2, 3"}, {4_u32, 4_u32, "1, 2, 3, 4"},
    ].each do |count, budget, affected|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
      (1_u32..count).each { |number| add_caller_request(connection, number, 12, "shared") }
      output = IO::Memory.new
      connection.remaining_allowance_by_pull_request[count] = budget - 1_u32
      expect_raises(Contributing::CheckError, "Refresh failed for pull requests #{affected}. Comment /recheck on each after recovery.") do
        refresh_caller(connection, [12_u32], output)
      end
      output.to_s.should contain "Fewer than #{budget} requests remain to publish this head."
      connection.list_of_issue_numbers_read.should be_empty
      connection.list_of_statuses.should be_empty
      connection.remaining_requests = 38_u32
      connection.remaining_allowance_by_pull_request[count] = budget
      refresh_caller(connection, [12_u32])
      connection.list_of_statuses.size.should eq 4
      if count == 4
        connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Failure
        connection.list_of_statuses.last[1].summary.should contain "More than 3 open pull requests"
      else
        connection.list_of_statuses.last[1].state.should eq Contributing::GateState::Success
      end
    end
  end
end

describe "indented examples at block boundaries" do
  it "skips quoted links in lists and indented code after headings without losing later prose" do
    [
      "- > Closes #12\n  No issue: explain a command",
      "1. > Example\n   Closes #12",
      "## Issue\n    Closes #12",
      "### Example\n\tCloses #12",
      "Issue\n=====\n    Closes #12",
      "## Issue\n    No issue: explain the syntax",
    ].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      [12_u32, 13_u32].each do |number|
        connection.issues_by_number[number] = ContributingSpec.build_issue(number, list_of_assignee_logins: ["alice"])
      end
      caller_gates(connection, example).list_of_results.map(&.passed?).should eq [false, false]
      connection.list_of_issue_numbers_read.should be_empty
      caller_gates(connection, "#{example}\n\nCloses #13").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [13_u32]
    end
  end

  it "accepts up to three spaces after a heading and keeps an ordinary paragraph's indented continuation" do
    ["## Issue\n   Closes #12", "Work on this item\n    Closes #12"].each do |prose|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
      caller_gates(connection, prose).list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [12_u32]
    end
  end
end

describe "fences on a list continuation line" do
  it "avoids issue reads for code and resumes on the first genuine reference outside the list" do
    [
      "-\n    ~~~text\n  /release\n  Closes #12\n    ~~~",
      "1.\n     ~~~text\n   /release\n   Closes #12\n     ~~~",
      "+    \n    ~~~text\n  /release\n  Closes #12\n    ~~~",
      "-     sample\n    ~~~text\n  /release\n  Closes #12\n    ~~~",
      "- Outer\n  *\n      ~~~\n    /release\n    Closes #12\n      ~~~",
      "- Example:\n    ~~~text\n  /release\n    Closes #12\n    ~~~",
      "- Example:\ncontinued here\n\n    ```text\n  /release\n    Closes #12\n    ```",
      "- Example:\ncontinued here\n\n\t~~~text\n  /release\n    Closes #12\n\t~~~",
      "1. Example:\nunindented continuation\n\n     ~~~\n   /release\n    Closes #12\n     ~~~",
      "- A\n  - B\ncontinued\n\n      ```\n    /release\n    Closes #12\n      ```",
      "1. Example:\n     ```\n   Closes #12\n   No issue: correct a typo\n     ```",
      "- Outer\n  - Nested\n      ~~~\n    Closes #12\n      ~~~",
    ].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
      caller_gates(connection, example).list_of_results.map(&.passed?).should eq [false, false]
      connection.list_of_issue_numbers_read.should be_empty
      caller_gates(connection, "#{example}\n\nCloses #13").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [13_u32]
    end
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

describe "the first line of a list item" do
  it "checks references after four spaces and treats the fifth as indented code" do
    ["-", "1.", "- +", "1. 2)"].each do |marker|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
      caller_gates(connection, "#{marker}    Closes #13").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [13_u32]
      caller_gates(connection, "#{marker}     Closes #13").list_of_results.map(&.passed?).should eq [false, false]
      caller_gates(connection, "#{marker}     No issue: fix this typo").list_of_results.map(&.passed?).should eq [false, false]
      caller_gates(connection, "#{marker}").list_of_results.map(&.passed?).should eq [false, false]
      connection.list_of_issue_numbers_read.should eq [13_u32]
      caller_gates(connection, "#{marker}     Closes #12\n\nCloses #13").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [13_u32, 13_u32]
    end
  end
end

describe "HTML example references" do
  it "ignores links and exemptions through the matching tag and reads only the real issue" do
    ["pre", "blockquote", "code", "kbd", "samp", "q", "textarea"].each do |element|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
      example = "<#{element} class='example'>\n\n## Issue\nCloses #12\nNo issue: fix a typo\n\n</#{element}x>\nCloses #14"
      [example, "#{example}\n</#{element}>"].each do |fragment|
        caller_gates(connection, fragment).list_of_results.map(&.passed?).should eq [false, false]
        connection.list_of_issue_numbers_read.should be_empty
      end
      caller_gates(connection, "#{example}\n</#{element}>\nCloses #13").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [13_u32]
    end
  end
end

describe "ordered continuations in issue examples" do
  it "resumes issue reads only when the quotation or code span ends" do
    ["> Example\n2. Next\nCloses #12", "Example `first\n2) Next\nCloses #12\nlast`"].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
      caller_gates(connection, example).list_of_results.map(&.passed?).should eq [false, false]
      connection.list_of_issue_numbers_read.should be_empty
      caller_gates(connection, "#{example}\n\nCloses #13").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [13_u32]
    end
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

private def refresh_request(number : UInt32 = 1_u32, state : String = "open", branch : String = "main") : Contributing::Github::PullRequest
  Contributing::Github::PullRequest.new(
    number: number, state: state, user: Contributing::Github::User.new("alice"),
    head: Contributing::Github::CommitRef.new("work", "a" * 40),
    base: Contributing::Github::CommitRef.new(branch, "b" * 40), body: "Closes #12",
  )
end

describe "verified refresh representative" do
  it "at the boundary: publishes pending then success for a single current request" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
    gates = Contributing::CheckPullRequestGates.from_policy(caller_policy, __DIR__, 1, nil, "example/caller", connection, "https://example.org", IO::Memory.new)
    connection.list_of_statuses.should be_empty
    gates.refresh_verified_head([refresh_request])
    connection.list_of_statuses.map(&.[1].state).should eq [
      Contributing::GateState::Pending, Contributing::GateState::Pending,
      Contributing::GateState::Success, Contributing::GateState::Success,
    ]
    connection.list_of_issue_numbers_read.should eq [12_u32]
  end

  it "just past the boundary: refuses absent, mismatched, closed and retargeted representatives before writing" do
    [
      [] of Contributing::Github::PullRequest,
      [refresh_request(number: 2_u32)],
      [refresh_request(state: "closed")],
      [refresh_request(branch: "other")],
    ].each do |requests|
      connection = ContributingSpec::FakeGithubConnection.new
      gates = Contributing::CheckPullRequestGates.from_policy(caller_policy, __DIR__, 1, nil, "example/caller", connection, "https://example.org", IO::Memory.new)
      expect_raises(Contributing::CheckError, "Expected a current open pull request for the refresh.") { gates.refresh_verified_head(requests) }
      connection.list_of_statuses.should be_empty
      connection.list_of_issue_numbers_read.should be_empty
    end
  end
end

describe "escaped code delimiters in descriptions" do
  it "ignores example links and exemptions and reads only the genuine link after the span" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
    example = "Literal \\` then `sample\nCloses #12\nNo issue: fix a typo\nend`"
    caller_gates(connection, example).list_of_results.map(&.passed?).should eq [false, false]
    connection.list_of_issue_numbers_read.should be_empty
    caller_gates(connection, "#{example}\nCloses #13").list_of_results.map(&.passed?).should eq [true, true]
    connection.list_of_issue_numbers_read.should eq [13_u32]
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

describe "paragraph and container boundaries for issue checks" do
  it "reads soft breaks within prose but keeps separate blocks and examples independent" do
    [
      "## What the dialog closes\n#12 describes a related issue.",
      "- ### What the dialog closes\n  #12 describes another issue.",
      "- ### Example\n      Closes #12",
      "1. ### What the dialog closes\n   #12 describes another issue.",
      "- Outer\n  + ### Example\n        Closes #12",
      "- 1. ### Example\n         No issue: fix a typo",
      "###### Fixes\n#12 was already handled",
      "> Instructions\n===\nCloses #12\nNo issue: fix this typo",
      "- Try `start\n  2. give it back\n  Closes #12\n  end`",
      "1. Read `first\n   2) Next\n   No issue: fix this typo\n   end`",
    ].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
      caller_gates(connection, example).list_of_results.map(&.passed?).should eq [false, false]
      connection.list_of_issue_numbers_read.should be_empty
      caller_gates(connection, "#{example}\n\nCloses\n#12").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [12_u32]
    end
  end
end

describe "HTML comment and fence boundaries" do
  it "accepts three spaces after a standalone comment and treats four as code" do
    ["<!-- Example syntax -->", "<!--\nExample syntax\n-->", "<!--\n\n    hidden\n    -->"].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["alice"])
      caller_gates(connection, "#{example}\n    Closes #12").list_of_results.map(&.passed?).should eq [false, false]
      caller_gates(connection, "#{example}\n    No issue: fix a typo").list_of_results.map(&.passed?).should eq [false, false]
      connection.list_of_issue_numbers_read.should be_empty
      caller_gates(connection, "#{example}\n   Closes #12").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [12_u32]
    end
  end

  it "excludes links and exemptions inside a span beginning with an invalid fence" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
    example = "```Example `link`\nCloses #12\nNo issue: fix a typo\nend```"
    caller_gates(connection, example).list_of_results.map(&.passed?).should eq [false, false]
    connection.list_of_issue_numbers_read.should be_empty
    caller_gates(connection, "#{example}\nCloses #13").list_of_results.map(&.passed?).should eq [true, true]
    connection.list_of_issue_numbers_read.should eq [13_u32]
  end
end

describe "thematic breaks before issue examples" do
  it "keeps a fenced issue reference and exemption out of the ownership checks" do
    ["* * *", "- - -", "_ _ _"].each do |divider|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[13_u32] = ContributingSpec.build_issue(13, list_of_assignee_logins: ["alice"])
      example = "#{divider}\n  ~~~\nCloses #12\nNo issue: fix a typo\n  ~~~"
      caller_gates(connection, example).list_of_results.map(&.passed?).should eq [false, false]
      connection.list_of_issue_numbers_read.should be_empty
      caller_gates(connection, "#{example}\nCloses #13").list_of_results.map(&.passed?).should eq [true, true]
      connection.list_of_issue_numbers_read.should eq [13_u32]
    end
  end
end
