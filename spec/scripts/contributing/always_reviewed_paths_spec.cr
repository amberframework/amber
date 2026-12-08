require "spec"
require "../../../scripts/contributing/always_reviewed_paths"

private def policy_text : String
  <<-MARKDOWN
  # Security policy

  - `not/this/section.cr`

  ## Paths that always get a maintainer's review

  - `src/amber/pipes/csrf.cr`, `src/amber/router/session/**`: sessions
  - `src/amber/adapters/*session*`: session stores
  - `shard.yml`'s `ai_docs` section

  ## How trust works here

  - `not/this/either.cr`
  MARKDOWN
end

describe Contributing::AlwaysReviewedPaths do
  it "reads the code spans of the section's bullets that look like paths" do
    Contributing::AlwaysReviewedPaths.new(policy_text).list_of_patterns.should eq [
      "src/amber/pipes/csrf.cr", "src/amber/router/session/**", "src/amber/adapters/*session*", "shard.yml",
    ]
  end

  it "covers an exact path" do
    Contributing::AlwaysReviewedPaths.new(policy_text).covers?("src/amber/pipes/csrf.cr").should be_true
  end

  it "covers every file at any depth below a folder ending in /**" do
    paths = Contributing::AlwaysReviewedPaths.new(policy_text)
    paths.covers?("src/amber/router/session/store.cr").should be_true
    paths.covers?("src/amber/router/session/stores/redis.cr").should be_true
  end

  it "does not cover the folder's neighbor that only shares its prefix" do
    Contributing::AlwaysReviewedPaths.new(policy_text).covers?("src/amber/router/session_helpers.cr").should be_false
  end

  it "matches * within one path segment" do
    paths = Contributing::AlwaysReviewedPaths.new(policy_text)
    paths.covers?("src/amber/adapters/redis_session_store.cr").should be_true
    paths.covers?("src/amber/adapters/cache_store.cr").should be_false
  end

  it "leaves out paths named outside the section" do
    Contributing::AlwaysReviewedPaths.new(policy_text).covers?("not/this/either.cr").should be_false
  end

  it "reads the repository's SECURITY.md, which covers its own workflows" do
    policy = File.read(File.expand_path("../../../SECURITY.md", __DIR__))
    paths = Contributing::AlwaysReviewedPaths.new(policy)
    paths.covers?(".github/workflows/contributor-process.yml").should be_true
    paths.covers?("scripts/contributing/check_pull_request_gates.cr").should be_true
    paths.covers?("src/amber/router/router.cr").should be_false
  end

  it "keeps the repository's listed files whose names have no dot or slash" do
    paths = Contributing::AlwaysReviewedPaths.new(File.read(File.expand_path("../../../SECURITY.md", __DIR__)))
    paths.covers?("Dockerfile").should be_true
    paths.covers?("Makefile").should be_true
    paths.list_of_patterns.should_not contain "ai_docs"
  end
end
