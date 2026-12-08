require "./always_reviewed_paths"
require "./gate_result"
require "./github/changed_file"
require "./github/review"

module Contributing
  # Gate: a pull request that changes a path SECURITY.md lists as always
  # reviewed has an approval, on its current head, from a maintainer other
  # than its author. Each reviewer's newest verdict counts (a request for
  # changes after an approval withdraws it).
  class CheckAlwaysReviewedPathsAreApproved
    CONTEXT = "contributor-process/maintainer-review"

    # The most paths named in the status line; the run summary lists all.
    PATHS_IN_SUMMARY = 2

    # *list_of_maintainer_logins* holds the reviewers who have write access
    # or more.
    def initialize(
      @list_of_changed_files : Array(Github::ChangedFile),
      @always_reviewed_paths : AlwaysReviewedPaths,
      @list_of_reviews : Array(Github::Review),
      @list_of_maintainer_logins : Array(String),
      @author_login : String,
      @head_sha : String,
    )
    end

    def perform : GateResult
      list_of_covered_paths = @always_reviewed_paths.list_of_paths_covered(@list_of_changed_files.flat_map(&.list_of_paths)).uniq
      if list_of_covered_paths.empty?
        return GateResult.new(CONTEXT, GateState::Success, "No path SECURITY.md lists as always reviewed changed.")
      end

      approving_maintainer = newest_verdict_by_reviewer.find do |login, review|
        login != @author_login && @list_of_maintainer_logins.includes?(login) && review.approval? && review.commit_id == @head_sha
      end
      if approving_maintainer
        return GateResult.new(CONTEXT, GateState::Success, "Always-reviewed paths approved by @#{approving_maintainer[0]} at #{@head_sha[0, 7]}.")
      end

      named_paths = list_of_covered_paths.first(PATHS_IN_SUMMARY).join(", ")
      named_paths += " and #{list_of_covered_paths.size - PATHS_IN_SUMMARY} more" if list_of_covered_paths.size > PATHS_IN_SUMMARY
      GateResult.new(CONTEXT, GateState::Failure,
        "Changes #{named_paths}: needs a maintainer's approval on this head.",
        [
          "This pull request changes paths SECURITY.md lists as always reviewed: #{list_of_covered_paths.join(", ")}.",
          "A maintainer other than @#{@author_login} must approve it with a GitHub review on head #{@head_sha}. A push after the approval needs a new approval.",
          "Author: nothing to do but wait; say in the description why these paths change. Maintainer: after approving, comment `/recheck` on this pull request.",
        ])
    end

    # Returns each reviewer's newest approval, request for changes or
    # dismissal, keyed by login.
    private def newest_verdict_by_reviewer : Hash(String, Github::Review)
      verdicts = {} of String => Github::Review
      @list_of_reviews.each do |review|
        reviewer = review.user
        next unless reviewer && review.verdict?
        verdicts[reviewer.login] = review
      end
      verdicts
    end
  end
end
