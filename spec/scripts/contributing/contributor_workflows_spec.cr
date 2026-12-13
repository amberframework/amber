require "spec"
require "../../../scripts/contributing/check_recorded_results_belong_to_run"

# Holds the workflows to the safety rules the contributor process states:
# actions pinned to a full commit SHA, no `${{ }}` expression inside a
# `run:` script, and v2-dev as the only code a privileged job checks out.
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
    text.should contain "types: [created, edited, deleted]"
    text.should contain "contains(github.event.changes.body.from, 'pre-review result')"
    text.should contain "contains(github.event.changes.body.from, 'approved')"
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

  it "lets a running job finish, so later events cannot keep canceling the gates" do
    ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml").should_not contain "cancel-in-progress: true"
    ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml").scan("cancel-in-progress: false").size.should eq 6
  end

  it "queues consecutive claims and serializes the three status writers together" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    ["claim-or-release", "sweep-claims"].each do |writer|
      section = text.split("\n  #{writer}:\n", 2).last.split(/\n  [a-z-]+:\n/, 2).first
      section.should contain "group: contributor-process-claims\n      queue: max\n      cancel-in-progress: false"
    end
    {"check-gates", "set-statuses-from-pull-request-run", "refresh-claims"}.each do |job|
      section = text.partition("  #{job}:\n")[2].partition("    steps:")[0]
      section.should contain "group: contributor-process-statuses\n      queue: max\n      cancel-in-progress: false"
      section.should contain "statuses: write"
    end
  end

  it "refreshes issue statuses after claims, sweeps and manual changes" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    job = text.partition("  refresh-claims:\n")[2].partition("  sync-project:\n")[0]
    text.should contain "claim_changed: ${{ steps.respond.outputs.claim_changed }}"
    text.should contain "id: respond"
    text.should_not contain "needs.claim-or-release.result"
    project = text.partition("  sync-project:\n")[2]
    text.should contain "statuses_checked: ${{ steps.judge.outputs.statuses_checked }}"
    project.should contain "needs.check-gates.outputs.statuses_checked == 'true'"
    project.should_not contain "needs.check-gates.result"
    project.should contain "needs.claim-or-release.outputs.claim_changed == 'true'"
    text.should contain "released_issues: ${{ steps.sweep.outputs.released_issues }}"
    job.should contain "RELEASED_ISSUES: ${{ needs.sweep-claims.outputs.released_issues }}"
    job.should contain "needs: [claim-or-release, sweep-claims]"
    job.should contain "needs.claim-or-release.outputs.claim_changed == 'true' || needs.sweep-claims.outputs.released_issues != ''"
    job.should contain %(["assigned","unassigned","closed","reopened"])
    job.should contain "statuses: write"
    job.should contain "issues: read"
    ContributorWorkflowsSpec.list_of_run_scripts(job).should eq [%('"$RUNNER_TEMP/contributor_process" refresh-claims')]
  end
end
