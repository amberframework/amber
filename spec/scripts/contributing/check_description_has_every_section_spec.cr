require "spec"
require "../../../scripts/contributing/check_description_has_every_section"

private def template_text : String
  <<-MARKDOWN
  <!-- Keep every heading. -->

  ## Issue
  Closes #<!-- number -->.

  ## What
  <!-- what changed -->

  ## How to verify
  **Before:** <!-- parent -->
  **After:** <!-- branch -->

  ## Rules version applied
  review_rules.yml rules_version: <!-- number -->
  MARKDOWN
end

private def filled_description(rules_version : String = "5") : String
  <<-MARKDOWN
  ## Issue
  Closes #12.

  ## What
  None

  ## How to verify
  **Before:** the request body was empty.
  **After:** the body arrives; `crystal spec spec/amber/router_spec.cr`.

  ## Rules version applied
  review_rules.yml rules_version: #{rules_version}
  MARKDOWN
end

private def check(description : String) : Contributing::GateResult
  Contributing::CheckDescriptionHasEverySection.new(
    Contributing::PullRequestDescription.new(description),
    Contributing::PullRequestDescription.new(template_text),
    5,
  ).perform
end

describe Contributing::CheckDescriptionHasEverySection do
  it "passes a description with every section filled in, None included" do
    result = check(filled_description)
    result.passed?.should be_true
    result.context.should eq "contributor-process/description"
  end

  it "fails a missing section and names the heading to add" do
    result = check(filled_description.sub("## What\nNone\n", ""))
    result.state.failure?.should be_true
    result.summary.should contain "What"
    result.list_of_details.first.should contain "Add these sections"
  end

  it "fails a blank section and tells the author to write None" do
    result = check(filled_description.sub("## What\nNone", "## What\n"))
    result.state.failure?.should be_true
    result.list_of_details.first.should contain "write \"None\""
  end

  it "fails a section still holding only the template's text" do
    unfilled = filled_description.sub("**Before:** the request body was empty.\n**After:** the body arrives; `crystal spec spec/amber/router_spec.cr`.", "**Before:**\n**After:**")
    result = check(unfilled)
    result.state.failure?.should be_true
    result.summary.should contain "How to verify"
  end

  it "fails an untouched template in every section" do
    result = check(template_text)
    result.state.failure?.should be_true
    result.summary.should contain "Issue"
    result.summary.should contain "Rules version applied"
  end

  it "fails a rules_version that is not the current one and names both numbers" do
    result = check(filled_description("4"))
    result.state.failure?.should be_true
    result.list_of_details.first.should contain "says rules_version 4"
    result.list_of_details.first.should contain "at 5"
  end

  it "fails a rules_version that is not a number" do
    result = check(filled_description("the latest"))
    result.state.failure?.should be_true
    result.list_of_details.first.should contain "rules_version: 5"
  end

  it "fails an empty description" do
    check("").state.failure?.should be_true
  end

  it "passes the repository's own template once every section is filled in" do
    template = File.read(File.expand_path("../../../.github/pull_request_template.md", __DIR__))
    filled = String.build do |text|
      Contributing::PullRequestDescription.new(template).list_of_sections.each do |section|
        text << "## " << section.heading << "\n"
        text << (section.heading == "Rules version applied" ? "review_rules.yml rules_version: 5" : "Filled in for the spec.") << "\n\n"
      end
    end
    Contributing::CheckDescriptionHasEverySection.new(
      Contributing::PullRequestDescription.new(filled),
      Contributing::PullRequestDescription.new(template),
      5,
    ).perform.passed?.should be_true
  end

  it "reads the line the prepare-pull-request skill tells authors to write" do
    check(filled_description("5; prepare-pull-request skill version 3")).passed?.should be_true
  end

  it "reads a rules_version in code style" do
    check(filled_description("5`")).passed?.should be_true
    check(filled_description("`5`")).passed?.should be_true
  end

  it "reads the whole number, so 50 is not 5" do
    check(filled_description("50")).list_of_details.first.should contain "says rules_version 50"
  end
end
