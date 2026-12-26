require "file_utils"
require "yaml"
require "../spec_helper"

# Minecart copies a dependency's assistant files into every application that
# installs it: each folder under `.claude/skills/`, each `.md` file under
# `.claude/agents/` and `.claude/commands/`, the root `CLAUDE.md` and
# `AGENTS.md`. It skips any path that starts with an entry of `ai_docs.exclude`
# in the dependency's shard.yml (`AIDocs#excluded?` in Minecart's
# src/ai_docs.cr). These specs hold amber's shard.yml to that list, so the
# contributor files stay in this repository and applications receive the
# same set of files as before the contributor files were added.
module AiDocsDistributionSpec
  SHARD_MANIFEST_PATH = File.expand_path("../../shard.yml", __DIR__)
  SKILLS_PATH         = File.expand_path("../../.claude/skills", __DIR__)
  CLAUDE_PATH         = File.expand_path("../../.claude", __DIR__)

  CONTRIBUTOR_ONLY_PATHS = [
    ".claude/skills/file-issue",
    ".claude/skills/take-work",
    ".claude/skills/prepare-pull-request",
    ".claude/skills/pre-review",
    ".claude/skills/code-review",
    ".claude/skills/re-review",
    "AGENTS.md",
  ]

  APPLICATION_PATHS = [
    ".claude/skills/guides",
    "CLAUDE.md",
  ]

  # The `ai_docs` section of shard.yml, as Minecart reads it.
  struct AiDocsLists
    include YAML::Serializable

    @[YAML::Field(key: "include")]
    getter list_of_included_paths : Array(String) = [] of String

    @[YAML::Field(key: "exclude")]
    getter list_of_excluded_prefixes : Array(String) = [] of String

    # Returns true when Minecart leaves *path* out of an application, using
    # Minecart's own rule: the path starts with an exclude entry.
    def keeps_out_of_applications?(path : String) : Bool
      list_of_excluded_prefixes.any? { |prefix| path.starts_with?(prefix.rstrip('/')) }
    end
  end

  # The part of shard.yml this spec reads; Minecart and Shards read the rest.
  struct ShardManifestAiDocs
    include YAML::Serializable

    getter ai_docs : AiDocsLists
  end

  # Reads the `ai_docs` lists from amber's shard.yml.
  def self.read_ai_docs_lists : AiDocsLists
    ShardManifestAiDocs.from_yaml(File.read(SHARD_MANIFEST_PATH)).ai_docs
  end

  # Returns true for a skill folder that `shards-alpha install` or Minecart
  # added from a dependency. Both name it `<shard>--<skill>`, such as
  # `mica--docs`.
  def self.installed_from_a_dependency?(folder_name : String) : Bool
    folder_name.matches?(/\A[^-].*--.+\z/)
  end

  # Returns the repository's own skill folders under *skills_path*, as
  # repository paths. Skills installed from a dependency are left out.
  def self.list_of_skill_folder_paths(skills_path : String = SKILLS_PATH) : Array(String)
    Dir.children(skills_path)
      .select { |entry_name| File.directory?(File.join(skills_path, entry_name)) }
      .reject { |folder_name| installed_from_a_dependency?(folder_name) }
      .map { |folder_name| ".claude/skills/#{folder_name}" }
      .sort
  end

  # Returns the agent and command files under `.claude/agents/` and
  # `.claude/commands/`, as repository paths; Minecart copies each `.md` file
  # there into applications. Returns an empty list when neither folder exists.
  def self.list_of_agent_and_command_paths : Array(String)
    {"agents", "commands"}.flat_map do |folder_name|
      folder_path = File.join(CLAUDE_PATH, folder_name)
      next [] of String unless Dir.exists?(folder_path)

      Dir.children(folder_path)
        .select(&.ends_with?(".md"))
        .map { |file_name| ".claude/#{folder_name}/#{file_name}" }
    end.sort
  end
end

describe "shard.yml ai_docs" do
  it "lists every guide in docs/guides, and no other file, under include" do
    guides_path = File.join(File.dirname(AiDocsDistributionSpec::SHARD_MANIFEST_PATH), "docs/guides")
    list_of_guide_paths = Dir.children(guides_path).select(&.ends_with?(".md")).map { |file_name| "docs/guides/#{file_name}" }

    AiDocsDistributionSpec.read_ai_docs_lists.list_of_included_paths.sort.should eq list_of_guide_paths.sort
  end

  it "keeps each contributor skill and AGENTS.md out of applications" do
    ai_docs_lists = AiDocsDistributionSpec.read_ai_docs_lists

    AiDocsDistributionSpec::CONTRIBUTOR_ONLY_PATHS.each do |path|
      ai_docs_lists.keeps_out_of_applications?(path).should be_true
    end
  end

  it "still ships the guides skill and CLAUDE.md to applications" do
    ai_docs_lists = AiDocsDistributionSpec.read_ai_docs_lists

    AiDocsDistributionSpec::APPLICATION_PATHS.each do |path|
      ai_docs_lists.keeps_out_of_applications?(path).should be_false
    end
  end

  it "names every skill folder in the repository as contributor-only or shipped" do
    known_paths = AiDocsDistributionSpec::CONTRIBUTOR_ONLY_PATHS + AiDocsDistributionSpec::APPLICATION_PATHS

    (AiDocsDistributionSpec.list_of_skill_folder_paths - known_paths).should eq [] of String
  end

  it "skips skills installed from a dependency and keeps the repository's own" do
    skills_path = File.tempname("amber-skills")
    begin
      {"mica--docs", "guides", "take-work"}.each do |folder_name|
        Dir.mkdir_p(File.join(skills_path, folder_name))
      end

      AiDocsDistributionSpec.list_of_skill_folder_paths(skills_path)
        .should eq [".claude/skills/guides", ".claude/skills/take-work"]
    ensure
      FileUtils.rm_rf(skills_path)
    end
  end

  it "keeps out of applications every agent and command file not named as shipped" do
    ai_docs_lists = AiDocsDistributionSpec.read_ai_docs_lists

    unclassified_paths = AiDocsDistributionSpec.list_of_agent_and_command_paths.reject do |path|
      ai_docs_lists.keeps_out_of_applications?(path) || AiDocsDistributionSpec::APPLICATION_PATHS.includes?(path)
    end

    unclassified_paths.should eq [] of String
  end
end
