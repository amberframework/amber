require "./always_reviewed_paths"
require "./gate_result"
require "./github/changed_file"
require "./github/comment"
require "./github/review"
require "./listed_maintainers"

module Contributing
  # Gate: a pull request that changes a path SECURITY.md lists as always
  # reviewed carries the recorded approval of a maintainer MAINTAINERS.md
  # lists, for its current head. The approval is an approving GitHub review
  # of the head from a listed maintainer other than the author (each
  # reviewer's newest verdict counts, so a later request for changes
  # withdraws it). When the author is a listed maintainer, whose agents work
  # under that account, it may instead be that maintainer's comment holding a
  # line `Approved: <full head SHA>`; the independent review that goes with
  # it is a person's judgment, which no workflow can check.
  class CheckAlwaysReviewedPathsAreApproved
    CONTEXT = "contributor-process/maintainer-review"

    # The most paths named in the status line; the run summary lists all.
    PATHS_IN_SUMMARY = 2

    def initialize(
      @list_of_changed_files : Array(Github::ChangedFile),
      @always_reviewed_paths : AlwaysReviewedPaths,
      @listed_maintainers : ListedMaintainers,
      @list_of_reviews : Array(Github::Review),
      @list_of_comments : Array(Github::Comment),
      @author_login : String,
      @head_sha : String,
    )
    end

    def perform : GateResult
      list_of_covered_paths = @always_reviewed_paths.list_of_paths_covered(@list_of_changed_files.flat_map(&.list_of_paths)).uniq
      if list_of_covered_paths.empty?
        return GateResult.new(CONTEXT, GateState::Success, "No path SECURITY.md lists as always reviewed changed.")
      end

      short_head = @head_sha[0, 7]
      if approving_login = login_of_approving_reviewer
        return GateResult.new(CONTEXT, GateState::Success, "Always-reviewed paths approved by @#{approving_login} at #{short_head}.")
      end
      if author_recorded_approval_in_a_comment?
        return GateResult.new(CONTEXT, GateState::Success, "@#{@author_login} (a listed maintainer) recorded approval of #{short_head} in a comment.")
      end

      named_paths = list_of_covered_paths.first(PATHS_IN_SUMMARY).join(", ")
      named_paths += " and #{list_of_covered_paths.size - PATHS_IN_SUMMARY} more" if list_of_covered_paths.size > PATHS_IN_SUMMARY
      maintainers = @listed_maintainers.list_of_logins.map { |login| "@#{login}" }.join(", ")
      GateResult.new(CONTEXT, GateState::Failure,
        "Changes #{named_paths}: needs a listed maintainer's recorded approval of this head.",
        [
          "This pull request changes paths SECURITY.md lists as always reviewed: #{list_of_covered_paths.join(", ")}.",
          "A maintainer listed in MAINTAINERS.md (#{maintainers.empty? ? "none listed" : maintainers}) other than @#{@author_login} approves head #{@head_sha} with a GitHub review. A push after the approval needs a new approval.",
          "When the author is a listed maintainer whose agent wrote the change, that maintainer reviews the head independently and records approval with a comment holding the line `Approved: #{@head_sha}`.",
          "Author: say in the description why these paths change. Maintainer: after approving with a review, comment `/recheck` on this pull request.",
        ])
    end

    private def login_of_approving_reviewer : String?
      newest_verdict_by_reviewer.each do |login, review|
        next if login == @author_login || !@listed_maintainers.includes?(login)
        return login if review.approval? && review.commit_id == @head_sha
      end
      nil
    end

    private def author_recorded_approval_in_a_comment? : Bool
      return false unless @listed_maintainers.includes?(@author_login)
      @list_of_comments.any? do |comment|
        comment.user.login == @author_login && records_approval_of_head?(comment.body)
      end
    end

    # Returns true when a line of *body* starts with "Approved" and names the
    # full head SHA.
    private def records_approval_of_head?(body : String) : Bool
      body.each_line(chomp: true).any? do |line|
        stripped_line = line.strip
        stripped_line.downcase.starts_with?("approved") && stripped_line.split(/[\s:;,.()`]+/).includes?(@head_sha)
      end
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
