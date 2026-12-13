require "../../../scripts/contributing/github_connection"
require "../../../scripts/contributing/github_request_failed"

# Shared builders and the in-memory repository for the contributor-process specs.
module ContributingSpec
  # An in-memory repository for the contributor-process specs: it answers
  # reads from what a spec put in, applies writes to that state, and records
  # every write so a spec can assert on it.
  class FakeGithubConnection < Contributing::GithubConnection
    property remaining_requests : UInt32 = 1_000_u32
    getter list_of_branches_read = [] of String
    getter list_of_pull_requests_read = [] of UInt32
    getter remaining_allowance_by_pull_request = {} of UInt32 => UInt32

    getter issues_by_number = {} of UInt32 => Contributing::Github::Issue
    getter comments_by_number = Hash(UInt32, Array(Contributing::Github::Comment)).new { |hash, key| hash[key] = [] of Contributing::Github::Comment }
    getter timeline_events_by_number = Hash(UInt32, Array(Contributing::Github::TimelineEvent)).new { |hash, key| hash[key] = [] of Contributing::Github::TimelineEvent }
    getter pull_requests_by_number = {} of UInt32 => Contributing::Github::PullRequest
    getter changed_files_by_sha = Hash(String, Array(Contributing::Github::ChangedFile)).new { |hash, key| hash[key] = [] of Contributing::Github::ChangedFile }
    getter reviews_by_number = Hash(UInt32, Array(Contributing::Github::Review)).new { |hash, key| hash[key] = [] of Contributing::Github::Review }
    getter list_of_logins_github_refuses_to_assign = [] of String

    # Each write, as one line: "comment #12: ...", "assign #12 @x", ...
    getter list_of_writes = [] of String

    # Every comment body posted, by issue number.
    getter posted_comments_by_number = Hash(UInt32, Array(String)).new { |hash, key| hash[key] = [] of String }

    # Every status set: {sha, result}.
    getter list_of_statuses = [] of {String, Contributing::GateResult}

    # Every issue number read, in order.
    getter list_of_issue_numbers_read = [] of UInt32

    # The error status GitHub answers with for an issue, by issue number.
    getter failing_status_codes_by_issue_number = {} of UInt32 => Int32

    def issue(number : UInt32) : Contributing::Github::Issue
      list_of_issue_numbers_read << number
      if status_code = failing_status_codes_by_issue_number[number]?
        raise Contributing::GithubRequestFailed.new(status_code, "GET issue #{number} answered #{status_code}")
      end
      issues_by_number[number]? || raise Contributing::GithubRequestFailed.new(404, "GET issue #{number} answered 404")
    end

    def list_of_comments(number : UInt32) : Array(Contributing::Github::Comment)
      comments_by_number[number]
    end

    # The issue whose timeline GitHub fails to answer for, if a spec sets one.
    property issue_number_with_a_failing_timeline : UInt32? = nil

    def list_of_timeline_events(number : UInt32) : Array(Contributing::Github::TimelineEvent)
      raise Contributing::GithubRequestFailed.new(502, "GET timeline of #{number} answered 502") if number == issue_number_with_a_failing_timeline
      timeline_events_by_number[number]
    end

    def list_of_open_issues_labeled(label_name : String) : Array(Contributing::Github::Issue)
      issues_by_number.values.select { |issue| issue.open? && issue.has_label?(label_name) && !issue.thread_of_a_pull_request? }
    end

    def pull_request(number : UInt32) : Contributing::Github::PullRequest
      list_of_pull_requests_read << number
      if remaining = remaining_allowance_by_pull_request[number]?
        self.remaining_requests = remaining
      end
      pull_requests_by_number[number]? || raise Contributing::GithubRequestFailed.new(404, "GET pull request #{number} answered 404")
    end

    def list_of_open_pull_requests_to(branch_name : String) : Array(Contributing::Github::PullRequest)
      list_of_branches_read << branch_name
      pull_requests_by_number.values.select { |pull_request| pull_request.state == "open" && pull_request.base.ref == branch_name }
    end

    def comparison_with_branch(branch_name : String, head_sha : String) : Contributing::Github::CommitComparison
      Contributing::Github::CommitComparison.new(changed_files_by_sha[head_sha])
    end

    def list_of_reviews(number : UInt32) : Array(Contributing::Github::Review)
      reviews_by_number[number]
    end

    def add_comment(number : UInt32, body : String) : Nil
      list_of_writes << "comment ##{number}"
      posted_comments_by_number[number] << body
    end

    def add_assignee(number : UInt32, login : String) : Bool
      return false if list_of_logins_github_refuses_to_assign.includes?(login)
      list_of_writes << "assign ##{number} @#{login}"
      change_issue(number) { |issue| with_assignees(issue, issue.list_of_assignees + [Contributing::Github::User.new(login)]) }
      true
    end

    property? ignore_removal : Bool = false
    property? lose_removal_response : Bool = false
    property? fail_confirmation_after_removal : Bool = false
    property new_holder_during_removal : String? = nil

    def remove_assignee(number : UInt32, login : String) : Array(String)
      list_of_writes << "unassign ##{number} @#{login}"
      unless ignore_removal?
        change_issue(number) { |issue| with_assignees(issue, issue.list_of_assignees.reject { |user| user.login == login }) }
      end
      if new_holder = new_holder_during_removal
        add_assignee(number, new_holder)
      end
      failing_status_codes_by_issue_number[number] = 502 if fail_confirmation_after_removal?
      raise Contributing::GithubRequestFailed.new(502, "Lost removal response") if lose_removal_response?
      issues_by_number[number].list_of_assignee_logins
    end

    def add_label(number : UInt32, label_name : String) : Nil
      list_of_writes << "label ##{number} #{label_name}"
      change_issue(number) { |issue| with_labels(issue, issue.list_of_labels + [Contributing::Github::Label.new(label_name)]) }
    end

    def remove_label(number : UInt32, label_name : String) : Nil
      list_of_writes << "unlabel ##{number} #{label_name}"
      change_issue(number) { |issue| with_labels(issue, issue.list_of_labels.reject { |label| label.name.downcase(:ascii) == label_name.downcase(:ascii) }) }
    end

    def set_status(sha : String, result : Contributing::GateResult, target_url : String) : Nil
      list_of_statuses << {sha, result}
    end

    # Returns the newest status set for *context*.
    def newest_status(context : String) : Contributing::GateResult?
      newest = list_of_statuses.reverse.find { |status| status[1].context == context }
      newest ? newest[1] : nil
    end

    private def change_issue(number : UInt32, & : Contributing::Github::Issue -> Contributing::Github::Issue) : Nil
      if issue = issues_by_number[number]?
        issues_by_number[number] = yield issue
      end
    end

    private def with_assignees(issue : Contributing::Github::Issue, list_of_assignees : Array(Contributing::Github::User)) : Contributing::Github::Issue
      Contributing::Github::Issue.new(
        number: issue.number, user: issue.user, created_at: issue.created_at, updated_at: issue.updated_at,
        title: issue.title, state: issue.state, body: issue.body, author_association: issue.author_association,
        list_of_assignees: list_of_assignees, list_of_labels: issue.list_of_labels, pull_request_link: issue.pull_request_link)
    end

    private def with_labels(issue : Contributing::Github::Issue, list_of_labels : Array(Contributing::Github::Label)) : Contributing::Github::Issue
      Contributing::Github::Issue.new(
        number: issue.number, user: issue.user, created_at: issue.created_at, updated_at: issue.updated_at,
        title: issue.title, state: issue.state, body: issue.body, author_association: issue.author_association,
        list_of_assignees: issue.list_of_assignees, list_of_labels: list_of_labels, pull_request_link: issue.pull_request_link)
    end
  end

  # The time every spec treats as now.
  NOW = Time.utc(2026, 12, 8, 12, 0, 0)

  # Builds an issue for a spec.
  def self.build_issue(
    number : UInt32,
    state : String = "open",
    list_of_assignee_logins : Array(String) = [] of String,
    list_of_label_names : Array(String) = [] of String,
    author_login : String = "reporter",
    created_at : Time = NOW - 30.days,
    updated_at : Time = NOW - 30.days,
    pull_request : Bool = false,
  ) : Contributing::Github::Issue
    Contributing::Github::Issue.new(
      number: number,
      user: Contributing::Github::User.new(author_login),
      created_at: created_at,
      updated_at: updated_at,
      state: state,
      list_of_assignees: list_of_assignee_logins.map { |login| Contributing::Github::User.new(login) },
      list_of_labels: list_of_label_names.map { |label_name| Contributing::Github::Label.new(label_name) },
      pull_request_link: pull_request ? Contributing::Github::PullRequestLink.new("https://github.com/amberframework/amber/pull/#{number}") : nil,
    )
  end

  # Builds a comment for a spec.
  def self.build_comment(body : String, author_login : String = "contributor", id : Int64 = 1_i64, author_association : String = "NONE", bot : Bool = false, created_at : Time = NOW) : Contributing::Github::Comment
    Contributing::Github::Comment.new(
      id: id,
      user: Contributing::Github::User.new(author_login, bot ? "Bot" : "User"),
      created_at: created_at,
      body: body,
      author_association: author_association,
    )
  end
end
