module Contributing
  # The claim rules .github/CONTRIBUTING.md states ("Claiming and releasing
  # work"), as the workflows apply them. The periods are governed by
  # docs/decisions/0002-claims-lapse-after-two-quiet-weeks.md.
  module ClaimRules
    LABEL_NAME = "claimed"

    # Days a claim may go without activity from its holder before the
    # workflow asks, in public, whether they are still working on it.
    DAYS_BEFORE_THE_QUESTION = 7

    # Days after that question, with no activity from the holder, before the
    # workflow releases the claim.
    DAYS_AFTER_THE_QUESTION = 7

    # The marker the question comment carries, so the next run can find it.
    def self.question_marker(holder_login : String) : String
      "<!-- amber-contributor-process:stale-claim @#{holder_login} -->"
    end

    # The lapse rule in one paragraph, for every reply about a claim.
    def self.lapse_rule : String
      "A claim lapses when its holder goes quiet: after #{DAYS_BEFORE_THE_QUESTION} days with no comment from the holder on this issue " \
      "and no update to a pull request of theirs that links it, a workflow asks here whether they are still working on it. " \
      "After #{DAYS_AFTER_THE_QUESTION} more days with no answer it releases the claim, and the issue is open to anyone. " \
      "The holder's branch stays, and the next person may build on it with credit."
    end
  end
end
