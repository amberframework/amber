require "./gate_result"
require "./github/comment"
require "./listed_maintainers"
require "./pre_review_result_in_comment"

module Contributing
  # Status: the pull request carries a pre-review result, posted as a comment
  # by its author or by a maintainer MAINTAINERS.md lists (for a bot's pull
  # request, or one whose author stopped answering). The newest such result
  # names the current head, the current rules_version, and `Verdict: READY`.
  # The result is a person's report; this status shows that it was given for
  # this exact commit, not that it is true. CI and review judge the change.
  # A change to documentation only needs no result.
  class CheckAuthorGateIsReadyForHead
    CONTEXT = "contributor-process/author-gate"

    def initialize(
      @list_of_comments : Array(Github::Comment),
      @author_login : String,
      @head_sha : String,
      @rules_version : UInt32,
      @listed_maintainers : ListedMaintainers,
      @changes_only_documentation : Bool,
    )
    end

    def perform : GateResult
      if @changes_only_documentation
        return GateResult.new(CONTEXT, GateState::Success, "docs only: every changed file is Markdown outside SECURITY.md's list.")
      end

      short_head = @head_sha[0, 7]
      how_to_run = "Run the pre-review skill (.claude/skills/pre-review/SKILL.md) on head #{@head_sha} and post its whole result as a comment on this pull request."

      newest_comment = newest_comment_with_a_result
      unless newest_comment
        return failure("No pre-review result from @#{@author_login} yet. Run pre-review on #{short_head} and post its result here.",
          "#{how_to_run} A maintainer listed in MAINTAINERS.md may post it when the author is a bot or has stopped answering.")
      end
      newest_result = PreReviewResultInComment.new(newest_comment.body)
      unless newest_result.head_sha == @head_sha
        stated_head = newest_result.head_sha || "no head"
        return failure("The newest pre-review result is for #{stated_head[0, 7]}, not head #{short_head}. Run it again and post it.",
          "Each push needs a fresh result, because the result describes one commit. #{how_to_run}")
      end
      unless newest_result.rules_version == @rules_version
        return failure("The pre-review result applied rules_version #{newest_result.rules_version || "none"}; the rules are at #{@rules_version}. Run it again.", how_to_run)
      end
      unless newest_result.ready?
        return failure("The pre-review verdict is #{newest_result.verdict || "missing"}. Fix each FAIL, push, run pre-review again and post it.",
          "Mark the pull request ready for review only after a READY verdict. #{how_to_run}")
      end
      GateResult.new(CONTEXT, GateState::Success, "pre-review READY for head #{short_head}, rules_version #{@rules_version} (@#{newest_comment.user.login}'s report).")
    end

    # Comments arrive oldest first, so the last match is the newest.
    private def newest_comment_with_a_result : Github::Comment?
      @list_of_comments.reverse_each do |comment|
        next unless may_post_the_result?(comment.user.login)
        return comment if PreReviewResultInComment.new(comment.body).holds_a_result?
      end
      nil
    end

    private def may_post_the_result?(login : String) : Bool
      login == @author_login || @listed_maintainers.includes?(login)
    end

    private def failure(summary : String, detail : String) : GateResult
      GateResult.new(CONTEXT, GateState::Failure, summary, [summary, detail])
    end
  end
end
