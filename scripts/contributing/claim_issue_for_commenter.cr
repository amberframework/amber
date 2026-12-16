require "./repository_policy"
require "./claim_rules"
require "./github_connection"

module Contributing
  # When someone comments `/claim` on an open issue nobody holds, assigns
  # them, adds the `#{@policy.claim_label}` label and replies with what the claim means and
  # when it lapses. When the issue is closed or someone else holds it,
  # replies with why not and changes nothing.
  class ClaimIssueForCommenter
    # Set immediately before an ownership or claim-label write, including
    # writes whose outcome might be unknown if GitHub stops responding.
    getter? change_attempted : Bool = false

    # Whether the commenter holds the issue when the claim ends: newly
    # assigned, or assigned already. Set only after GitHub accepted the
    # assignment.
    getter? commenter_holds_the_issue : Bool = false

    def initialize(@issue_number : UInt32, @commenter_login : String, @connection : GithubConnection, @output : IO, @policy : RepositoryPolicy = RepositoryPolicy.new)
    end

    def perform : Nil
      @change_attempted = false
      @commenter_holds_the_issue = false
      issue = @connection.issue(@issue_number)
      commenter = "@#{@commenter_login}"

      unless issue.open?
        reply("#{commenter}, this issue is closed, so it cannot be claimed. Pick an open issue, or ask here for this one to be reopened.")
        return
      end

      if issue.assigned_to?(@commenter_login)
        @commenter_holds_the_issue = true
        unless issue.has_label?(@policy.claim_label)
          @change_attempted = true
          @connection.add_label(@issue_number, @policy.claim_label)
        end
        reply("#{commenter}, you already hold this issue. Comment `/release` on a line of its own when you stop.")
        return
      end

      list_of_holders = issue.list_of_assignee_logins
      unless list_of_holders.empty?
        holders = list_of_holders.map { |login| "@#{login}" }.join(", ")
        reply("#{commenter}, this issue is already claimed by #{holders}, so it stays with them. Pick another issue, or ask #{holders} here whether they want help. #{ClaimRules.lapse_rule}")
        return
      end

      if issue.has_label?(@policy.claim_label)
        reply("#{commenter}, this issue carries the `#{@policy.claim_label}` label with no assignee, so someone holds it outside this workflow. A maintainer will say here who holds it; until then, pick another issue.")
        return
      end

      @change_attempted = true
      unless @connection.add_assignee(@issue_number, @commenter_login)
        @change_attempted = false
        reply("#{commenter}, GitHub did not accept you as an assignee, so the claim is not recorded. A maintainer will assign you; until then, nobody else can see the claim.")
        return
      end
      @commenter_holds_the_issue = true
      @connection.add_label(@issue_number, @policy.claim_label)
      reply(<<-MARKDOWN)
        #{commenter} now holds this issue: you are assigned and it carries the `#{@policy.claim_label}` label, so other contributors and their agents will pick other work.

        Next: open a draft pull request against `#{@policy.branch}` with `Closes ##{@issue_number}` in its description at your first commit (the take-work skill, step 8).

        #{ClaimRules.lapse_rule}

        Stopping, or done without a pull request? Comment `/release` on a line of its own.
        MARKDOWN
    end

    private def reply(body : String) : Nil
      @connection.add_comment(@issue_number, body)
      @output.puts "Replied on ##{@issue_number}: #{body.lines.first}"
    end
  end
end
