require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/greet_first_time_pull_request"
require "../../../scripts/contributing/greet_new_issue"

private def pull_request_from(association : String, bot : Bool = false) : Contributing::Github::PullRequest
  Contributing::Github::PullRequest.new(
    number: 99,
    user: Contributing::Github::User.new("newcomer", bot ? "Bot" : "User"),
    head: Contributing::Github::CommitRef.new("fix/12-short-name", "a" * 40),
    base: Contributing::Github::CommitRef.new("v2-dev", "c" * 40),
    author_association: association,
  )
end

private def greet_pull_request(connection : ContributingSpec::FakeGithubConnection) : Nil
  Contributing::GreetFirstTimePullRequest.new(99, "amberframework/amber", connection, IO::Memory.new).perform
end

describe Contributing::GreetNewIssue do
  it "names the caller branch and reserved label when explaining how to take the issue" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    policy = Contributing::RepositoryPolicy.new("alpha", "in progress", "none")
    Contributing::GreetNewIssue.new(12, "example/caller", connection, IO::Memory.new, policy).perform
    greeting = connection.posted_comments_by_number[12_u32].first
    greeting.should contain "Read this issue, its comments and linked pull requests."
    greeting.should contain "`in progress` label"
    greeting.should contain "against `alpha`"
    greeting.should contain "Closes #12"
    greeting.should contain "`/release`"
  end

  it "posts one comment naming /claim, the lapse rule, AGENTS.md and the take-work skill" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    Contributing::GreetNewIssue.new(12, "amberframework/amber", connection, IO::Memory.new).perform

    greeting = connection.posted_comments_by_number[12_u32].last
    greeting.should contain Contributing::GreetNewIssue::MARKER
    greeting.should contain "`/claim`"
    greeting.should contain "7 days"
    greeting.should contain "AGENTS.md"
    greeting.should contain "take-work"
    greeting.should contain "Closes #12"
  end

  it "posts nothing when the greeting is already there" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
    connection.comments_by_number[12_u32] << ContributingSpec.build_comment(Contributing::GreetNewIssue::MARKER + "\nhello", bot: true)
    Contributing::GreetNewIssue.new(12, "amberframework/amber", connection, IO::Memory.new).perform
    connection.list_of_writes.should be_empty
  end
end

describe Contributing::GreetFirstTimePullRequest do
  it "greets a first-time contributor with every gate, /recheck and the skills" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.pull_requests_by_number[99_u32] = pull_request_from("FIRST_TIME_CONTRIBUTOR")
    greet_pull_request(connection)

    greeting = connection.posted_comments_by_number[99_u32].last
    Contributing::CheckPullRequestGates::LIST_OF_CONTEXTS.each { |context| greeting.should contain context }
    greeting.should contain "`/recheck`"
    greeting.should contain "pre-review"
    greeting.should contain "gh pr checks 99"
  end

  it "does not greet a returning contributor" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.pull_requests_by_number[99_u32] = pull_request_from("CONTRIBUTOR")
    greet_pull_request(connection)
    connection.list_of_writes.should be_empty
  end

  it "does not greet a bot" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.pull_requests_by_number[99_u32] = pull_request_from("NONE", bot: true)
    greet_pull_request(connection)
    connection.list_of_writes.should be_empty
  end

  it "greets once" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.pull_requests_by_number[99_u32] = pull_request_from("FIRST_TIMER")
    greet_pull_request(connection)
    greet_pull_request(connection.tap { |fake| fake.comments_by_number[99_u32] << ContributingSpec.build_comment(fake.posted_comments_by_number[99_u32].last, bot: true) })
    connection.posted_comments_by_number[99_u32].size.should eq 1
  end
end
