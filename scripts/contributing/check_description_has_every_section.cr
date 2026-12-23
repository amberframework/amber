require "./gate_result"
require "./pull_request_description"
require "./stated_rules_version"

module Contributing
  # Status: the description has every `## ` section of the pull request
  # template, each filled in ("None" counts; the template's own text does
  # not), and "Rules version applied" names the rule data's rules_version.
  class CheckDescriptionHasEverySection
    CONTEXT               = "contributor-process/description"
    RULES_VERSION_SECTION = "Rules version applied"

    def initialize(@description : PullRequestDescription, @template : PullRequestDescription, @rules_version : UInt32)
    end

    def perform : GateResult
      list_of_missing_headings = [] of String
      list_of_empty_headings = [] of String
      @template.list_of_sections.each do |template_section|
        section = @description.section_named?(template_section.heading)
        if section.nil?
          list_of_missing_headings << template_section.heading
        elsif section.blank? || section.normalized_body == template_section.normalized_body
          list_of_empty_headings << template_section.heading
        end
      end
      rules_version_problem = problem_with_rules_version unless list_of_missing_headings.includes?(RULES_VERSION_SECTION) || list_of_empty_headings.includes?(RULES_VERSION_SECTION)

      list_of_details = [] of String
      list_of_details << "Add these sections, with their `## ` headings exactly as the template has them: #{list_of_missing_headings.join(", ")}." unless list_of_missing_headings.empty?
      list_of_details << "Fill in these sections; write \"None\" in one that has nothing: #{list_of_empty_headings.join(", ")}." unless list_of_empty_headings.empty?
      list_of_details << rules_version_problem if rules_version_problem

      if list_of_details.empty?
        return GateResult.new(CONTEXT, GateState::Success, "Every template section is filled in; rules_version #{@rules_version}.")
      end
      list_of_details << "Edit the pull request description (the template is .github/pull_request_template.md); this check runs again on every edit."
      list_of_headings_to_fix = list_of_missing_headings + list_of_empty_headings
      list_of_headings_to_fix << RULES_VERSION_SECTION if rules_version_problem
      GateResult.new(CONTEXT, GateState::Failure, "Fill in: #{list_of_headings_to_fix.join(", ")}. Edit the description; this reruns.", list_of_details)
    end

    private def problem_with_rules_version : String?
      section = @description.section_named?(RULES_VERSION_SECTION)
      return nil unless section
      text_after_key = section.body.split("rules_version:", 2)[1]?
      stated_version = text_after_key ? StatedRulesVersion.leading_number?(text_after_key) : nil
      if stated_version.nil?
        "Under \"#{RULES_VERSION_SECTION}\", write `review_rules.yml rules_version: #{@rules_version}` (the number at the top of docs/contributing/review_rules.yml)."
      elsif stated_version != @rules_version
        "\"#{RULES_VERSION_SECTION}\" says rules_version #{stated_version}, but docs/contributing/review_rules.yml is at #{@rules_version}: check the change against the current rules, then write #{@rules_version}."
      end
    end
  end
end
