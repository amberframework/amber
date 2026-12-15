# frozen_string_literal: true

# Port of amberframework/beryl at a39c79e5. See decision 0014.
# ruby scripts/ci_changes.rb paths docs/rfc-map.md spec/amber/amber_spec.cr
# ruby scripts/ci_changes.rb github-output
require "open3"

class CiChanges
  GROUPS = %w[spec linkage regex lock macos].freeze
  MAX_CHANGED_PATHS = 10_000
  COMMIT_SHA = /\A[0-9a-f]{40}\z/
  class InputError < ArgumentError; end

  # check_beta_contract.sh, readme_version_spec.cr and guide_examples_spec.cr
  # read these directly. Both stock Crystal and crystal-alpha run those checks.
  SPEC_INPUTS = %w[
    README.md docs/README.md docs/beta-installation.md docs/getting-started.md
    docs/migration-guide.md RELEASE_NOTES_V2_BETA8.md
    docs/guides/configuration.md docs/guides/action-helpers.md
    docs/guides/performance.md docs/guides/schema-api.md
    scripts/check_beta_contract.sh scripts/install_pinned_iproute2.sh
  ].freeze

  # macOS runs for platform-specific changes only (decision 0015). These
  # paths are platform-specific by name; a changed Crystal file is also
  # platform-specific when it holds PLATFORM_CODE at the base or the head.
  MACOS_PATH = %r{\.(?:c|h|m|mm|swift|s|S)\z|\Ascripts/check_linkage\.sh\z|\Ascripts/linkage/}
  PLATFORM_CODE = /flag\?\(\s*:?"?(?:darwin|macos|apple|linux|unix|win32|windows|bsd|freebsd|openbsd|netbsd|dragonfly|android|gnu|musl|aarch64|arm|arm64|armhf|x86_64|i386|bits32|bits64|wasm32|wasi|solaris)\b|^\s*lib\s+[A-Z]|@\[Link\b|\bLibC\b|^\s*fun\s+[a-z_]/

  # These paths hold no platform code: documentation, Markdown anywhere,
  # release notes and the contributor-process programs, which run on Linux
  # in CI. They keep every other group they select, but never macOS.
  NO_MACOS_PATH = %r{\Adocs/|\.md\z|\ARELEASE_NOTES_|\Ascripts/contributing/}

  def self.groups_for_path(path)
    groups = groups_by_name(path)
    return groups - %w[macos] if path.match?(NO_MACOS_PATH)

    path.match?(MACOS_PATH) ? (groups | %w[macos]) : groups
  end

  def self.groups_by_name(path)
    return %w[spec] if SPEC_INPUTS.include?(path)
    return [] if path == "CHANGELOG.md" || path.match?(%r{\Adocs/.+\.md\z})
    return [] if path.match?(%r{\Adocs/brand/[^/]+\.(?:svg|png)\z})
    return %w[spec regex] if path.start_with?("spec/")
    return %w[spec linkage regex] if path.start_with?("src/amber/")
    return %w[linkage] if path == "scripts/check_linkage.sh"
    # The whole-tree formatter in the spec jobs also sees the linkage programs.
    return %w[spec linkage] if path.start_with?("scripts/linkage/")
    return %w[regex] if path == "scripts/check_regex_on_mica.sh"
    return %w[lock] if path == "scripts/install_pinned_minecart.sh"

    GROUPS
  end

  def self.select_for_paths(paths)
    raise InputError, "expected at least 1 changed path, got 0" if paths.empty?
    if paths.size > MAX_CHANGED_PATHS
      raise InputError, "changed path count #{paths.size} exceeds maximum #{MAX_CHANGED_PATHS}"
    end

    enabled = paths.flat_map do |path|
      raise InputError, "changed path must be a String, got #{path.class}" unless path.is_a?(String)
      raise InputError, "changed path must not be empty" if path.empty?
      raise InputError, "changed path must not contain NUL bytes" if path.include?("\0")
      if path.split("/", -1).any? { |part| ["", ".", ".."].include?(part) }
        raise InputError, "changed path must stay inside the repository: #{path.inspect}"
      end
      groups_for_path(path)
    end
    GROUPS.to_h { |group| [group, enabled.include?(group)] }
  end

  # Include both ends of renames and the actual paths after upstream moves.
  # Each diff must independently succeed and contain changes.
  def self.changed_paths_from_git(root, base, head, merge)
    [base, head, merge].each do |sha|
      raise InputError, "expected a 40-character lowercase hex commit SHA" unless COMMIT_SHA.match?(sha)
    end
    [head, merge].uniq.flat_map do |tip|
      output, _, status = Open3.capture3("git", "-C", root, "diff", "--no-renames",
                                         "--name-only", "-z", "#{base}...#{tip}", "--", binmode: true)
      raise InputError, "git diff unavailable or empty" unless status.success? && output.end_with?("\0")

      output.split("\0")
    end.uniq
  end

  # A Crystal file holds platform code at any of the given commits. A path
  # absent from every commit is an input error.
  def self.platform_code?(root, path, commits)
    found = false
    sources = commits.uniq.filter_map do |sha|
      source, _, status = Open3.capture3("git", "-C", root, "cat-file", "-p", "#{sha}:#{path}", binmode: true)
      next unless status.success?

      found = true
      source
    end
    raise InputError, "changed path is absent from every commit: #{path.inspect}" unless found

    sources.any? { |source| source.scrub.match?(PLATFORM_CODE) }
  end

  def self.merge_base(root, base, head)
    output, _, status = Open3.capture3("git", "-C", root, "merge-base", base, head)
    sha = output.strip
    raise InputError, "merge base unavailable" unless status.success? && COMMIT_SHA.match?(sha)

    sha
  end

  # The current tip of the base branch, fetched by the workflow. The event's
  # pull_request.base.sha keeps the base of the last push on a reopen or a
  # rerun, so diffing from it would count base-branch changes as the PR's.
  def self.base_tip(root, base_ref)
    output, _, status = Open3.capture3("git", "-C", root, "rev-parse", "--verify", "--quiet",
                                       "refs/remotes/origin/#{base_ref}^{commit}")
    sha = output.strip
    raise InputError, "base branch tip unavailable: origin/#{base_ref}" unless status.success? && COMMIT_SHA.match?(sha)

    sha
  end

  def self.select_for_event(env, root)
    all = GROUPS.to_h { |group| [group, true] }
    # Pushes to v2-dev skip macOS; tags, release branches and dispatches run it.
    return all.merge("macos" => false) if env["EVENT_NAME"] == "push" && env["REF"] == "refs/heads/v2-dev"
    return all unless env["EVENT_NAME"] == "pull_request" && env["BASE_REF"] == "v2-dev"
    return all if env["BASE_REPO"].to_s.strip.empty? || env["HEAD_REPO"] != env["BASE_REPO"]

    head = env["HEAD_REF"].to_s
    return all if head.strip.empty? || head.start_with?("release/", "release-") ||
                  %w[release main master v2-dev].include?(head)

    base = base_tip(root, env["BASE_REF"])
    paths = changed_paths_from_git(root, base, env["HEAD_SHA"], env["MERGE_SHA"])
    selection = select_for_paths(paths)
    unless selection["macos"]
      commits = [merge_base(root, base, env["HEAD_SHA"]), env["HEAD_SHA"], env["MERGE_SHA"]]
      selection["macos"] = paths.any? do |path|
        path.end_with?(".cr") && !path.match?(NO_MACOS_PATH) && platform_code?(root, path, commits)
      end
    end
    selection
  rescue InputError, SystemCallError => error
    warn "ci_changes.rb: falling back to all groups (#{error.message})"
    all
  end

  def self.format_github_output(selection)
    unless selection.is_a?(Hash) && selection.keys.sort == GROUPS.sort
      raise InputError, "expected exactly #{GROUPS.join(', ')}"
    end
    lines = GROUPS.map do |group|
      value = selection.fetch(group)
      raise InputError, "#{group} must be true or false" unless [true, false].include?(value)
      "#{group}=#{value}"
    end
    (lines << "complete=true").join("\n")
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    selection = if ARGV == ["github-output"]
                  CiChanges.select_for_event(ENV, File.expand_path("..", __dir__))
                elsif ARGV.shift == "paths"
                  CiChanges.select_for_paths(ARGV)
                else
                  abort "usage: ci_changes.rb github-output | paths PATH [PATH...]"
                end
    puts CiChanges.format_github_output(selection)
  rescue CiChanges::InputError => error
    abort error.message
  end
end
