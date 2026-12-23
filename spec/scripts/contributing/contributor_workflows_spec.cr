require "spec"
require "json"
require "../../../scripts/contributing/check_recorded_results_belong_to_run"

# Holds the workflows to the safety rules the contributor process states:
# actions pinned to a full commit SHA, no `${{ }}` expression inside a
# `run:` script, and trusted code from Amber's v2-dev branch for native
# events or the caller's pinned Amber revision for reusable workflows.
module ContributorWorkflowsSpec
  REPOSITORY_PATH = File.expand_path("../../..", __DIR__)

  LIST_OF_WORKFLOW_PATHS = [
    ".github/workflows/contributor-process.yml",
    ".github/workflows/contributor-process-pull-request.yml",
    ".github/workflows/contributor-process-self-test.yml",
    ".github/actions/build-contributor-process/action.yml",
  ]

  def self.read(path : String) : String
    File.read(File.join(REPOSITORY_PATH, path))
  end

  # The status writers' concurrency group, exactly as both jobs write it.
  STATUS_GROUP = "contributor-process-statuses-${{ github.event.issue.number || github.event.workflow_run.pull_requests[0].number || format('{0}:{1}', github.event.workflow_run.head_repository.full_name, github.event.workflow_run.head_branch) }}"

  # The `concurrency.group` line of *job* in the contributor-process workflow.
  def self.group_of(job : String) : String
    section = read(".github/workflows/contributor-process.yml").partition("\n  #{job}:\n")[2].partition("    steps:")[0]
    line = section.lines.find(&.starts_with?("      group: "))
    raise "#{job} has no concurrency group" unless line
    line.lchop("      group: ")
  end

  # Evaluates *group* (the text after `group: `) for an event payload the
  # way GitHub does for the forms the workflow uses: a literal prefix, then
  # one `${{ }}` of operands joined by `||`, each a `github.event` path
  # (with `[0]` indexes) or `format('{0}:{1}', path, path)`. `||` takes the
  # first operand that is not null, false, 0 or empty. Any other form raises,
  # so a changed expression fails the spec instead of passing untested.
  def self.evaluate_group(group : String, event_json : String) : String
    prefix, _, rest = group.partition("${{ ")
    expression = rest.rchop(" }}")
    raise "unsupported group: #{group}" if rest.empty? || expression == rest
    event = JSON.parse(event_json)
    operands = expression.split(" || ")
    value = operands.each do |operand|
      text = operand_text(operand.strip, event)
      break text unless text.nil? || text.empty? || text == "0" || text == "false"
    end
    "#{prefix}#{value || ""}"
  end

  private def self.operand_text(operand : String, event : JSON::Any) : String?
    if operand.starts_with?("format('{0}:{1}', ") && operand.ends_with?(")")
      arguments = operand.lchop("format('{0}:{1}', ").rchop(")").split(", ")
      raise "unsupported format: #{operand}" unless arguments.size == 2
      return "#{path_text(arguments[0], event)}:#{path_text(arguments[1], event)}"
    end
    path_text(operand, event)
  end

  private def self.path_text(path : String, event : JSON::Any) : String?
    raise "unsupported operand: #{path}" unless path.starts_with?("github.event.") && path.matches?(/\A[a-z_.\[\]0-9]+\z/)
    value : JSON::Any? = event
    path.lchop("github.event.").split(".").each do |segment|
      name, _, index = segment.partition("[")
      value = value.try(&.as_h?).try(&.[name]?)
      value = value.try(&.as_a?).try(&.[index.rchop("]").to_i]?) unless index.empty?
    end
    value.try { |found| found.as_s? || found.raw.to_s }
  end

  # Returns the text of every `run:` script in *text*: a one-line
  # `run: command`, or the indented block under `run: |`.
  def self.list_of_run_scripts(text : String) : Array(String)
    list_of_scripts = [] of String
    list_of_lines = text.lines
    list_of_lines.each_with_index do |line, index|
      stripped_line = line.lstrip
      next unless stripped_line.starts_with?("run:")
      rest = stripped_line.lchop("run:").strip
      unless rest == "|" || rest == ">"
        list_of_scripts << rest
        next
      end
      indentation = line.size - stripped_line.size
      block = list_of_lines[(index + 1)..].take_while { |next_line| next_line.strip.empty? || next_line.size - next_line.lstrip.size > indentation }
      list_of_scripts << block.join('\n')
    end
    list_of_scripts
  end

  # Returns the action reference of every `uses:` line in *text*.
  def self.list_of_action_references(text : String) : Array(String)
    text.lines.compact_map do |line|
      stripped_line = line.lstrip.lchop("- ").lstrip
      next unless stripped_line.starts_with?("uses:")
      stripped_line.lchop("uses:").split('#').first.strip
    end
  end
end

describe "contributor-process workflows" do
  it "pins every action to a full commit SHA, or uses a local action" do
    ContributorWorkflowsSpec::LIST_OF_WORKFLOW_PATHS.each do |path|
      ContributorWorkflowsSpec.list_of_action_references(ContributorWorkflowsSpec.read(path)).each do |reference|
        next if reference.starts_with?("./")
        revision = reference.split('@', 2)[1]? || ""
        (revision.size == 40 && revision.each_char.all?(&.hex?)).should be_true
      end
    end
  end

  it "puts no ${{ }} expression inside a run script, so untrusted text never becomes shell code" do
    ContributorWorkflowsSpec::LIST_OF_WORKFLOW_PATHS.each do |path|
      ContributorWorkflowsSpec.list_of_run_scripts(ContributorWorkflowsSpec.read(path)).each do |script|
        script.should_not contain "${{"
      end
    end
  end

  it "checks out trusted Amber code at v2-dev or the reusable workflow revision for every job" do
    {".github/workflows/contributor-process.yml", ".github/workflows/contributor-process-pull-request.yml"}.each do |path|
      text = ContributorWorkflowsSpec.read(path)
      checkouts = text.lines.count(&.includes?("uses: actions/checkout@"))
      checkouts.should be > 0
      text.lines.count { |line| line.strip == "repository: amberframework/amber" }.should eq checkouts
      revision = "ref: ${{ github.repository == 'amberframework/amber' && 'v2-dev' || job.workflow_sha || '0000000000000000000000000000000000000000' }}"
      text.lines.count { |line| line.strip == revision }.should eq checkouts
      text.should contain "  workflow_call:\n    inputs:"
      text.should contain "      default_branch:"
      text.should contain "      review_gates:"
      text.should contain "      claim_label:"
      text.should_not contain "github.event.pull_request.head"
    end
  end

  it "uses no pull_request_target trigger, which GitHub blocks in public repositories by default" do
    ContributorWorkflowsSpec::LIST_OF_WORKFLOW_PATHS.each do |path|
      ContributorWorkflowsSpec.read(path).should_not contain "pull_request_target:"
    end
  end

  it "records every judged pull request in step one, and fails the run when the record is missing" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process-pull-request.yml")
    ContributorWorkflowsSpec.list_of_run_scripts(text).should eq [%('"$RUNNER_TEMP/contributor_process" check-gates --dry-run --record-to "$RUNNER_TEMP/results.json"')]
    text.should contain "          if-no-files-found: error\n"
  end

  it "gives step one a token that can only read" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process-pull-request.yml")
    text.should contain "\non:\n  pull_request:\n"
    text.should contain "\npermissions:\n  contents: read\n"
    text.should_not contain ": write"
  end

  it "sets statuses from step one only for a successful pull_request run of that very file" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    text.should contain %(workflow_run:\n    workflows: ["Contributor process (pull request)"]\n    types: [completed]\n)
    ContributorWorkflowsSpec.read(".github/workflows/contributor-process-pull-request.yml").should start_with "name: Contributor process (pull request)\n"
    condition = text.partition("  set-statuses-from-pull-request-run:\n")[2].partition("    runs-on:")[0].split.join(' ')
    condition.should contain "github.event.workflow_run.event == 'pull_request' &&"
    condition.should contain "github.event.workflow_run.conclusion == 'success' &&"
    condition.should contain "github.event.workflow_run.path == '.github/workflows/contributor-process-pull-request.yml'"
  end

  it "asks for only what step two needs: read the artifact, write statuses and the greeting" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    permissions = text.partition("  set-statuses-from-pull-request-run:\n")[2].partition("    permissions:\n")[2].partition("    steps:")[0]
    permissions.should eq "      actions: read\n      contents: read\n      issues: write\n      pull-requests: read\n      statuses: write\n"
  end

  it "downloads an artifact of at most 65,536 bytes and reads one named file from it, cut one byte past what the program reads" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    text.should contain %(unzip -p "$RUNNER_TEMP/recorded.zip" #{Contributing::RecordedGateResults::FILE_NAME} | head -c #{Contributing::CheckRecordedResultsBelongToRun::MAXIMUM_RECORDED_BYTES + 1} >)
    text.should contain "artifacts?name=#{Contributing::RecordedGateResults::ARTIFACT_NAME}"
    text.should contain %([ "$size_in_bytes" -le #{Contributing::CheckRecordedResultsBelongToRun::MAXIMUM_ARTIFACT_BYTES} ] ||)
    ContributorWorkflowsSpec.read(".github/workflows/contributor-process-pull-request.yml").should contain "name: #{Contributing::RecordedGateResults::ARTIFACT_NAME}\n"
  end

  it "gives the token no permission unless a job asks for it" do
    ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml").should contain "\npermissions: {}\n"
  end

  it "reads the run scripts of a block and of a one-line run" do
    text = "    run: echo one\n    run: |\n      echo two\n      echo three\n    name: next\n"
    ContributorWorkflowsSpec.list_of_run_scripts(text).should eq ["echo one", "      echo two\n      echo three"]
  end

  it "runs the gates for a comment only from the author, a member or a collaborator" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    text.should contain "types: [created, edited]"
    text.should contain %(contains(fromJSON('["OWNER", "MEMBER", "COLLABORATOR"]'), github.event.comment.author_association))
  end

  it "records pushes and body or base edits while leaving close and draft conversion to project sync" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process-pull-request.yml")
    job = text.partition("  record-gates:\n")[2].partition("    runs-on:")[0]
    condition = job.partition("    if: >-\n")[2].strip
    condition.should eq "github.event_name == 'pull_request' && github.event.action != 'closed' &&\n" \
                        "      github.event.action != 'converted_to_draft' &&\n" \
                        "      (github.event.action != 'edited' || github.event.changes.body || github.event.changes.base)"
  end

  it "lets every running job finish, so no status run or greeting is canceled" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    text.should_not contain "cancel-in-progress: true"
    text.scan("cancel-in-progress: false").size.should eq 5
  end

  it "queues claims per issue and the sweep in its own group, in order" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    {"claim-or-release" => "contributor-process-claims-${{ github.event.issue.number }}", "sweep-claims" => "contributor-process-claims-sweep"}.each do |writer, group|
      section = text.partition("\n  #{writer}:\n")[2].partition("    steps:")[0]
      section.should contain "group: #{group}\n      queue: max\n      cancel-in-progress: false"
    end
  end

  it "lets the claims job judge the holder's pull requests again" do
    section = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml").partition("\n  claim-or-release:\n")[2].partition("    steps:")[0]
    permissions = section.partition("    permissions:\n")[2]
    permissions.lines.map(&.strip).should eq ["contents: read", "issues: write", "pull-requests: read", "statuses: write"]
  end

  describe "the claims group key, evaluated from the claims job's own group line" do
    it "names the issue the /claim comment is on" do
      group = ContributorWorkflowsSpec.group_of("claim-or-release")
      ContributorWorkflowsSpec.evaluate_group(group, %({"issue": {"number": 2013}})).should eq "contributor-process-claims-2013"
    end

    it "differs between two issues, so their claims run at the same time" do
      group = ContributorWorkflowsSpec.group_of("claim-or-release")
      ContributorWorkflowsSpec.evaluate_group(group, %({"issue": {"number": 2014}})).should eq "contributor-process-claims-2014"
    end

    it "differs from the sweep's group" do
      ContributorWorkflowsSpec.group_of("sweep-claims").should eq "contributor-process-claims-sweep"
    end
  end

  it "gives both status writers the same group per pull request, queued in order" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    {"check-gates", "set-statuses-from-pull-request-run"}.each do |job|
      section = text.partition("  #{job}:\n")[2].partition("    steps:")[0]
      section.should contain "group: #{ContributorWorkflowsSpec::STATUS_GROUP}\n      queue: max\n      cancel-in-progress: false"
      section.should contain "statuses: write"
    end
  end

  describe "the status group key, evaluated from each status job's own group line" do
    comment_on_2080 = %({"issue": {"number": 2080, "pull_request": {}}})
    run_linked_to_2080 = %({"workflow_run": {"pull_requests": [{"number": 2080}], "head_repository": {"full_name": "amberframework/amber"}, "head_branch": "fix/2036"}})
    fork_run = %({"workflow_run": {"pull_requests": [], "head_repository": {"full_name": "someone/amber"}, "head_branch": "fix/2036"}})

    {"check-gates", "set-statuses-from-pull-request-run"}.each do |job|
      it "is the same for a comment on a pull request and a workflow_run linked to it (#{job})" do
        group = ContributorWorkflowsSpec.group_of(job)
        ContributorWorkflowsSpec.evaluate_group(group, comment_on_2080).should eq "contributor-process-statuses-2080"
        ContributorWorkflowsSpec.evaluate_group(group, run_linked_to_2080).should eq "contributor-process-statuses-2080"
      end

      it "differs between two pull requests, so they run at the same time (#{job})" do
        group = ContributorWorkflowsSpec.group_of(job)
        ContributorWorkflowsSpec.evaluate_group(group, %({"issue": {"number": 2081, "pull_request": {}}})).should eq "contributor-process-statuses-2081"
      end

      it "falls back to the head repository and branch for a fork's workflow_run, which GitHub links to no pull request (#{job})" do
        ContributorWorkflowsSpec.evaluate_group(ContributorWorkflowsSpec.group_of(job), fork_run).should eq "contributor-process-statuses-someone/amber:fix/2036"
      end
    end

    it "refuses a group form the evaluator does not know, so a changed expression fails here" do
      expect_raises(Exception, "unsupported operand: github.run_id") do
        ContributorWorkflowsSpec.evaluate_group("contributor-process-statuses-${{ github.run_id }}", comment_on_2080)
      end
    end
  end

  it "updates the project after claim changes and status checks" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    text.should contain "claim_changed: ${{ steps.respond.outputs.claim_changed }}"
    text.should contain "id: respond"
    text.should_not contain "needs.claim-or-release.result"
    project = text.partition("  sync-project:\n")[2]
    text.should contain "statuses_checked: ${{ steps.judge.outputs.statuses_checked }}"
    project.should contain "needs.check-gates.outputs.statuses_checked == 'true'"
    project.should_not contain "needs.check-gates.result"
    project.should contain "needs.claim-or-release.outputs.claim_changed == 'true'"
  end
end
