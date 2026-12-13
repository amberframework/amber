require "spec"
require "../../support/contributing/fake_github_connection"
require "../../../scripts/contributing/respond_to_issue_comment"

private def respond(connection : ContributingSpec::FakeGithubConnection, comment : Contributing::Github::Comment, on_a_pull_request : Bool = false) : Nil
  Contributing::RespondToIssueComment.new(12, on_a_pull_request, comment, Contributing::ListedMaintainers.new("| @lead | Project lead |\n"), connection, IO::Memory.new).perform
end

private def open_issue_connection : ContributingSpec::FakeGithubConnection
  connection = ContributingSpec::FakeGithubConnection.new
  connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12)
  connection
end

describe Contributing::RespondToIssueComment do
  it "claims for a /claim line" do
    connection = open_issue_connection
    respond(connection, ContributingSpec.build_comment("/claim"))
    connection.issues_by_number[12_u32].assigned_to?("contributor").should be_true
  end

  it "releases for a /release line from a listed maintainer" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
    respond(connection, ContributingSpec.build_comment("/release", author_login: "lead"))
    connection.issues_by_number[12_u32].list_of_assignees.should be_empty
  end

  it "does nothing for a bot's comment" do
    connection = open_issue_connection
    respond(connection, ContributingSpec.build_comment("/claim", author_login: "github-actions[bot]", bot: true))
    connection.list_of_writes.should be_empty
  end

  it "does nothing on a pull request" do
    connection = open_issue_connection
    respond(connection, ContributingSpec.build_comment("/claim"), on_a_pull_request: true)
    connection.list_of_writes.should be_empty
  end

  it "does nothing for a comment that only mentions the command" do
    connection = open_issue_connection
    respond(connection, ContributingSpec.build_comment("How do I /claim this?"))
    connection.list_of_writes.should be_empty
  end

  it "keeps the claim when an organization member MAINTAINERS.md does not list comments /release" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["holder"], list_of_label_names: ["claimed"])
    respond(connection, ContributingSpec.build_comment("/release", author_login: "member", author_association: "MEMBER"))
    connection.issues_by_number[12_u32].assigned_to?("holder").should be_true
  end
end

private def check_claim_handoff(connection : ContributingSpec::FakeGithubConnection, body : String, expected : Bool, login : String = "contributor", fails : Bool = false) : Nil
  comment = ContributingSpec.build_comment(body, author_login: login)
  dispatcher = Contributing::RespondToIssueComment.new(12, false, comment, Contributing::ListedMaintainers.new(""), connection, IO::Memory.new)
  File.tempfile("claim-handoff") do |file|
    if fails
      expect_raises(Contributing::CheckError, "GitHub still lists @contributor on #12.") { dispatcher.perform_and_record(file.path) }
    else
      dispatcher.perform_and_record(file.path)
    end
    File.read(file.path).should eq "claim_changed=#{expected}\n"
  ensure
    file.delete
  end
end

describe "claim job output" do
  it "keeps prose, quotes, fences and missing commands out of both downstream jobs" do
    connection = open_issue_connection
    ["", "How do I /claim this?", "> /claim", "```text\n/release\n```", "/claiming"].each do |body|
      check_claim_handoff(connection, body, false)
    end
    connection.list_of_writes.should be_empty
  end

  it "selects real changes, label repair and uncertain writes while ignoring repeats and refusals" do
    connection = open_issue_connection
    check_claim_handoff(connection, "/claim", true)
    connection.issue(12).list_of_assignee_logins.should eq ["contributor"]
    check_claim_handoff(connection, "/claim", false)
    check_claim_handoff(connection, "/release", false, "other")
    check_claim_handoff(connection, "/claim", false, "other")
    connection.remove_label(12, "claimed")
    check_claim_handoff(connection, "/claim", true)
    connection.issue(12).has_label?("claimed").should be_true
    connection.ignore_removal = true
    check_claim_handoff(connection, "/release", true, fails: true)
    connection.issue(12).assigned_to?("contributor").should be_true
    connection.ignore_removal = false
    check_claim_handoff(connection, "/release", true)
    connection.issue(12).list_of_assignee_logins.should be_empty
    check_claim_handoff(connection, "/release", false)
  end
end

describe "fenced release examples" do
  it "keeps the holder and label through fences, then permits a real release after the matching closer" do
    connection = ContributingSpec::FakeGithubConnection.new
    connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
    ["`/claim` /release", "``compare `here``` /release", "~~~text\n/release\n~~~", "````\n```\n/release\n````", "~~~\n```\n/release", "> /release", "<!--\n/release\n-->"].each do |example|
      check_claim_handoff(connection, example, false)
      connection.issue(12).assigned_to?("contributor").should be_true
      connection.issue(12).has_label?("claimed").should be_true
      connection.list_of_writes.should be_empty
    end
    check_claim_handoff(connection, "~~~\n/release\n~~~~\n/release", true)
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_false
  end
end

describe "list-contained examples" do
  it "preserves the claim inside bullet and numbered fences until a genuine command outside the list" do
    ["- ```text\n  /release\n  ```", "1. ~~~\n   /release\n   ~~~~", "10) ````\n    ```\n    /release\n    ````", "* - ~~~\n    /release\n    ~~~"].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      check_claim_handoff(connection, example, false)
      connection.issue(12).list_of_assignee_logins.should eq ["contributor"]
      connection.issue(12).has_label?("claimed").should be_true
      connection.list_of_writes.should be_empty
      check_claim_handoff(connection, "#{example}\n\n/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
  end
end

describe "commands across Markdown lines" do
  it "keeps a holder through lazy quotes and multiline spans, and releases after the example ends" do
    [
      "> To give this issue back, type\n/release",
      "Example `first\n/release\nlast`",
      "Example `first\n    continued\n/release\nlast`",
      "Example `first\n\tcontinued\n/release\nlast`",
      "Example ``one\n`\n/release\nlast``",
    ].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      check_claim_handoff(connection, example, false)
      connection.issue(12).list_of_assignee_logins.should eq ["contributor"]
      connection.issue(12).has_label?("claimed").should be_true
      connection.list_of_writes.should be_empty
      check_claim_handoff(connection, "#{example}\n\n/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
  end

  it "leaves an unmatched backtick literal and accepts a real claim on the next line" do
    connection = open_issue_connection
    check_claim_handoff(connection, "One unmatched ` marker\n/claim", true)
    connection.issue(12).list_of_assignee_logins.should eq ["contributor"]
    connection.issue(12).has_label?("claimed").should be_true
  end
end

describe "indented lines inside a quoted paragraph" do
  it "leaves ownership and rechecks alone until the blank line closes the quotation" do
    lead = "> To give this issue back:\n    - use this command\n"
    connection = open_issue_connection
    check_claim_handoff(connection, "#{lead}/claim", false)
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.list_of_writes.should be_empty
    check_claim_handoff(connection, "#{lead}\n/claim", true)
    connection.issue(12).assigned_to?("contributor").should be_true
    connection.list_of_writes.clear
    check_claim_handoff(connection, "#{lead}/release", false)
    connection.list_of_writes.should be_empty
    connection.issue(12).assigned_to?("contributor").should be_true
    connection.issue(12).has_label?("claimed").should be_true
    Contributing::CommandsInComment.new("#{lead}/recheck").requests_status_check?.should be_false
    Contributing::CommandsInComment.new("#{lead}\n/recheck").requests_status_check?.should be_true
    check_claim_handoff(connection, "#{lead}\n/release", true)
    connection.issue(12).list_of_assignee_logins.should be_empty
    connection.issue(12).has_label?("claimed").should be_false
  end
end

describe "quotations in list items" do
  it "keeps the holder through bullet, numbered and nested quoted examples with lazy continuations" do
    ["- > Example command\n  /release", "1. > Example\n   /release", "* - > Example\n  /release", "2) > Example\n/release"].each do |quoted|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      check_claim_handoff(connection, quoted, false)
      connection.list_of_writes.should be_empty
      connection.issue(12).list_of_assignee_logins.should eq ["contributor"]
      connection.issue(12).has_label?("claimed").should be_true
      Contributing::CommandsInComment.new("#{quoted}\n/recheck").requests_status_check?.should be_false
      check_claim_handoff(connection, "#{quoted}\n\n/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
  end
end

describe "continuation fences relative to the enclosing list item" do
  it "keeps all commands inert between the opening and closing lines, including across blank lines" do
    [
      "-\n    ~~~text\n  /release\n  Closes #12\n    ~~~",
      "1.\n     ~~~text\n   /release\n   Closes #12\n     ~~~",
      "+    \n    ~~~text\n  /release\n  Closes #12\n    ~~~",
      "-     sample\n    ~~~text\n  /release\n  Closes #12\n    ~~~",
      "- Outer\n  *\n      ~~~\n    /release\n    Closes #12\n      ~~~",
      "- Example:\n    ~~~text\n  /release\n    Closes #12\n    ~~~",
      "- Example:\ncontinued here\n\n    ```text\n  /release\n    Closes #12\n    ```",
      "- Example:\ncontinued here\n\n\t~~~text\n  /release\n    Closes #12\n\t~~~",
      "1. Example:\nunindented continuation\n\n     ~~~\n   /release\n    Closes #12\n     ~~~",
      "- A\n  - B\ncontinued\n\n      ```\n    /release\n    Closes #12\n      ```",
      "1. Example:\n     ```text\n   /release\n     ```",
      "- Example:\n\n    ````\n  ```\n  /release\n    ````",
      "- Outer\n  - Inner\n      ~~~\n    /release\n      ~~~",
    ].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      check_claim_handoff(connection, example, false)
      connection.list_of_issue_numbers_read.should be_empty
      connection.issue(12).list_of_assignee_logins.should eq ["contributor"]
      connection.issue(12).has_label?("claimed").should be_true
      connection.list_of_writes.should be_empty
      check_claim_handoff(connection, "#{example}\n\n/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
  end
end

describe "HTML example commands" do
  it "retains ownership and ignores reviews until the matching close, then releases" do
    [
      {"<pre>", "</pre>"},
      {"<BlOcKqUoTe cite='a>b'>", "</blockquote>"},
      {"<pre><code class=\"example\">", "</code></pre>"},
      {"<blockquote><blockquote>quoted</blockquote>", "</blockquote>"},
      {"<code>", "</code>"},
    ].each do |opening, closing|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      connection.issues_by_number[12_u32].assigned_to?("contributor").should be_true
      example = "#{opening}\n\n/release\n/recheck\npre-review result\nApproved: #{"a" * 40}\n\n</other>\n/claim"
      [opening, example, "#{example}\n#{closing}"].each do |fragment|
        check_claim_handoff(connection, fragment, false)
        commands = Contributing::CommandsInComment.new(fragment)
        commands.requests_status_check?.should be_false
        commands.holds_review_evidence?.should be_false
        connection.list_of_writes.should be_empty
        connection.list_of_issue_numbers_read.should be_empty
        connection.issues_by_number[12_u32].has_label?("claimed").should be_true
        connection.issues_by_number[12_u32].assigned_to?("contributor").should be_true
      end
      after = "#{example}\n#{closing}\n"
      Contributing::CommandsInComment.new("#{after}/recheck").requests_status_check?.should be_true
      check_claim_handoff(connection, "#{after}/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
  end

  it "resumes after HTML literals, escaped examples and similarly named elements" do
    ["<prefix>", "<prelude>", "`<pre>`", "~~~\n<blockquote>\n~~~", "<!-- <code> -->", "<pre>\n~~~\n</pre>"].each do |example|
      Contributing::CommandsInComment.new("#{example}\n/claim").list_of_commands.should eq ["/claim"]
    end
  end
end

describe "ordered continuations of quoted examples" do
  it "keeps a lazy continuation quoted until a blank line, then permits a release" do
    ["0. Zero", "2. Give it back with", "2) Return it", "000000002. Example", "999999999. Last", "1.", "1)   ", "2.     Example"].each do |marker|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      example = "> The instructions say\n#{marker}\n/release\n/recheck"
      check_claim_handoff(connection, example, false)
      Contributing::CommandsInComment.new(example).requests_status_check?.should be_false
      connection.list_of_issue_numbers_read.should be_empty
      connection.list_of_writes.should be_empty
      connection.issue(12).assigned_to?("contributor").should be_true
      connection.issue(12).has_label?("claimed").should be_true
      check_claim_handoff(connection, "#{example}\n\n/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
  end

  it "recognizes a nonempty item numbered one and a fresh list after a blank line" do
    ["1. First", "01) First", "000000001. First", "\n2. New list"].each do |marker|
      Contributing::CommandsInComment.new("> quoted\n#{marker}\n/release").list_of_commands.should eq ["/release"]
    end
    Contributing::CommandsInComment.new("Try `a\n2. Example\n/release\nend`").list_of_commands.should be_empty
  end
end

describe "escaped code delimiters in commands" do
  it "pairs only unescaped openers and keeps backslashes literal inside a span" do
    tick = "`"
    slash = "\\"
    [
      "A literal #{slash}#{tick} then #{tick}first",
      "A literal #{slash * 3}#{tick} then #{tick}first",
      "An even pair #{slash * 2}#{tick}first",
      "An escaped run #{slash}#{tick}#{tick}first",
    ].each do |opening|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      example = "#{opening}\n/release\n/recheck\npre-review result\nApproved: #{"a" * 40}\nlast#{slash}#{tick}"
      check_claim_handoff(connection, example, false)
      connection.list_of_issue_numbers_read.should be_empty
      connection.list_of_writes.should be_empty
      connection.list_of_statuses.should be_empty
      connection.issue(12).assigned_to?("contributor").should be_true
      connection.issue(12).has_label?("claimed").should be_true
      Contributing::CommandsInComment.new(example).requests_status_check?.should be_false
      Contributing::CommandsInComment.new("#{example}\n/recheck").requests_status_check?.should be_true
      check_claim_handoff(connection, "#{example}\n/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
  end
end

describe "nested and quoted paragraph transitions" do
  it "preserves a code span across a nested ordered continuation at the content column" do
    [
      "- Try `start\n  2. give it back\n  /release\n  end`",
      "1. Try `start\n   0) example\n   /release\n   end`",
      "- Outer\n  - Try `start\n    2. example\n    /release\n    end`",
    ].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      check_claim_handoff(connection, example, false)
      connection.list_of_issue_numbers_read.should be_empty
      connection.list_of_writes.should be_empty
      connection.issue(12).assigned_to?("contributor").should be_true
      connection.issue(12).has_label?("claimed").should be_true
      check_claim_handoff(connection, "#{example}\n\n/release", true)
      connection.issue(12).has_label?("claimed").should be_false
      connection.issue(12).list_of_assignee_logins.should be_empty
    end
    sibling = "1. Try `start\n2. A separate item\n   /release\n   end`"
    Contributing::CommandsInComment.new(sibling).list_of_commands.should eq ["/release"]
  end

  it "keeps lazy Setext-like lines in the quotation until a real break" do
    ["=", "===", "   ====  ", "-", "--", "+ ", "* "].each do |underline|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      example = "> Instructions\n#{underline}\n/release\n/recheck\npre-review result"
      check_claim_handoff(connection, example, false)
      Contributing::CommandsInComment.new(example).requests_status_check?.should be_false
      connection.list_of_issue_numbers_read.should be_empty
      connection.list_of_writes.should be_empty
      connection.issue(12).assigned_to?("contributor").should be_true
      connection.issue(12).has_label?("claimed").should be_true
      check_claim_handoff(connection, "#{example}\n\n/release", true)
      connection.issue(12).has_label?("claimed").should be_false
      connection.issue(12).list_of_assignee_logins.should be_empty
    end
    Contributing::CommandsInComment.new("> Instructions\n---\n/release").asks_to_release?.should be_true
  end
end

describe "inline spans that resemble fence openers" do
  it "keeps the holder through a rejected fence opener and resumes after the inline close" do
    [
      "```Example `command`\n/release\nend```",
      "Earlier text\n   ````Example `command`\n/release\n/recheck\npre-review result\nend````",
      "- ```Example `command`\n  /release\n  end```",
      "Example `start\n```not a fence```\n/release\nend`",
    ].each do |example|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      check_claim_handoff(connection, example, false)
      connection.list_of_writes.should be_empty
      connection.list_of_issue_numbers_read.should be_empty
      connection.issue(12).assigned_to?("contributor").should be_true
      connection.issue(12).has_label?("claimed").should be_true
      Contributing::CommandsInComment.new(example).requests_status_check?.should be_false
      check_claim_handoff(connection, "#{example}\n/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
  end
end

describe "thematic breaks before indented fences" do
  it "never enters a list for a divider, including through an unindented example" do
    ["* * *", "- - -", "_ _ _", "   *  * * *", "-\t-\t-"].each do |divider|
      connection = ContributingSpec::FakeGithubConnection.new
      connection.issues_by_number[12_u32] = ContributingSpec.build_issue(12, list_of_assignee_logins: ["contributor"], list_of_label_names: ["claimed"])
      opening = "#{divider}\n  ```text"
      example = "#{opening}\n/release\n/recheck\npre-review result"
      closed = "#{example}\n  ```"
      [opening, example, closed].each do |body|
        check_claim_handoff(connection, body, false)
        Contributing::CommandsInComment.new(body).requests_status_check?.should be_false
        connection.list_of_writes.should be_empty
        connection.list_of_issue_numbers_read.should be_empty
        connection.issues_by_number[12_u32].assigned_to?("contributor").should be_true
        connection.issues_by_number[12_u32].has_label?("claimed").should be_true
      end
      check_claim_handoff(connection, "#{closed}\n/release", true)
      connection.issue(12).list_of_assignee_logins.should be_empty
      connection.issue(12).has_label?("claimed").should be_false
    end
    # Two markers still introduce a list, so a dedent really does end it.
    Contributing::CommandsInComment.new("* *\n  ```\n/release").asks_to_release?.should be_true
  end
end
