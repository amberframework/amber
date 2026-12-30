# frozen_string_literal: true

require "json"
require "net/http"

# Compares the known-issues page with the release's issue list and with GitHub.
# ruby scripts/check_known_issues.rb
class KnownIssues
  LIST = "docs/release-candidate-1/open-issues.txt"
  PAGE = "docs/release-candidate-1/known-issues.md"
  ISSUE = /\A[\w.-]+\/[\w.-]+#[1-9]\d*\z/
  # A row is a bullet or a table line that starts with its issue's link.
  ROW = %r{^(?:- |\| )\[[^\]\n]*\]\(https://github\.com/([\w.-]+/[\w.-]+)/issues/([1-9]\d*)\)}
  ATTEMPTS = 2
  SECONDS_PER_WAIT = 10
  WORKERS = 8 # About 50 issues, so a silent GitHub ends within three minutes.
  class Invalid < StandardError; end

  def self.list(text)
    issues = text.split("\n")
    raise Invalid, "#{LIST} names no issue" if issues.empty?
    issues.each { |issue| raise Invalid, "#{LIST} holds #{issue.inspect}, expected OWNER/REPO#N" unless ISSUE.match?(issue) }
    twice = issues.find { |issue| issues.count(issue) > 1 }
    raise Invalid, "#{LIST} names #{twice} twice" if twice
    issues
  end

  def self.rows(text)
    text.scan(ROW).map { |repository, number| "#{repository}##{number}" }.uniq
  end

  # The whole rule for one issue that is on the list or has a row. Any state but "open" and "closed" is silence,
  # and an issue GitHub is silent about counts as open.
  def self.faults(issue, row, state)
    faults = []
    faults << "#{issue}: GitHub gave no answer, so it counts as open" unless %w[open closed].include?(state)
    faults << "#{issue}: closed, so its row leaves #{PAGE}" if row && state == "closed"
    faults << "#{issue}: open and without a row in #{PAGE}" if !row && state != "closed"
    faults
  end

  def self.check(listed, rows, states)
    (listed | rows).flat_map { |issue| faults(issue, rows.include?(issue), states[issue]) }
  end

  # Returns "open", "closed" or nil. Asks again once before it reports silence.
  def self.state(issue, token)
    repository, number = issue.split("#")
    request = Net::HTTP::Get.new("/repos/#{repository}/issues/#{number}", "Accept" => "application/vnd.github+json")
    request["Authorization"] = "Bearer #{token}" if token
    ATTEMPTS.times do
      begin
        response = Net::HTTP.start("api.github.com", 443, use_ssl: true, open_timeout: SECONDS_PER_WAIT,
                                                          read_timeout: SECONDS_PER_WAIT) { |http| http.request(request) }
        return JSON.parse(response.body)["state"] if response.is_a?(Net::HTTPOK)
      rescue SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError,
             Net::HTTPBadResponse, JSON::ParserError
        next
      end
    end
    nil
  end

  def self.states(issues, token)
    waiting = Queue.new
    issues.each { |issue| waiting << issue }
    WORKERS.times { waiting << nil }
    answers = Queue.new
    Array.new(WORKERS) do
      Thread.new do
        while (issue = waiting.pop)
          answers << [issue, state(issue, token)]
        end
      end
    end.each(&:join)
    Array.new(answers.size) { answers.pop }.to_h
  end

  def self.run(root, token, output)
    listed = list(File.read(File.join(root, LIST)))
    rows = rows(File.read(File.join(root, PAGE)))
    faults = check(listed, rows, states(listed | rows, token))
    output.puts faults
    output.puts "Known issues: #{listed.size} listed, #{rows.size} rows, #{faults.size} faults"
    faults.empty? ? 0 : 1
  rescue Invalid, SystemCallError => error
    output.puts error.message
    1
  end
end

exit KnownIssues.run(File.expand_path("..", __dir__), ENV["GH_TOKEN"], $stdout) if $PROGRAM_NAME == __FILE__
