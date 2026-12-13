require "./github_connection"

module Contributing
  # Reads through another connection and prints each write instead of
  # making it, so a run can be tried against real data without changing
  # anything on GitHub.
  class DryRunGithubConnection < GithubConnection
    # Commands may remove multiple holders from one issue in a single run.
    # Track the preview locally so a later removal cannot restore an earlier one.
    @projected_holders = {} of UInt32 => Array(String)

    # Uses the allowance reported by the real reads.
    def remaining_requests : UInt32
      @reading_connection.remaining_requests
    end

    def initialize(@reading_connection : GithubConnection, @output : IO)
    end

    def issue(number : UInt32) : Github::Issue
      @reading_connection.issue(number)
    end

    def list_of_comments(number : UInt32) : Array(Github::Comment)
      @reading_connection.list_of_comments(number)
    end

    def list_of_timeline_events(number : UInt32) : Array(Github::TimelineEvent)
      @reading_connection.list_of_timeline_events(number)
    end

    def list_of_open_issues_labeled(label_name : String) : Array(Github::Issue)
      @reading_connection.list_of_open_issues_labeled(label_name)
    end

    def pull_request(number : UInt32) : Github::PullRequest
      @reading_connection.pull_request(number)
    end

    def list_of_open_pull_requests_to(branch_name : String) : Array(Github::PullRequest)
      @reading_connection.list_of_open_pull_requests_to(branch_name)
    end

    def comparison_with_branch(branch_name : String, head_sha : String) : Github::CommitComparison
      @reading_connection.comparison_with_branch(branch_name, head_sha)
    end

    def list_of_reviews(number : UInt32) : Array(Github::Review)
      @reading_connection.list_of_reviews(number)
    end

    def add_comment(number : UInt32, body : String) : Nil
      @output.puts "dry run: would comment on ##{number}:"
      @output.puts body
    end

    def add_assignee(number : UInt32, login : String) : Bool
      @output.puts "dry run: would assign @#{login} to ##{number}"
      holders = projected_holders(number)
      holders << login unless holders.includes?(login)
      true
    end

    # Reports the projected assignees while keeping GitHub unchanged.
    def remove_assignee(number : UInt32, login : String) : Array(String)
      @output.puts "dry run: would unassign @#{login} from ##{number}"
      holders = projected_holders(number)
      holders.delete(login)
      holders.dup
    end

    # Exposes this preview's current state without changing its backing issue.
    def confirmed_assignee_logins(number : UInt32) : Array(String)
      projected_holders(number).dup
    end

    private def projected_holders(number : UInt32) : Array(String)
      @projected_holders[number] ||= @reading_connection.confirmed_assignee_logins(number)
    end

    def add_label(number : UInt32, label_name : String) : Nil
      @output.puts "dry run: would label ##{number} `#{label_name}`"
    end

    def remove_label(number : UInt32, label_name : String) : Nil
      @output.puts "dry run: would remove the label `#{label_name}` from ##{number}"
    end

    def set_status(sha : String, result : GateResult, target_url : String) : Nil
      @output.puts "dry run: would set #{result.context} = #{result.state.to_api_state} on #{sha}: #{result.status_description}"
    end
  end
end
