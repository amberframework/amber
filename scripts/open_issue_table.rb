# frozen_string_literal: true

require "digest/sha2"
require "json"
require "net/http"

# The table of open issues on the known-issues page: every open issue of the
# milestone that has no written row above it.
#
# ruby scripts/open_issue_table.rb [EXCLUDED_FILE]
#
# EXCLUDED_FILE holds one OWNER/REPO#N per line and stays outside the
# repository. Its issues are counted and never named.
class OpenIssueTable
  PAGE = "docs/release-candidate-1/known-issues.md"
  MILESTONE = "2.0.0"
  REPOSITORIES = %w[amberframework/amber amberframework/amber_cli crimson-knight/grant].freeze
  DATABASES = {"SQLite" => /sqlite/i, "PostgreSQL" => /postgres/i, "MySQL" => /mysql/i}.freeze
  ISSUE = /\A[\w.-]+\/[\w.-]+#[1-9]\d*\z/
  # A row is a bullet or a table line that starts with its issue's link.
  ROW = %r{^(?:- |\| )\[[^\]\n]*\]\(https://github\.com/([\w.-]+/[\w.-]+)/issues/([1-9]\d*)\)}
  FIRST = "<!-- open-issues:start -->\n"
  LAST = "<!-- open-issues:end -->\n"
  HEAD = "| Issue | Title | Database |\n| --- | --- | --- |\n"
  LEFT_OUT_LABEL = "Open issues of milestone #{MILESTONE} without a line on this page: "
  LEFT_OUT = /^#{Regexp.escape(LEFT_OUT_LABEL)}(\d+)(?: <!-- sha256:([0-9a-f]{64}) -->)?$/
  MARKUP = /[&<>|`*_\[\]\\~$]/
  ATTEMPTS = 2
  SECONDS_PER_WAIT = 10
  PER_PAGE = 100
  class Invalid < StandardError; end

  # An open issue as GitHub states it.
  Issue = Struct.new(:id, :title, :labels) do
    def line
      repository, number = id.split("#")
      "| [#{id}](https://github.com/#{repository}/issues/#{number}) | #{OpenIssueTable.plain(title)} | #{database} |\n"
    end

    def database
      words = [title, *labels].join("\n")
      named = DATABASES.select { |_, pattern| pattern.match?(words) }.keys
      named.empty? ? "all" : named.join(", ")
    end
  end

  # Anyone can write an issue title. Markup becomes character references, and a zero-width space after "@" ends a mention.
  def self.plain(title)
    title.gsub(/[[:cntrl:]]/, " ").gsub(MARKUP) { |mark| "&##{mark.ord};" }.gsub("@", "@&#8203;")
  end

  def self.ids(text)
    text.scan(ROW).map { |repository, number| "#{repository}##{number}" }
  end

  # Returns the text before the table, the table, and the text after it.
  def self.parts(page)
    raise Invalid, "#{PAGE} needs one #{FIRST.strip} before one #{LAST.strip}" unless
      page.scan(FIRST).size == 1 && page.scan(LAST).size == 1 && page.index(FIRST) < page.index(LAST)
    before, rest = page.split(FIRST, 2)
    table, after = rest.split(LAST, 2)
    raise Invalid, "#{PAGE} needs one line with the number of issues left out" unless after.scan(LEFT_OUT).size == 1
    [before, table, after]
  end

  def self.written(page)
    before, _, after = parts(page)
    ids(before + after).uniq
  end

  def self.render(issues)
    HEAD + issues.sort_by { |issue| place(issue.id) }.map(&:line).join
  end

  def self.place(id)
    repository, number = id.split("#")
    [repository, number.to_i]
  end

  # Identifies the set without printing its members. Zero alone identifies the empty set.
  def self.omission_checksum(ids)
    Digest::SHA256.hexdigest(ids.sort.join("\n")) unless ids.empty?
  end

  # Returns the page with its table and omission line renewed.
  def self.write(page, open_issues, excluded)
    before, _, after = parts(page)
    written = written(page)
    remaining = open_issues.reject { |issue| written.include?(issue.id) }
    omitted, shown = remaining.partition { |issue| excluded.include?(issue.id) }
    omitted_ids = omitted.map(&:id).uniq
    line = "#{LEFT_OUT_LABEL}#{omitted_ids.size}"
    if checksum = omission_checksum(omitted_ids)
      line += " <!-- sha256:#{checksum} -->"
    end
    before + FIRST + render(shown) + LAST + after.sub(LEFT_OUT, line)
  end

  # Names changed rows and reports a change in the omitted set without naming its members.
  def self.faults(page, open_issues)
    _, table, after = parts(page)
    written = written(page)
    open = open_issues.map { |issue| [issue.id, issue] }.to_h
    shown = ids(table)
    faults = shown.uniq.map { |id| line_fault(id, table, open[id], written.include?(id)) }.compact
    if faults.empty? && table != render(shown.uniq.map { |id| open.fetch(id) })
      faults << "The table is not the one that scripts/open_issue_table.rb writes"
    end
    missing = open.keys - shown - written
    recorded = after.match(LEFT_OUT)
    expected = recorded[1].to_i
    if missing.size != expected
      faults << "#{missing.size} open issues are not in the table; the page says #{expected}"
    elsif recorded[2] != omission_checksum(missing)
      faults << "The set of open issues left out does not match the page"
    end
    faults
  end

  def self.line_fault(id, table, issue, written)
    return "#{id}: closed or outside milestone #{MILESTONE}, so its line leaves the table" unless issue
    return "#{id}: has a written row, so its line leaves the table" if written
    "#{id}: its title or labels changed, so its line changes" unless table.lines.include?(issue.line)
  end

  # Returns GitHub's answer, or nil after it was silent twice.
  def self.answer(path, token)
    request = Net::HTTP::Get.new(path, "Accept" => "application/vnd.github+json")
    request["Authorization"] = "Bearer #{token}" if token
    ATTEMPTS.times do
      begin
        response = Net::HTTP.start("api.github.com", 443, use_ssl: true, open_timeout: SECONDS_PER_WAIT,
                                                          read_timeout: SECONDS_PER_WAIT) { |http| http.request(request) }
        return JSON.parse(response.body) if response.is_a?(Net::HTTPOK)
      rescue SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError,
             Net::HTTPBadResponse, JSON::ParserError
        next
      end
    end
    nil
  end

  # Returns the open issues of the milestone in every repository. Any silence ends the read, so no part passes for the whole.
  def self.open_issues(token)
    REPOSITORIES.flat_map do |repository|
      milestones = pages("/repos/#{repository}/milestones?state=all", token)
      milestone = milestones.find { |entry| entry["title"] == MILESTONE }
      raise Invalid, "#{repository} has no milestone #{MILESTONE}" unless milestone
      issues = pages("/repos/#{repository}/issues?state=open&sort=created&direction=asc&milestone=#{milestone["number"]}", token)
      issues.reject { |entry| entry.key?("pull_request") }.map do |entry|
        Issue.new("#{repository}##{entry["number"]}", entry["title"], entry["labels"].map { |label| label["name"] })
      end
    end
  end

  def self.pages(path, token)
    entries = []
    (1..).each do |number|
      page = answer("#{path}&per_page=#{PER_PAGE}&page=#{number}", token)
      raise Invalid, "GitHub gave no answer for #{path[/\A[^?]+/]}" unless page
      entries.concat(page)
      return entries if page.size < PER_PAGE
    end
  end

  # Reads the excluded issues. A message names the line's number and never its text.
  def self.excluded(path, root)
    return [] unless path
    raise Invalid, "Keep the excluded file outside the repository" if File.realpath(path).start_with?(File.realpath(root) + "/")
    File.read(path).split("\n").each_with_index.map do |line, index|
      raise Invalid, "Line #{index + 1} of the excluded file is not OWNER/REPO#N" unless ISSUE.match?(line)
      line
    end
  end

  def self.run(root, excluded_file, token, output)
    page = File.join(root, PAGE)
    before = File.read(page, encoding: "UTF-8")
    after = write(before, open_issues(token), excluded(excluded_file, root))
    File.write(page, after)
    output.puts "#{ids(parts(after)[1]).size} lines written; #{after[LEFT_OUT, 1]} open issues are not in the table"
    0
  rescue Invalid, SystemCallError => error
    output.puts error.message
    1
  end
end

if $PROGRAM_NAME == __FILE__
  exit OpenIssueTable.run(File.expand_path("..", __dir__), ARGV.first, ENV["GH_TOKEN"], $stdout)
end
