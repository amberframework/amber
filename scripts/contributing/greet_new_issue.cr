require "./claim_rules"
require "./github_connection"

module Contributing
  # When an issue is opened, posts one comment that tells the person, and
  # any agent reading the thread, how to take the work: read the thread,
  # claim with `/claim`, open a draft pull request. Posts nothing when the
  # issue already has that comment.
  class GreetNewIssue
    MARKER = "<!-- amber-contributor-process:issue-greeting -->"

    def initialize(@issue_number : Int32, @repository : String, @connection : GithubConnection, @output : IO)
    end

    def perform : Nil
      issue = @connection.issue(@issue_number)
      if issue.thread_of_a_pull_request?
        @output.puts "##{@issue_number} is a pull request; issues only."
        return
      end
      if @connection.list_of_comments(@issue_number).any?(&.body.includes?(MARKER))
        @output.puts "##{@issue_number} already has the greeting."
        return
      end
      @connection.add_comment(@issue_number, greeting)
      @output.puts "Greeted ##{@issue_number}."
    end

    private def greeting : String
      blob = "https://github.com/#{@repository}/blob/v2-dev"
      <<-MARKDOWN
      #{MARKER}
      **How work on this issue starts** (the full guide: [CONTRIBUTING](#{blob}/.github/CONTRIBUTING.md#claiming-and-releasing-work)).

      1. Read this issue, every comment, and every pull request linked to it. If it has an assignee or the `claimed` label, someone holds it: pick another issue, or ask them here whether they want help.
      2. To take it, comment `/claim` on a line of its own. A workflow assigns you, adds the `claimed` label, and replies with what the claim means. `/release` gives it back. No reply after a few minutes? Comment again.
      3. Open a draft pull request against `v2-dev` with `Closes ##{@issue_number}` at your first commit.

      #{ClaimRules.lapse_rule}

      Agents: read [AGENTS.md](#{blob}/AGENTS.md) and run the take-work skill (`.claude/skills/take-work/SKILL.md`) before writing any code, and show the person you work for every comment before you post it.
      MARKDOWN
    end
  end
end
