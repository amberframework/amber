require "./repository_policy"
require "./check_pull_request_gates"
require "./github_connection"

module Contributing
  # When a first-time contributor opens a pull request, posts one comment
  # naming what the pull request must show and what blocks a merge today,
  # so they and their agent see the next step. Posts nothing for returning
  # contributors, for bots, or when the comment is already there.
  class GreetFirstTimePullRequest
    MARKER = "<!-- amber-contributor-process:pull-request-greeting -->"

    def initialize(@pull_request_number : UInt32, @repository : String, @connection : GithubConnection, @output : IO, @policy : RepositoryPolicy = RepositoryPolicy.new)
    end

    def perform : Nil
      pull_request = @connection.pull_request(@pull_request_number)
      unless pull_request.from_a_first_time_contributor? && !pull_request.user.bot?
        @output.puts "##{@pull_request_number} is from @#{pull_request.user.login} (#{pull_request.author_association}); the greeting is for first-time contributors."
        return
      end
      if @connection.list_of_comments(@pull_request_number).any?(&.body.includes?(MARKER))
        @output.puts "##{@pull_request_number} already has the greeting."
        return
      end
      @connection.add_comment(@pull_request_number, greeting)
      @output.puts "Greeted ##{@pull_request_number}."
    end

    private def greeting : String
      unless @repository == "amberframework/amber"
        return <<-MARKDOWN
        #{MARKER}
        Welcome! For a pull request to `#{@policy.branch}`, add `## Issue` and `Closes #N` for an open issue assigned to you. Comment `/claim` on the issue to take it. If an issue does not apply, explain why in at least three words after `No issue:`. Read `gh pr checks #{@pull_request_number} -R #{@repository}` for the checks that apply. After claiming, comment `/recheck` here.
        MARKDOWN
      end
      blob = "https://github.com/#{@repository}/blob/#{@policy.branch}"
      <<-MARKDOWN
      #{MARKER}
      **Welcome, and thank you.** Five contributor-process checks run on every pull request to `#{@policy.branch}`, beside CI. They tell you what is still missing and what to do next; a person decides the merge. Read them with `gh pr checks #{@pull_request_number} -R #{@repository}`.

      - `#{CheckDescriptionHasEverySection::CONTEXT}`: every section of the [pull request template](#{blob}/.github/pull_request_template.md) filled in ("None" where nothing applies), with the current `rules_version`.
      - `#{CheckIssueIsLinked::CONTEXT}`: `Closes #N` under Issue, or a line `No issue: <why>`.
      - `#{CheckIssueIsClaimedByAuthor::CONTEXT}`: that issue is assigned to you. Comment `/claim` on the issue to claim it.
      - `#{CheckAuthorGateIsReadyForHead::CONTEXT}`: your result from the pre-review skill, posted here as a comment, naming this pull request's current head commit and ending `Verdict: READY`. Each push needs a fresh one. A change to Markdown files only, outside SECURITY.md's list, passes without it.
      - `#{CheckAlwaysReviewedPathsAreApproved::CONTEXT}`: when you change a path [SECURITY.md](#{blob}/SECURITY.md) lists, a maintainer named in [MAINTAINERS.md](#{blob}/MAINTAINERS.md) approves this head.

      What blocks a merge today, and what starts blocking later: [CONTRIBUTING](#{blob}/.github/CONTRIBUTING.md#what-blocks-a-merge-today-and-what-starts-blocking-later). The checks run again on every push and description edit; a `/claim` by you reruns them on its own; after anything else (a release, an approval), comment `/recheck` here.

      Agents: read [AGENTS.md](#{blob}/AGENTS.md) and the [skills for each stage](#{blob}/.claude/skills/README.md) (prepare-pull-request, then pre-review) before you push again, and show the person you work for every comment before you post it.
      MARKDOWN
    end
  end
end
