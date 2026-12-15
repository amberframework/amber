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

  # Evaluates STATUS_GROUP for an event payload the way GitHub's expression
  # `||` does: the first operand that is not null, false, 0 or empty.
  def self.status_group(event_json : String) : String
    event = JSON.parse(event_json)
    issue_number = pull_request_number(event.dig?("issue", "number"))
    linked_numbers = event.dig?("workflow_run", "pull_requests").try(&.as_a?) || [] of JSON::Any
    linked_number = pull_request_number(linked_numbers.first?.try(&.["number"]?))
    key = if issue_number && issue_number != 0_u32
            issue_number.to_s
          elsif linked_number && linked_number != 0_u32
            linked_number.to_s
          else
            repository = event.dig?("workflow_run", "head_repository", "full_name").try(&.as_s?) || ""
            branch = event.dig?("workflow_run", "head_branch").try(&.as_s?) || ""
            "#{repository}:#{branch}"
          end
    "contributor-process-statuses-#{key}"
  end

  # A pull request number from the payload, or nil when it is missing or
  # outside UInt32.
  def self.pull_request_number(value : JSON::Any?) : UInt32?
    number = value.try(&.as_i64?)
    return nil unless number && number >= 0 && number <= UInt32::MAX
    number.to_u32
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

  it "cancels only the two status writers, and lets claims and the project job run to the end" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    text.scan("cancel-in-progress: true").size.should eq 2
    text.scan("cancel-in-progress: false").size.should eq 3
  end

  it "queues consecutive claims in one repository-wide group" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    ["claim-or-release", "sweep-claims"].each do |writer|
      section = text.split("\n  #{writer}:\n", 2).last.split(/\n  [a-z-]+:\n/, 2).first
      section.should contain "group: contributor-process-claims\n      queue: max\n      cancel-in-progress: false"
    end
  end

  it "gives both status writers the same group per pull request, where a newer run cancels the older" do
    text = ContributorWorkflowsSpec.read(".github/workflows/contributor-process.yml")
    {"check-gates", "set-statuses-from-pull-request-run"}.each do |job|
      section = text.partition("  #{job}:\n")[2].partition("    steps:")[0]
      section.should contain "group: #{ContributorWorkflowsSpec::STATUS_GROUP}\n      cancel-in-progress: true"
      section.should contain "statuses: write"
    end
  end

  describe "the status group key" do
    comment_on_2080 = %({"issue": {"number": 2080, "pull_request": {}}})
    run_linked_to_2080 = %({"workflow_run": {"pull_requests": [{"number": 2080}], "head_repository": {"full_name": "amberframework/amber"}, "head_branch": "fix/2036"}})

    it "is the same for a comment on a pull request and a workflow_run linked to it" do
      ContributorWorkflowsSpec.status_group(comment_on_2080).should eq "contributor-process-statuses-2080"
      ContributorWorkflowsSpec.status_group(run_linked_to_2080).should eq "contributor-process-statuses-2080"
    end

    it "differs between two pull requests, so they run at the same time" do
      ContributorWorkflowsSpec.status_group(%({"issue": {"number": 2081, "pull_request": {}}})).should_not eq ContributorWorkflowsSpec.status_group(comment_on_2080)
    end

    it "falls back to the head repository and branch for a fork's workflow_run, which GitHub links to no pull request" do
      fork_run = %({"workflow_run": {"pull_requests": [], "head_repository": {"full_name": "someone/amber"}, "head_branch": "fix/2036"}})
      ContributorWorkflowsSpec.status_group(fork_run).should eq "contributor-process-statuses-someone/amber:fix/2036"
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
