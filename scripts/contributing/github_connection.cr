require "./github_request_failed"
require "./unconfirmed_assignment"
require "./gate_result"
require "./github/comment"
require "./github/commit_comparison"
require "./github/issue"
require "./github/pull_request"
require "./github/review"
require "./github/timeline_event"

module Contributing
  # What the contributor process reads from and writes to one GitHub
  # repository. `GithubRestConnection` talks to the API; the specs use an
  # in-memory connection, and `--dry-run` prints writes instead of making them.
  abstract class GithubConnection
    # Returns the remaining API allowance after the most recent response.
    abstract def remaining_requests : UInt32

    # Returns issue (or pull request thread) *number*. Raises
    # `GithubRequestFailed` when it does not exist.
    abstract def issue(number : UInt32) : Github::Issue

    # Returns every comment on issue or pull request *number*, oldest first.
    abstract def list_of_comments(number : UInt32) : Array(Github::Comment)

    # Returns every timeline event of issue *number*, oldest first.
    abstract def list_of_timeline_events(number : UInt32) : Array(Github::TimelineEvent)

    # Returns every open issue (pull requests left out) labeled *label_name*.
    abstract def list_of_open_issues_labeled(label_name : String) : Array(Github::Issue)

    # Returns pull request *number*.
    abstract def pull_request(number : UInt32) : Github::PullRequest

    # Returns every open pull request to *branch_name*.
    abstract def list_of_open_pull_requests_to(branch_name : String) : Array(Github::PullRequest)

    # Returns what commit *head_sha* changes against *branch_name*.
    abstract def comparison_with_branch(branch_name : String, head_sha : String) : Github::CommitComparison

    # Returns every review of pull request *number*, oldest first.
    abstract def list_of_reviews(number : UInt32) : Array(Github::Review)

    # Posts *body* as a comment on issue or pull request *number*.
    abstract def add_comment(number : UInt32, body : String) : Nil

    # Assigns *login* to issue *number*. Returns true when GitHub accepted
    # the assignment (it quietly skips someone it may not assign).
    abstract def add_assignee(number : UInt32, login : String) : Bool

    # Removes *login* from the assignees of issue *number*.
    abstract def remove_assignee(number : UInt32, login : String) : Array(String)

    # Reads an authoritative assignment list after an inconclusive write.
    def confirmed_assignee_logins(number : UInt32) : Array(String)
      issue(number).list_of_assignee_logins
    rescue error : CheckError
      # Missing assignee data cannot establish whether a removal succeeded.
      # Preserve the diagnostic for the sweep and its recovery handoff.
      raise UnconfirmedAssignment.new(error.message)
    end

    # Returns GitHub's confirmed remaining holders. On a lost response, read
    # back the issue rather than repeating a potentially completed removal.
    def release_assignee(number : UInt32, login : String) : Array(String)
      remaining = begin
        remove_assignee(number, login)
      rescue GithubRequestFailed | JSON::ParseException | IO::Error
        confirmed_assignee_logins(number)
      end
      raise CheckError.new("GitHub still lists @#{login} on ##{number}.") if remaining.includes?(login)
      remaining
    end

    # Adds the label *label_name* to issue *number*.
    abstract def add_label(number : UInt32, label_name : String) : Nil

    # Removes the label *label_name* from issue *number*, if it is there.
    abstract def remove_label(number : UInt32, label_name : String) : Nil

    # Sets *result* as a commit status on commit *sha*, linking *target_url*.
    abstract def set_status(sha : String, result : GateResult, target_url : String) : Nil
  end
end
