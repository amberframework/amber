#!/usr/bin/env ruby
# frozen_string_literal: true

# Stops a release while a private security fix that belongs in it is still open.
#
#   ruby scripts/check_private_fixes.rb 2.0.0-beta.24
#
# An owner of the organization runs it with `gh` signed in: GitHub shows draft advisories only to
# them. An advisory blocks the release when it is unpublished ("draft" or "triage") and either
#   * names this version or an earlier one as its patched version, or
#   * names no patched version yet, so that somebody has to decide.
# Its output holds advisory IDs and versions only, so it can go into a release record.
#
# Exit 0: nothing is waiting. Exit 1: the release has to wait. Exit 2: the list could not be read.
require "json"
require "open3"
require "rubygems"

module PrivateFixes
  ORGANIZATION = "amberframework"
  REPOSITORY = "#{ORGANIZATION}/amber"
  OPEN_STATES = %w[draft triage].freeze

  module_function

  def version(text)
    Gem::Version.new(text.to_s.strip.sub(/\Av/, ""))
  end

  # The advisories that keep `release` from going out, each with its reason.
  def blocking(advisories, release)
    limit = version(release)
    advisories.select { |advisory| OPEN_STATES.include?(advisory["state"]) }.map do |advisory|
      patched = patched_versions(advisory)
      due = patched.select { |text| version(text) <= limit }.min_by { |text| version(text) }
      if patched.empty?
        [advisory["ghsa_id"], "names no patched version"]
      elsif due
        [advisory["ghsa_id"], "promises its fix in #{due}"]
      end
    end.compact
  end

  def patched_versions(advisory)
    (advisory["vulnerabilities"] || []).flat_map do |entry|
      entry["patched_versions"].to_s.scan(/\d+(?:\.\d+)+(?:-[0-9A-Za-z.]+)?/)
    end
  end

  # The repository's own list answers `200 []` to an account it does not trust, which reads like "nothing
  # is waiting". The organization's list is therefore the source, and it always holds published advisories
  # too: a list without a single one means that this account cannot see them.
  def fetch
    text, error, status = Open3.capture3("gh", "api", "--paginate", "--slurp",
      "orgs/#{ORGANIZATION}/security-advisories?per_page=100")
    raise "gh could not list the advisories: #{error.lines.last.to_s.strip}" unless status.success?
    of_this_repository(JSON.parse(text).flatten(1))
  end

  # The organization's list names the repository only in each advisory's link.
  def of_this_repository(advisories)
    raise "the list is empty: sign in to gh as an owner of #{ORGANIZATION}" if advisories.empty?
    advisories.select { |advisory| advisory["html_url"].to_s.start_with?("https://github.com/#{REPOSITORY}/") }
  end
end

if $PROGRAM_NAME == __FILE__
  release = ARGV.first
  unless ARGV.size == 1 && release.match?(/\Av?\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?\z/)
    warn "usage: ruby scripts/check_private_fixes.rb VERSION"
    exit 2
  end

  begin
    waiting = PrivateFixes.blocking(PrivateFixes.fetch, release)
  rescue StandardError => error
    warn "check_private_fixes: #{error.message}"
    exit 2
  end

  if waiting.empty?
    puts "No unpublished advisory is waiting for #{release}."
  else
    waiting.each { |id, reason| puts "#{id} #{reason}" }
    puts "Release #{release} has to wait: merge these fixes first, or change the version they promise."
    exit 1
  end
end
