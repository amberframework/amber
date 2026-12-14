require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/check_author_gate_is_ready_for_head"

private def pre_review_comment(head : String = "a" * 40, rules_version : String = "5", verdict : String = "READY", author_login : String = "contributor", id : Int64 = 1_i64) : Contributing::Github::Comment
  body = <<-TEXT
    ```text
    pre-review result
    Skill version: 4
    Rules version: #{rules_version}
    Pull request: amberframework/amber#99 "A change"
    Head: #{head}; base v2-dev at #{"c" * 40}

    Advisory: 0
    Verdict: #{verdict}
    ```
    TEXT
  ContributingSpec.build_comment(body, author_login: author_login, id: id)
end

private def check(list_of_comments : Array(Contributing::Github::Comment)) : Contributing::GateResult
  Contributing::CheckAuthorGateIsReadyForHead.new(
    list_of_comments, "contributor", "a" * 40, 5, Contributing::ListedMaintainers.new("| @maintainer | Maintainer |\n"), false,
  ).perform
end

describe Contributing::CheckAuthorGateIsReadyForHead do
  it "passes the author's READY result for the current head and rules version" do
    result = check([pre_review_comment])
    result.passed?.should be_true
    result.summary.should contain "@contributor's report"
  end

  it "fails when the author posted no result, naming the skill to run" do
    result = check([ContributingSpec.build_comment("Looks good to me")])
    result.state.failure?.should be_true
    result.list_of_details.last.should contain ".claude/skills/pre-review/SKILL.md"
  end

  it "fails a result someone other than the author or a listed maintainer posted" do
    check([pre_review_comment(author_login: "someone-else")]).state.failure?.should be_true
  end

  it "fails a result for an older head and says each push needs a fresh one" do
    result = check([pre_review_comment(head: "b" * 40)])
    result.state.failure?.should be_true
    result.summary.should contain "bbbbbbb"
    result.list_of_details.last.should contain "Each push needs a fresh result"
  end

  it "fails a result under an older rules version" do
    check([pre_review_comment(rules_version: "4")]).summary.should contain "rules_version 4"
  end

  it "fails a NOT READY verdict" do
    result = check([pre_review_comment(verdict: "NOT READY (FAIL: 11)")])
    result.state.failure?.should be_true
    result.summary.should contain "NOT READY (FAIL: 11)"
  end

  it "judges the newest result, so a later NOT READY replaces an earlier READY" do
    check([pre_review_comment(id: 1_i64), pre_review_comment(verdict: "NOT READY (FAIL: 2)", id: 2_i64)]).state.failure?.should be_true
  end

  it "passes a listed maintainer's result, for a bot or an author who stopped answering" do
    result = check([pre_review_comment(author_login: "maintainer")])
    result.passed?.should be_true
    result.summary.should contain "@maintainer's report"
  end

  it "reads a rules version followed by a semicolon" do
    check([pre_review_comment(rules_version: "5; skill version 5")]).passed?.should be_true
  end
end
