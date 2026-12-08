# Runs one step of Amber's contributor process inside a GitHub Actions job.
# It reads the event from GITHUB_EVENT_PATH, the repository from
# GITHUB_REPOSITORY and the token from GITHUB_TOKEN; titles, bodies and
# comments reach it only as data in the event file and API answers.
#
#   contributor_process greet                 # an issue, or a first-time pull request
#   contributor_process respond-to-comment    # /claim and /release on an issue
#   contributor_process check-gates           # the five pull request statuses
#   contributor_process sweep-claims          # ask quiet holders, release lapsed claims
#
# Options: --dry-run prints every write instead of making it; --pull-request N
# names the pull request for check-gates when the event does not.
require "option_parser"
require "random/secure"
require "../check_pull_request_gates"
require "../dry_run_github_connection"
require "../github/event"
require "../github_rest_connection"
require "../greet_first_time_pull_request"
require "../greet_new_issue"
require "../listed_maintainers"
require "../remind_or_release_stale_claims"
require "../respond_to_issue_comment"

USAGE = "Usage: contributor_process greet | respond-to-comment | check-gates | sweep-claims [--dry-run] [--pull-request N]"

command = ARGV.shift? || ""
dry_run = false
pull_request_number_option = 0

OptionParser.parse do |parser|
  parser.banner = USAGE
  parser.on("--dry-run", "print each write instead of making it") { dry_run = true }
  parser.on("--pull-request N", "the pull request check-gates judges") { |value| pull_request_number_option = value.to_i }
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

connection : Contributing::GithubConnection = Contributing::GithubRestConnection.new(repository, token)
connection = Contributing::DryRunGithubConnection.new(connection, STDOUT) if dry_run

case command
when "greet"
  if pull_request = event.pull_request
    Contributing::GreetFirstTimePullRequest.new(pull_request.number, repository, connection, STDOUT).perform
  elsif issue = event.issue
    Contributing::GreetNewIssue.new(issue.number, repository, connection, STDOUT).perform
  else
    abort "greet needs an issues or pull_request_target event"
  end
when "respond-to-comment"
  issue = event.issue
  comment = event.comment
  abort "respond-to-comment needs an issue_comment event" unless issue && comment
  listed_maintainers = Contributing::ListedMaintainers.new(File.read("MAINTAINERS.md"))
  Contributing::RespondToIssueComment.new(issue.number, issue.thread_of_a_pull_request?, comment, listed_maintainers, connection, STDOUT).perform
when "check-gates"
  pull_request_number = pull_request_number_option
  pull_request_number = event.pull_request.try(&.number) || event.issue.try(&.number) || 0 if pull_request_number == 0
  abort "check-gates needs a pull request event or --pull-request N" if pull_request_number == 0
  summary = IO::Memory.new
  Contributing::CheckPullRequestGates.new(
    pull_request_number: pull_request_number,
    repository: repository,
    connection: connection,
    template_text: File.read(".github/pull_request_template.md"),
    rule_data_text: File.read("docs/contributing/review_rules.yml"),
    security_policy_text: File.read("SECURITY.md"),
    maintainers_text: File.read("MAINTAINERS.md"),
    run_url: run_url,
    sets_statuses: true,
    output: summary,
    pull_request_in_event: event.pull_request,
  ).perform
  STDOUT.puts summary.to_s
  if step_summary_path = ENV["GITHUB_STEP_SUMMARY"]?
    File.write(step_summary_path, summary.to_s, mode: "a")
  end
when "sweep-claims"
  Contributing::RemindOrReleaseStaleClaims.new(connection, Time.utc, STDOUT).perform
else
  abort USAGE
end
