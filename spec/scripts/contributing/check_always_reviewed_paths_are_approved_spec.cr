require "spec"
require "../../../scripts/contributing/check_always_reviewed_paths_are_approved"

private def head_sha : String
  "a" * 40
end

private def check(
  list_of_paths : Array(String),
  list_of_reviews : Array(Contributing::Github::Review) = [] of Contributing::Github::Review,
  list_of_maintainer_logins : Array(String) = ["maintainer"],
) : Contributing::GateResult
  Contributing::CheckAlwaysReviewedPathsAreApproved.new(
    list_of_paths.map { |path| Contributing::Github::ChangedFile.new(path) },
    Contributing::AlwaysReviewedPaths.new("## Paths that always get a maintainer's review\n\n- `src/amber/pipes/csrf.cr`, `.github/workflows/**`\n"),
    list_of_reviews,
    list_of_maintainer_logins,
    "contributor",
    head_sha,
  ).perform
end

private def review(login : String, state : String = "APPROVED", commit_id : String = "a" * 40) : Contributing::Github::Review
  Contributing::Github::Review.new(state, Contributing::Github::User.new(login), commit_id)
end

describe Contributing::CheckAlwaysReviewedPathsAreApproved do
  it "passes a change to no always-reviewed path" do
    check(["src/amber/router/router.cr"]).passed?.should be_true
  end

  it "passes a maintainer's approval on the current head" do
    result = check(["src/amber/pipes/csrf.cr"], [review("maintainer")])
    result.passed?.should be_true
    result.summary.should contain "@maintainer"
  end

  it "fails with no approval, naming the paths and what each side does next" do
    result = check(["src/amber/pipes/csrf.cr", ".github/workflows/ci.yml"])
    result.state.failure?.should be_true
    result.summary.should contain "src/amber/pipes/csrf.cr"
    result.list_of_details.last.should contain "`/recheck`"
  end

  it "fails an approval from someone without write access" do
    check(["src/amber/pipes/csrf.cr"], [review("visitor")]).state.failure?.should be_true
  end

  it "fails the author's own approval, even with write access" do
    check(["src/amber/pipes/csrf.cr"], [review("contributor")], ["contributor"]).state.failure?.should be_true
  end

  it "fails an approval left on an older head" do
    check(["src/amber/pipes/csrf.cr"], [review("maintainer", commit_id: "b" * 40)]).state.failure?.should be_true
  end

  it "fails when the maintainer's newest verdict requests changes" do
    reviews = [review("maintainer"), review("maintainer", "CHANGES_REQUESTED")]
    check(["src/amber/pipes/csrf.cr"], reviews).state.failure?.should be_true
  end

  it "keeps an approval standing after a plain review comment" do
    reviews = [review("maintainer"), review("maintainer", "COMMENTED")]
    check(["src/amber/pipes/csrf.cr"], reviews).passed?.should be_true
  end

  it "covers a file renamed out of an always-reviewed path" do
    result = Contributing::CheckAlwaysReviewedPathsAreApproved.new(
      [Contributing::Github::ChangedFile.new("src/amber/pipes/old_csrf.cr", "src/amber/pipes/csrf.cr")],
      Contributing::AlwaysReviewedPaths.new("## Paths that always get a maintainer's review\n\n- `src/amber/pipes/csrf.cr`\n"),
      [] of Contributing::Github::Review, [] of String, "contributor", head_sha,
    ).perform
    result.state.failure?.should be_true
  end
end
