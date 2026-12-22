#!/usr/bin/env ruby
# frozen_string_literal: true

# Stops a release while a private security fix that belongs in it is still open.
#
#   ruby scripts/check_private_fixes.rb 2.0.0-beta.24
#
# An owner of the organization runs it with `gh` signed in: GitHub shows draft advisories only to
# them. An advisory blocks the release when it is unpublished ("draft" or "triage") and
#   * names this version or an earlier one as its patched version, or
#   * has an affected package without a patched version, or with one this script cannot read as
#     MAJOR.MINOR.PATCH[-PRERELEASE], so that somebody has to decide.
# Keep its output private: it names advisories that nobody has published yet.
#
# Exit 0: nothing is waiting. Exit 1: the release has to wait. Exit 2: the list could not be read.
require "json"
require "open3"
require "rubygems"

module PrivateFixes
  ORGANIZATION = "amberframework"
  REPOSITORY = "#{ORGANIZATION}/amber"
  # Every other state ("draft", "triage", or one GitHub adds later) counts as unpublished.
  FINISHED_STATES = %w[published closed withdrawn].freeze
  VERSION = /v?\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*)?/.freeze
  # The whole field: one version or several with commas between them, each with an optional operator.
  PATCHED_VERSIONS = /\A\s*(?:>=|>|=)?\s*#{VERSION}(?:\s*,\s*(?:>=|>|=)?\s*#{VERSION})*\s*\z/.freeze

  module_function

  def version(text)
    Gem::Version.new(text.to_s.strip.sub(/\Av/, ""))
  end

  # The advisories that keep `release` from going out, each with its reason.
  def blocking(advisories, release)
    limit = version(release)
    advisories.reject { |advisory| FINISHED_STATES.include?(advisory["state"]) }.map do |advisory|
      reason = reason_to_wait(advisory, limit)
      [advisory["ghsa_id"], reason] if reason
    end.compact
  end

  # Every affected package has to name a later version. A field that is not understood blocks too, and is
  # not repeated in the reason.
  def reason_to_wait(advisory, limit)
    fields = (advisory["vulnerabilities"] || []).map { |entry| entry["patched_versions"].to_s.strip }
    return "names no patched version" if fields.empty? || fields.any?(&:empty?)
    return "names a patched version that cannot be read" unless fields.all? { |field| field.match?(PATCHED_VERSIONS) }

    due = fields.flat_map { |field| field.scan(VERSION) }.select { |text| version(text) <= limit }
    "promises its fix in #{due.min_by { |text| version(text) }}" unless due.empty?
  end

  # The repository's own list answers `200 []` to an account it does not trust, which reads like "nothing
  # is waiting". The organization's list is therefore the source, and it always holds published advisories
  # too: an empty one means that this account cannot see them.
  def fetch
    text, error, status = Open3.capture3("gh", "api", "--paginate", "--slurp",
      "orgs/#{ORGANIZATION}/security-advisories?per_page=100")
    raise "gh could not list the advisories: #{error.lines.last.to_s.strip}" unless status.success?
    of_this_repository(JSON.parse(text).flatten(1))
  end

  # The organization's list names the repository only in each advisory's link. This repository has advisories,
  # so finding none of them (after a rename, for example) is an error too.
  def of_this_repository(advisories)
    raise "the list is empty: sign in to gh as an owner of #{ORGANIZATION}" if advisories.empty?
    here = advisories.select { |advisory| advisory["html_url"].to_s.start_with?("https://github.com/#{REPOSITORY}/") }
    raise "the list names no advisory of #{REPOSITORY}" if here.empty?
    here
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
