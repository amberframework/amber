require "./gate_result"
require "./github/comment"
require "./pre_review_result_in_comment"

module Contributing
  # Gate: the author posted the pre-review skill's result as a comment, and
  # their newest result names the pull request's current head, the current
  # rules_version, and `Verdict: READY`. The result is the author's own
  # report; this gate shows that it was given for this exact commit, not
  # that it is true. CI and review judge the change itself.
  class CheckAuthorGateIsReadyForHead
    CONTEXT = "contributor-process/author-gate"

    def initialize(@list_of_comments : Array(Github::Comment), @author_login : String, @head_sha : String, @rules_version : Int32)
    end

    def perform : GateResult
      newest_result = @list_of_comments
        .select { |comment| comment.user.login == @author_login }
        .map { |comment| PreReviewResultInComment.new(comment.body) }
        .select(&.holds_a_result?)
        .last?
      short_head = @head_sha[0, 7]
      how_to_run = "Run the pre-review skill (.claude/skills/pre-review/SKILL.md) on head #{@head_sha} and post its whole result as a comment on this pull request."

      unless newest_result
        return failure("No pre-review result from @#{@author_login} yet. Run pre-review on #{short_head} and post its result here.", how_to_run)
      end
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
      GateResult.new(CONTEXT, GateState::Success, "pre-review READY for head #{short_head}, rules_version #{@rules_version} (the author's report).")
    end

    private def failure(summary : String, detail : String) : GateResult
      GateResult.new(CONTEXT, GateState::Failure, summary, [summary, detail])
    end
  end
end
