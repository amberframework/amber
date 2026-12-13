# Runs one step of Amber's contributor process inside a GitHub Actions job.
# It reads the event from GITHUB_EVENT_PATH, the repository from
# GITHUB_REPOSITORY and the token from GITHUB_TOKEN; titles, bodies and
# comments reach it only as data in the event file and API answers.
#
#   contributor_process greet                 # an issue, or a first-time pull request
#   contributor_process respond-to-comment    # /claim and /release on an issue
#   contributor_process check-gates           # the five pull request statuses
#   contributor_process set-statuses-from-run # on workflow_run: check a recorded result, then judge again
#   contributor_process sweep-claims          # ask quiet holders, release lapsed claims
#
# Options: --dry-run prints every write instead of making it; --pull-request N
# names the pull request for check-gates when the event does not;
# --record-to PATH makes check-gates write its results to PATH for the
# privileged run; --recorded PATH names that file for set-statuses-from-run
# (a missing file means the run recorded nothing).
require "option_parser"
require "random/secure"
require "../check_pull_request_gates"
require "../dry_run_github_connection"
require "../github/event"
require "../github_rest_connection"
require "../greet_first_time_pull_request"
require "../greet_new_issue"
require "../listed_maintainers"
require "../recorded_gate_results"
require "../remind_or_release_stale_claims"
require "../respond_to_issue_comment"
require "../set_statuses_from_recorded_run"

USAGE = "Usage: contributor_process greet | respond-to-comment | check-gates | set-statuses-from-run | sweep-claims [--dry-run] [--pull-request N] [--record-to PATH] [--recorded PATH]"

command = ARGV.shift? || ""
dry_run = false
pull_request_number_option = 0
record_to_path = ""
recorded_path = ""

OptionParser.parse do |parser|
  parser.banner = USAGE
  parser.on("--dry-run", "print each write instead of making it") { dry_run = true }
  parser.on("--pull-request N", "the pull request check-gates judges") { |value| pull_request_number_option = value.to_i }
  parser.on("--record-to PATH", "where check-gates writes its results") { |value| record_to_path = value }
  parser.on("--recorded PATH", "the results set-statuses-from-run checks") { |value| recorded_path = value }
  parser.on("-h", "--help", "show this help") do
    STDOUT.puts parser
    exit 0
  end
end

repository = ENV["GITHUB_REPOSITORY"]? || abort("GITHUB_REPOSITORY is not set")
token = ENV["GITHUB_TOKEN"]? || abort("GITHUB_TOKEN is not set")
event_path = ENV["GITHUB_EVENT_PATH"]?
event = event_path ? Contributing::Github::Event.from_json(File.read(event_path)) : Contributing::Github::Event.new
run_url = "#{ENV["GITHUB_SERVER_URL"]? || "https://github.com"}/#{repository}/actions/runs/#{ENV["GITHUB_RUN_ID"]? || "0"}"

# Output repeats text from outside the project (file names, comments). The
# runner reads a log line starting with `::` as a command, so commands stay
# off, under a token nobody can guess, until this program exits.
stop_commands_token = Random::Secure.hex(16)
STDOUT.puts "::stop-commands::#{stop_commands_token}"
at_exit { STDOUT.puts "::#{stop_commands_token}::" }

# Returns the five checks for *pull_request_number*, judged with this
# checkout's template, rule data, security policy and maintainers list.
def build_gates(policy : Contributing::RepositoryPolicy, directory : String, pull_request_number : Int32, pull_request_in_event : Contributing::Github::PullRequest?, repository : String, connection : Contributing::GithubConnection, run_url : String, summary : IO) : Contributing::CheckPullRequestGates
  Contributing::CheckPullRequestGates.new(
    pull_request_number: pull_request_number,
    repository: repository,
    connection: connection,
    policy: policy,
    template_text: policy.read(directory, ".github/pull_request_template.md", policy.description?),
    rule_data_text: policy.read(directory, "docs/contributing/review_rules.yml", policy.description? || policy.author_gate?),
    security_policy_text: policy.read(directory, "SECURITY.md", policy.approval? || policy.author_gate?),
    maintainers_text: policy.read(directory, "MAINTAINERS.md", policy.approval? || policy.author_gate?),
    run_url: run_url,
    sets_statuses: true,
    output: summary,
    pull_request_in_event: pull_request_in_event,
  )
end

# Prints *summary* and adds it to the job's summary page.
def write_summary(summary : IO::Memory) : Nil
  STDOUT.puts summary.to_s
  if step_summary_path = ENV["GITHUB_STEP_SUMMARY"]?
    File.write(step_summary_path, summary.to_s, mode: "a")
  end
end

connection : Contributing::GithubConnection = Contributing::GithubRestConnection.new(repository, token)
connection = Contributing::DryRunGithubConnection.new(connection, STDOUT) if dry_run

policy = Contributing::RepositoryPolicy.new(
  ENV["CONTRIBUTOR_BRANCH"]? || "v2-dev",
  ENV["CONTRIBUTOR_CLAIM_LABEL"]? || "claimed",
  ENV["CONTRIBUTOR_REVIEW_GATES"]? || "all",
)
directory = ENV["CONTRIBUTOR_POLICY"]? || "."

case command
when "greet"
  if pull_request = event.pull_request
    Contributing::GreetFirstTimePullRequest.new(pull_request.number, repository, connection, STDOUT, policy).perform
  elsif issue = event.issue
    Contributing::GreetNewIssue.new(issue.number, repository, connection, STDOUT, policy).perform
  else
    abort "greet needs an issues or pull request event"
  end
when "respond-to-comment"
  issue = event.issue
  comment = event.comment
  abort "respond-to-comment needs an issue_comment event" unless issue && comment
  listed_maintainers = Contributing::ListedMaintainers.new(policy.read(directory, "MAINTAINERS.md", false))
  Contributing::RespondToIssueComment.new(issue.number, issue.thread_of_a_pull_request?, comment, listed_maintainers, connection, STDOUT, policy).perform
when "check-gates"
  pull_request_number = pull_request_number_option
  pull_request_number = event.pull_request.try(&.number) || event.issue.try(&.number) || 0 if pull_request_number == 0
  abort "check-gates needs a pull request event or --pull-request N" if pull_request_number == 0
  summary = IO::Memory.new
  gates = build_gates(policy, directory, pull_request_number, event.pull_request, repository, connection, run_url, summary)
  gates.perform
  unless record_to_path.empty?
    pull_request_in_event = event.pull_request
    abort "--record-to needs a pull_request event" unless pull_request_in_event
    recorded = Contributing::RecordedGateResults.from_results(pull_request_in_event.number, pull_request_in_event.head.sha, event.action, gates.list_of_results)
    File.write(record_to_path, recorded.to_json)
    summary.puts
    summary.puts "Recorded these results in #{Contributing::RecordedGateResults::FILE_NAME} for the run that sets the statuses."
  end
  write_summary(summary)
when "set-statuses-from-run"
  workflow_run = event.workflow_run
  abort "set-statuses-from-run needs a workflow_run event" unless workflow_run
  abort "set-statuses-from-run needs --recorded PATH" if recorded_path.empty?
  recorded_text = File.exists?(recorded_path) ? File.read(recorded_path) : nil
  summary = IO::Memory.new
  build_gates_for_run = ->(number : Int32, pull_request : Contributing::Github::PullRequest) do
    build_gates(policy, directory, number, pull_request, repository, connection, run_url, summary)
  end
  begin
    Contributing::SetStatusesFromRecordedRun.new(recorded_text, workflow_run, repository, connection, build_gates_for_run, summary, policy).perform
  rescue refused : Contributing::RecordedResultsRefused
    write_summary(summary)
    abort refused.message
  end
  write_summary(summary)
when "sweep-claims"
  Contributing::RemindOrReleaseStaleClaims.new(connection, Time.utc, STDOUT, policy).perform
else
  abort USAGE
end
