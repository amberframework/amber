require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/check_always_reviewed_paths_are_approved"

private def head_sha : String
  "a" * 40
end

private def check(
  list_of_paths : Array(String),
  list_of_reviews : Array(Contributing::Github::Review) = [] of Contributing::Github::Review,
  list_of_comments : Array(Contributing::Github::Comment) = [] of Contributing::Github::Comment,
  author_login : String = "contributor",
  maintainers_text : String = "| @maintainer | Maintainer |\n| @lead | Project lead |\n",
) : Contributing::GateResult
  Contributing::CheckAlwaysReviewedPathsAreApproved.new(
    Contributing::Github::CommitComparison.new(list_of_paths.map { |path| Contributing::Github::ChangedFile.new(path) }),
    Contributing::AlwaysReviewedPaths.new("## Paths that always get a maintainer's review\n\n- `src/amber/pipes/csrf.cr`, `.github/workflows/**`\n"),
    Contributing::ListedMaintainers.new(maintainers_text),
    list_of_reviews,
    list_of_comments,
    author_login,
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

  it "passes a listed maintainer's approving review of the current head" do
    result = check(["src/amber/pipes/csrf.cr"], [review("maintainer")])
    result.passed?.should be_true
    result.summary.should contain "@maintainer"
  end

  it "fails with no approval, naming the paths, the maintainers and what each side does next" do
    result = check(["src/amber/pipes/csrf.cr", ".github/workflows/ci.yml"])
    result.state.failure?.should be_true
    result.summary.should contain "src/amber/pipes/csrf.cr"
    result.list_of_details[1].should contain "@maintainer, @lead"
    result.list_of_details[2].should contain "Approved: #{"a" * 40}"
    result.list_of_details.last.should contain "`/recheck`"
  end

  it "fails an approval from someone MAINTAINERS.md does not list" do
    check(["src/amber/pipes/csrf.cr"], [review("visitor")]).state.failure?.should be_true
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

  it "passes a listed maintainer-author's comment approving the full head SHA" do
    comment = ContributingSpec.build_comment("Reviewed independently.\nApproved: #{"a" * 40}", author_login: "lead")
    result = check(["src/amber/pipes/csrf.cr"], list_of_comments: [comment], author_login: "lead")
    result.passed?.should be_true
    result.summary.should contain "recorded approval"
  end

  it "fails an approval comment that names an older head" do
    comment = ContributingSpec.build_comment("Approved: #{"b" * 40}", author_login: "lead")
    check(["src/amber/pipes/csrf.cr"], list_of_comments: [comment], author_login: "lead").state.failure?.should be_true
  end

  it "fails an approval comment from an author MAINTAINERS.md does not list" do
    comment = ContributingSpec.build_comment("Approved: #{"a" * 40}")
    check(["src/amber/pipes/csrf.cr"], list_of_comments: [comment]).state.failure?.should be_true
  end

  it "fails an approval comment from someone other than the author" do
    comment = ContributingSpec.build_comment("Approved: #{"a" * 40}", author_login: "maintainer")
    check(["src/amber/pipes/csrf.cr"], list_of_comments: [comment], author_login: "lead").state.failure?.should be_true
  end

  it "does not count the author's own GitHub approval" do
    check(["src/amber/pipes/csrf.cr"], [review("lead")], author_login: "lead").state.failure?.should be_true
  end

  it "covers a file renamed out of an always-reviewed path" do
    result = Contributing::CheckAlwaysReviewedPathsAreApproved.new(
      Contributing::Github::CommitComparison.new([Contributing::Github::ChangedFile.new("src/amber/pipes/old_csrf.cr", "src/amber/pipes/csrf.cr")]),
      Contributing::AlwaysReviewedPaths.new("## Paths that always get a maintainer's review\n\n- `src/amber/pipes/csrf.cr`\n"),
      Contributing::ListedMaintainers.new("| @maintainer | Maintainer |\n"),
      [] of Contributing::Github::Review, [] of Contributing::Github::Comment, "contributor", head_sha,
    ).perform
    result.state.failure?.should be_true
  end

  it "passes 299 unlisted files, and at 300 needs an approval because GitHub may have cut the list" do
    list_of_paths = (1..300).map { |number| "filler/file_#{number}.txt" }
    check(list_of_paths.first(299)).passed?.should be_true
    result = check(list_of_paths)
    result.state.failure?.should be_true
    result.summary.should contain "Too many files"
    check(list_of_paths, [review("maintainer")]).passed?.should be_true
  end
end

describe "approval examples" do
  it "keeps the required approval outstanding when the author only demonstrates the syntax" do
    ["~~~text\nApproved: #{"a" * 40}\n~~~", "````\n```\nApproved: #{"a" * 40}\n````", "> Approved: #{"a" * 40}"].each do |example|
      comment = ContributingSpec.build_comment(example, author_login: "lead")
      result = check(["src/amber/pipes/csrf.cr"], list_of_comments: [comment], author_login: "lead")
      result.state.should eq Contributing::GateState::Failure
      result.summary.should contain "needs a listed maintainer's recorded approval"
    end
  end
end
