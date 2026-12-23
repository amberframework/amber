require "./repository_policy"
require "./claim_rules"
require "./github_connection"

module Contributing
  # When the holder of a claim, or a listed maintainer, comments `/release`,
  # removes the holder (a maintainer's release removes every holder) and the
  # `claimed` label, and replies that the issue is open to anyone. Anyone
  # else gets a reply naming who may release it.
  class ReleaseIssueForCommenter
    # Set immediately before an ownership or claim-label write, including
    # writes whose outcome might be unknown if GitHub stops responding.
    getter? change_attempted : Bool = false

    def initialize(@issue_number : UInt32, @commenter_login : String, @commenter_is_a_maintainer : Bool, @connection : GithubConnection, @output : IO, @policy : RepositoryPolicy = RepositoryPolicy.new)
    end

    def perform : Nil
      @change_attempted = false
      issue = @connection.issue(@issue_number)
      commenter = "@#{@commenter_login}"
      list_of_holders = issue.list_of_assignee_logins

      if list_of_holders.empty? && issue.has_label?(@policy.claim_label) && @commenter_is_a_maintainer
        # A maintainer may release a label-only reservation. Confirm that
        # GitHub actually supplied an empty list before retiring that label.
        unless @connection.confirmed_assignee_logins(@issue_number).empty?
          reply("#{commenter}, the assignment changed during confirmation. The claim remains in place. Check the current holders before retrying.")
          return
        end
      end

      if list_of_holders.empty? && !issue.has_label?(@policy.claim_label)
        reply("#{commenter}, nobody holds this issue, so there is nothing to release. Comment `/claim` to take it.")
        return
      end

      list_of_released_logins =
        if issue.assigned_to?(@commenter_login)
          [@commenter_login]
        elsif @commenter_is_a_maintainer
          list_of_holders
        else
          holders = list_of_holders.map { |login| "@#{login}" }.join(", ")
          reply("#{commenter}, only the holder (#{holders.empty? ? "unknown" : holders}) or a maintainer can release this claim. Ask them here.")
          return
        end

      @change_attempted = true
      list_of_remaining_holders = list_of_holders
      list_of_released_logins.each do |login|
        list_of_remaining_holders = @connection.release_assignee(@issue_number, login)
      end
      released = list_of_released_logins.map { |login| "@#{login}" }.join(", ")
      unless list_of_remaining_holders.empty?
        remaining = list_of_remaining_holders.map { |login| "@#{login}" }.join(", ")
        reply("Released #{released}. This issue remains claimed by #{remaining}.")
        return
      end
      @connection.remove_label(@issue_number, @policy.claim_label)
      released = "the claim" if released.empty?
      reply("Released #{released}. This issue is open to anyone: comment `/claim` on a line of its own to take it. Any branch already pushed stays, and the next person may build on it with credit.")
    end

    private def reply(body : String) : Nil
      @connection.add_comment(@issue_number, body)
      @output.puts "Replied on ##{@issue_number}: #{body.lines.first}"
    end
  end
end
