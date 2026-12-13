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
      if @comment.user.bot? || @thread_is_a_pull_request
        @output.puts "Comment #{@comment.id} is from a bot or on a pull request; nothing to do."
        return
      end
      commands = CommandsInComment.new(@comment.body)
      if commands.asks_to_claim?
        ClaimIssueForCommenter.new(@issue_number, @comment.user.login, @connection, @output, @policy).perform
      elsif commands.asks_to_release?
        ReleaseIssueForCommenter.new(@issue_number, @comment.user.login, @listed_maintainers.includes?(@comment.user.login), @connection, @output, @policy).perform
      else
        @output.puts "Comment #{@comment.id} holds no /claim or /release line."
      end
    end
  end
end
