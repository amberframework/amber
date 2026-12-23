require "./repository_policy"
require "./claim_issue_for_commenter"
require "./commands_in_comment"
require "./github/comment"
require "./listed_maintainers"
require "./release_issue_for_commenter"

module Contributing
  # When someone comments on an issue, carries out the `/claim` or
  # `/release` on its own line in that comment. Comments by bots, and
  # comments on pull requests, are left alone (`/recheck` on a pull request
  # is the statuses job's).
  class RespondToIssueComment
    # Set immediately before an ownership or claim-label write, including
    # writes whose outcome might be unknown if GitHub stops responding.
    getter? change_attempted : Bool = false

    # Whether a `/claim` in the comment left its commenter holding the
    # issue, so the commenter's pull requests that close it can be judged
    # again (`RejudgePullRequestsClosingIssue`).
    getter? claim_held : Bool = false

    def initialize(
      @issue_number : UInt32,
      @thread_is_a_pull_request : Bool,
      @comment : Github::Comment,
      @listed_maintainers : ListedMaintainers,
      @connection : GithubConnection,
      @output : IO,
      @policy : RepositoryPolicy = RepositoryPolicy.new,
    )
    end

    def perform : Nil
      @change_attempted = false
      @claim_held = false
      if @comment.user.bot? || @thread_is_a_pull_request
        @output.puts "Comment #{@comment.id} is from a bot or on a pull request; nothing to do."
        return
      end
      commands = CommandsInComment.new(@comment.body)
      operation = if commands.asks_to_claim?
                    ClaimIssueForCommenter.new(@issue_number, @comment.user.login, @connection, @output, @policy)
                  elsif commands.asks_to_release?
                    ReleaseIssueForCommenter.new(@issue_number, @comment.user.login, @listed_maintainers.includes?(@comment.user.login), @connection, @output, @policy)
                  else
                    @output.puts "Comment #{@comment.id} holds no /claim or /release line."
                    return
                  end
      begin
        operation.perform
      ensure
        @change_attempted = operation.change_attempted?
        @claim_held = operation.is_a?(ClaimIssueForCommenter) && operation.commenter_holds_the_issue?
      end
    end

    # Writes the dispatcher outcome for the project job. The
    # ensure preserves recovery if only part of a claim operation completed.
    def perform_and_record(output_path : String) : Nil
      perform
    ensure
      File.write(output_path, "claim_changed=#{change_attempted?}\n", mode: "a")
    end
  end
end
