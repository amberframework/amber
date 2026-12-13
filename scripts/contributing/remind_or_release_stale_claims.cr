require "./repository_policy"
require "json"
require "./check_error"
require "./claim_rules"
require "./github_connection"
require "./github_request_failed"

module Contributing
  # Once a day, for every open issue labeled `#{@policy.claim_label}`: asks each holder who
  # has been quiet for DAYS_BEFORE_THE_QUESTION days whether they are still
  # working on it, and releases a holder who has not answered
  # DAYS_AFTER_THE_QUESTION days after that question. Activity is a comment
  # from the holder on the issue, or an update to a pull request of theirs
  # that links the issue; the claim itself starts the clock.
  class RemindOrReleaseStaleClaims
    # Lists actual assignment changes even when a later comment or label fails.
    getter list_of_released_issue_numbers = [] of UInt32

    # A lost removal and confirmation leave the assignment uncertain. Treat
    # unassigned reservations as uncertain on later sweeps until resolved.
    getter list_of_unconfirmed_issue_numbers = [] of UInt32

    # Returns every affected issue, even when the sweep raised after a write.
    def list_of_issues_to_refresh : Array(UInt32)
      (list_of_released_issue_numbers + list_of_unconfirmed_issue_numbers).uniq!
    end

    def initialize(@connection : GithubConnection, @now : Time, @output : IO, @policy : RepositoryPolicy = RepositoryPolicy.new)
    end

    # Publishes the handoff even when a later read failed after a release.
    def perform_and_record(output_path : String) : Nil
      perform
    ensure
      File.write(output_path, "released_issues=#{list_of_issues_to_refresh.join(',')}\n", mode: "a")
    end

    # Reviews every claim, then raises `CheckError` naming the issues GitHub
    # gave no usable answer for, so one bad answer neither stops the rest nor
    # goes unseen.
    def perform : Nil
      list_of_failed_issue_numbers = [] of UInt32
      @connection.list_of_open_issues_labeled(@policy.claim_label).each do |issue|
        review_claims_on(issue)
      rescue error : CheckError | JSON::ParseException | IO::Error
        list_of_failed_issue_numbers << issue.number
        @output.puts "##{issue.number}: #{error.message}"
      end
      return if list_of_failed_issue_numbers.empty?
      raise CheckError.new("Could not review the claims on #{list_of_failed_issue_numbers.map { |number| "##{number}" }.join(", ")}; the next run tries again.")
    end

    private def review_claims_on(issue : Github::Issue) : Nil
      if issue.list_of_assignees.empty?
        @list_of_unconfirmed_issue_numbers << issue.number
        @output.puts "##{issue.number}: labeled `#{@policy.claim_label}` with no assignee; a maintainer decides who holds it."
        return
      end
      list_of_events = @connection.list_of_timeline_events(issue.number)
      issue.list_of_assignee_logins.each do |holder_login|
        review_claim(issue, holder_login, list_of_events)
      end
    end

    private def review_claim(issue : Github::Issue, holder_login : String, list_of_events : Array(Github::TimelineEvent)) : Nil
      last_activity = last_activity_of(holder_login, issue, list_of_events)
      question_time = last_question_time(holder_login, list_of_events)

      if question_time && question_time > last_activity
        if @now - question_time >= ClaimRules::DAYS_AFTER_THE_QUESTION.days
          release(issue.number, holder_login) if still_expired?(issue.number, holder_login)
          return
        end
        @output.puts "##{issue.number}: asked @#{holder_login} on #{question_time.to_s("%F")}; waiting."
      elsif @now - last_activity >= ClaimRules::DAYS_BEFORE_THE_QUESTION.days
        ask(issue.number, holder_login, last_activity)
      else
        @output.puts "##{issue.number}: @#{holder_login} was active on #{last_activity.to_s("%F")}."
      end
    end

    # A manual edit or a queued renewal can invalidate the earlier snapshot.
    # Check both current ownership and the latest activity before removal.
    private def still_expired?(number : UInt32, holder_login : String) : Bool
      current = @connection.issue(number)
      return false unless current.open? && current.has_label?(@policy.claim_label) && current.assigned_to?(holder_login)
      events = @connection.list_of_timeline_events(number)
      question = last_question_time(holder_login, events)
      return false unless question
      question > last_activity_of(holder_login, current, events) &&
        @now - question >= ClaimRules::DAYS_AFTER_THE_QUESTION.days
    end

    private def last_activity_of(holder_login : String, issue : Github::Issue, list_of_events : Array(Github::TimelineEvent)) : Time
      list_of_activity_times = [issue.created_at]
      list_of_events.each do |event|
        event_time = event.created_at
        if event_time && (event.assignment_of?(holder_login) || event.comment_by?(holder_login))
          list_of_activity_times << event_time
        end
        mentioning_pull_request = event.mentioning_pull_request?
        if mentioning_pull_request && mentioning_pull_request.user.login == holder_login
          list_of_activity_times << mentioning_pull_request.updated_at
        end
      end
      list_of_activity_times.max
    end

    # Returns when this workflow last asked *holder_login* the question, or
    # nil. Only the workflow's own comments count, so nobody can start the
    # clock by pasting the marker.
    private def last_question_time(holder_login : String, list_of_events : Array(Github::TimelineEvent)) : Time?
      marker = ClaimRules.question_marker(holder_login)
      list_of_question_times = list_of_events.compact_map do |event|
        author = event.user
        next unless event.event == "commented" && author && author.actions_bot?
        next unless (event.body || "").includes?(marker)
        event.created_at
      end
      list_of_question_times.max?
    end

    private def ask(issue_number : UInt32, holder_login : String, last_activity : Time) : Nil
      release_date = (@now + ClaimRules::DAYS_AFTER_THE_QUESTION.days).to_s("%F")
      @connection.add_comment(issue_number, <<-MARKDOWN)
        #{ClaimRules.question_marker(holder_login)}
        @#{holder_login}, are you still working on this? The last activity from you was on #{last_activity.to_s("%F")}. Reply here, or push to your pull request, to keep the claim. With no answer by #{release_date}, the claim is released and the issue is open to anyone. Comment `/release` to give it back now.
        MARKDOWN
      @output.puts "##{issue_number}: asked @#{holder_login}."
    end

    private def release(issue_number : UInt32, holder_login : String) : Nil
      list_of_remaining_holders = begin
        @connection.release_assignee(issue_number, holder_login)
      rescue error : UnconfirmedAssignment | GithubRequestFailed | JSON::ParseException | IO::Error
        @list_of_unconfirmed_issue_numbers << issue_number
        raise error
      end
      @list_of_released_issue_numbers << issue_number
      unless list_of_remaining_holders.empty?
        remaining = list_of_remaining_holders.map { |login| "@#{login}" }.join(", ")
        @connection.add_comment(issue_number, "Released @#{holder_login}'s claim. This issue remains claimed by #{remaining}.")
        @output.puts "##{issue_number}: released @#{holder_login}."
        return
      end
      @connection.remove_label(issue_number, @policy.claim_label)
      @connection.add_comment(issue_number, "Released @#{holder_login}'s claim: no answer #{ClaimRules::DAYS_AFTER_THE_QUESTION} days after the question above. This issue is open to anyone: comment `/claim` on a line of its own to take it. Any branch already pushed stays, and the next person may build on it with credit.")
      @output.puts "##{issue_number}: released @#{holder_login}."
    end
  end
end
