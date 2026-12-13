require "spec"
require "../../../scripts/contributing/linked_issues_in_description"

private def linked_issues(body : String) : Contributing::LinkedIssuesInDescription
  Contributing::LinkedIssuesInDescription.new(Contributing::PullRequestDescription.new(body), "amberframework/amber")
end

describe Contributing::LinkedIssuesInDescription do
  it "distinguishes a missing reference from a number outside the positive UInt32 range" do
    linked_issues("Closes #4294967295").list_of_issue_numbers.should eq [4_294_967_295_u32]
    linked_issues("Closes #1").invalid_issue_number?.should be_false
    linked_issues("Closes #4294967295").invalid_issue_number?.should be_false
    linked_issues("Closes #4294967296").list_of_issue_numbers.should be_empty
    linked_issues("Closes #4294967296").invalid_issue_number?.should be_true
    linked_issues("Closes #0").invalid_issue_number?.should be_true
    linked_issues("Closes #").invalid_issue_number?.should be_false
    linked_issues("Closes #").list_of_issue_numbers.should be_empty
  end

  it "reads Closes #N under the Issue heading" do
    linked_issues("## Issue\nCloses #1598.").list_of_issue_numbers.should eq [1598]
  end

  it "reads every closing keyword, the owner/repo form and the issue URL, each number once" do
    body = "Fixes #1. resolves amberframework/amber#2. Closed: https://github.com/amberframework/amber/issues/3. Closes #1."
    linked_issues(body).list_of_issue_numbers.should eq [1, 2, 3]
  end

  it "ignores a number with no closing keyword" do
    linked_issues("Related to #12 and see #13.").links_an_issue?.should be_false
  end

  it "ignores another repository's issue" do
    linked_issues("Closes crystal-lang/crystal#15000").links_an_issue?.should be_false
  end

  it "ignores the template's own placeholder, which is a comment" do
    linked_issues("## Issue\nCloses #<!-- number -->.").links_an_issue?.should be_false
  end

  it "accepts a No issue line with a reason of three words or more" do
    linked = linked_issues("## Issue\nNo issue: fixes a typo in the README")
    linked.links_an_issue?.should be_false
    linked.states_why_no_issue_applies?.should be_true
    linked.reason_for_no_issue.should eq "fixes a typo in the README"
  end

  it "refuses a No issue line whose reason is under three words" do
    linked_issues("No issue: fixes typo").states_why_no_issue_applies?.should be_false
  end

  it "reads an empty description as neither" do
    linked = linked_issues("")
    linked.links_an_issue?.should be_false
    linked.states_why_no_issue_applies?.should be_false
  end

  it "accepts a No issue reason of exactly three words" do
    linked_issues("No issue: fixes a typo").states_why_no_issue_applies?.should be_true
  end

  it "allows 10 linked issues and stops reading at 11" do
    text = (1..10).map { |number| "Closes ##{number}" }.join('\n')
    linked_issues(text).links_too_many_issues?.should be_false
    linked = linked_issues("#{text}\nCloses #11\nCloses #12")
    linked.links_too_many_issues?.should be_true
    linked.list_of_issue_numbers.size.should eq 11
  end
end

describe "literal comment markers in descriptions" do
  it "reads an actual link or exemption after code and ignores a real unclosed comment" do
    ["The opener is `<!--`.", "~~~html\n<!--\n~~~", "```html\n<!--\n```"].each do |example|
      linked_issues("#{example}\nCloses #12").list_of_issue_numbers.should eq [12_u32]
      linked_issues("#{example}\nNo issue: explain the syntax").states_why_no_issue_applies?.should be_true
    end
    hidden = linked_issues("<!--\nCloses #12\nNo issue: explain the syntax")
    hidden.links_an_issue?.should be_false
    hidden.states_why_no_issue_applies?.should be_false
  end
end

describe "issue links in contiguous prose" do
  it "keeps a literal between a closing keyword and a number and counts inline reason words" do
    linked = linked_issues("Closes `the dialog` #12\nNo issue: Correct `README.md` spelling")
    linked.list_of_issue_numbers.should be_empty
    linked.reason_for_no_issue.should eq "Correct `README.md` spelling"
    linked.states_why_no_issue_applies?.should be_true
    linked_issues("Closes `the dialog` #12\nFixes #13").list_of_issue_numbers.should eq [13_u32]
    linked_issues("`No issue: correct a typo`").states_why_no_issue_applies?.should be_false
  end
end
