require "spec"
require "../../../scripts/contributing/commands_in_comment"

describe Contributing::CommandsInComment do
  it "reads /claim as the first word of a line of its own" do
    Contributing::CommandsInComment.new("/claim").asks_to_claim?.should be_true
  end

  it "reads /claim followed by words on the same line" do
    commands = Contributing::CommandsInComment.new("Hi!\n/claim branch fix/12-short-name\nThanks")
    commands.asks_to_claim?.should be_true
    commands.asks_to_release?.should be_false
  end

  it "reads /release in any letter case" do
    Contributing::CommandsInComment.new("  /RELEASE  ").asks_to_release?.should be_true
  end

  it "ignores a command in the middle of a sentence" do
    Contributing::CommandsInComment.new("Should I /claim this?").list_of_commands.should be_empty
  end

  it "ignores a quoted command, so quoting someone's claim claims nothing" do
    Contributing::CommandsInComment.new("> /claim\nI agree").list_of_commands.should be_empty
  end

  it "ignores a command inside a code fence" do
    Contributing::CommandsInComment.new("```\n/claim\n```").list_of_commands.should be_empty
  end

  it "keeps each command once, in the order it first appears" do
    Contributing::CommandsInComment.new("/release\n/claim\n/release").list_of_commands.should eq ["/release", "/claim"]
  end

  it "reads an empty comment as no command" do
    Contributing::CommandsInComment.new("").list_of_commands.should be_empty
  end
end

describe "Markdown command boundaries" do
  it "keeps short and mismatched fence runs inside the original fence" do
    ["~~~", "```"].each do |marker|
      other = marker == "~~~" ? "```" : "~~~"
      long = marker + marker
      Contributing::CommandsInComment.new("#{marker}text\n/release\n#{marker}").list_of_commands.should be_empty
      Contributing::CommandsInComment.new("#{long}\n#{marker}\n/release\n#{other}\n/claim").list_of_commands.should be_empty
      Contributing::CommandsInComment.new("   #{marker}\n/release\n#{marker}text\n/claim\n  #{long}\n/recheck").list_of_commands.should eq ["/recheck"]
      Contributing::CommandsInComment.new("#{marker}\n/recheck\n#{marker}\n/release").list_of_commands.should eq ["/release"]
    end
  end

  it "recognizes only actionable rechecks and standalone review markers" do
    approval = "Approved: #{"a" * 40}"
    ["/recheck", "  /RECHECK ", "pre-review result", approval].each do |marker|
      Contributing::CommandsInComment.new(marker).requests_status_check?.should be_true
      ["> #{marker}", "How does #{marker} work?", "~~~\n#{marker}\n~~~", "````\n```\n#{marker}\n````", "<!--\n#{marker}\n-->", "    #{marker}"].each do |example|
        Contributing::CommandsInComment.new(example).requests_status_check?.should be_false
      end
    end
    ["", "approved", "Approved: #{"a" * 39}", "Approved: #{"a" * 41}", "/rechecking"].each do |invalid|
      Contributing::CommandsInComment.new(invalid).requests_status_check?.should be_false
    end
  end
end

describe "literal HTML delimiters" do
  it "keeps real commands after marker examples and hides commands in actual comments" do
    ["`<!--`", "``a ` <!-- ` b``", "~~~html\n<!--\n~~~", "```html\n<!--\n```"].each do |example|
      Contributing::CommandsInComment.new("#{example}\n/claim").list_of_commands.should eq ["/claim"]
      Contributing::CommandsInComment.new("#{example}\n/recheck").requests_status_check?.should be_true
    end
    Contributing::CommandsInComment.new("<!--\n/claim\n/release").list_of_commands.should be_empty
    Contributing::CommandsInComment.new("`example` /recheck").requests_status_check?.should be_false
    Contributing::CommandsInComment.new("<!--\n/claim\n-->\n/release").list_of_commands.should eq ["/release"]
  end
end

describe "indented continuation in a multiline code span" do
  it "keeps review markers and recheck commands inside the span until the closing delimiter" do
    body = "Example `first\n    continued\npre-review result\n/recheck\nApproved: #{"a" * 40}\nlast`"
    Contributing::CommandsInComment.new(body).requests_status_check?.should be_false
    Contributing::CommandsInComment.new("#{body}\n/recheck").requests_status_check?.should be_true
  end
end
