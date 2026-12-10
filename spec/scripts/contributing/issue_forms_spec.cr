require "spec"
require "yaml"

# Holds the issue forms to the contributor process: every form tells people
# and agents to read AGENTS.md and run take-work first, and requires the
# fields that make an issue takeable.
module IssueFormsSpec
  FORMS_PATH = File.expand_path("../../../.github/ISSUE_TEMPLATE", __DIR__)

  # The attributes of one form element that these specs read.
  struct ElementAttributes
    include YAML::Serializable

    getter label : String? = nil
    getter value : String? = nil
  end

  # Whether a form element must be filled in.
  struct ElementValidations
    include YAML::Serializable

    getter required : Bool = false
  end

  # One element of a form's body.
  struct FormElement
    include YAML::Serializable

    getter type : String
    getter id : String? = nil
    getter attributes : ElementAttributes
    getter validations : ElementValidations? = nil

    # Returns true when GitHub refuses the form without this element.
    def required? : Bool
      validations.try(&.required) || false
    end
  end

  # An issue form.
  struct IssueForm
    include YAML::Serializable

    getter name : String
    getter description : String
    getter body : Array(FormElement)

    # Returns true when the element with *id* exists and is required.
    def requires?(id : String) : Bool
      body.any? { |element| element.id == id && element.required? }
    end
  end

  # One link in the template chooser.
  struct ContactLink
    include YAML::Serializable

    getter name : String
    getter url : String
  end

  # The template chooser's settings.
  struct ChooserConfig
    include YAML::Serializable

    getter blank_issues_enabled : Bool
    getter contact_links : Array(ContactLink)
  end

  def self.form(file_name : String) : IssueForm
    IssueForm.from_yaml(File.read(File.join(FORMS_PATH, file_name)))
  end

  LIST_OF_FORM_FILE_NAMES = ["bug.yml", "feature_or_change.yml", "task.yml"]
end

describe "issue forms" do
  it "has a form for bugs, features or changes, and tasks, and nothing else" do
    list_of_file_names = Dir.children(IssueFormsSpec::FORMS_PATH).reject { |file_name| file_name == "config.yml" }.sort
    list_of_file_names.should eq IssueFormsSpec::LIST_OF_FORM_FILE_NAMES.sort
  end

  it "opens every form by sending agents to the file-issue skill, and everyone to AGENTS.md and take-work" do
    IssueFormsSpec::LIST_OF_FORM_FILE_NAMES.each do |file_name|
      first_element = IssueFormsSpec.form(file_name).body.first
      first_element.type.should eq "markdown"
      opening_text = first_element.attributes.value || ""
      opening_text.should contain "AGENTS.md"
      opening_text.should contain "take-work"
      opening_text.should contain "file-issue"
      opening_text.should contain "/claim"
    end
  end

  it "requires what is wrong and what done looks like on every form" do
    IssueFormsSpec::LIST_OF_FORM_FILE_NAMES.each do |file_name|
      form = IssueFormsSpec.form(file_name)
      form.requires?("what-is-wrong").should be_true
      form.requires?("done").should be_true
    end
  end

  it "requires the steps, the expected result, the actual result and the versions on a bug" do
    form = IssueFormsSpec.form("bug.yml")
    form.requires?("reproduction").should be_true
    form.requires?("expected").should be_true
    form.requires?("actual").should be_true
    form.requires?("versions").should be_true
  end

  it "keeps the depth optional, offering a folded companion for agents on every form" do
    IssueFormsSpec::LIST_OF_FORM_FILE_NAMES.each do |file_name|
      form = IssueFormsSpec.form(file_name)
      companion = form.body.find { |element| element.id == "agent-companion" }
      companion.should_not be_nil
      companion.try(&.required?).should be_false
      form.requires?("what-we-found").should be_false
      form.requires?("open-question").should be_false
    end
  end

  it "says that whoever takes the issue does the sizing" do
    IssueFormsSpec::LIST_OF_FORM_FILE_NAMES.each do |file_name|
      opening_text = IssueFormsSpec.form(file_name).body.first.attributes.value || ""
      opening_text.should contain "Sizing is done by whoever takes the issue"
      opening_text.should contain "Issue form version 2"
    end
  end

  it "turns blank issues off and sends security reports to private vulnerability reporting" do
    config = IssueFormsSpec::ChooserConfig.from_yaml(File.read(File.join(IssueFormsSpec::FORMS_PATH, "config.yml")))
    config.blank_issues_enabled.should be_false
    config.contact_links.map(&.url).should contain "https://github.com/amberframework/amber/security/advisories/new"
  end
end
