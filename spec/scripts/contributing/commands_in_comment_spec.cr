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
