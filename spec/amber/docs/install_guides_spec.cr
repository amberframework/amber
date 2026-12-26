require "../../spec_helper"

private INSTALL_GUIDES_REPO_ROOT = File.expand_path("../../..", __DIR__)
private INSTALL_GUIDES           = {"docs/beta-installation.md", "docs/getting-started.md", "docs/migration-guide.md"}

# A companion shard's name followed by one of its versions, such as
# `Grant 0.32.5` or `version: "0.44.3"`. The release tooling rewrites Amber's
# version only (scripts/version_references.yml), so these would go stale.
private INSTALL_GUIDES_COMPANION_VERSION = /\b(?:Grant|asset_pipeline|Mica|crystal-mysql)[\s\]]+v?\d+\.\d+\.\d+|version: "\d+\.\d+\.\d+"/i

# Links to the steps one release introduced, which stay as that release wrote them.
private INSTALL_GUIDES_PAST_STEPS = {
  "RELEASE_NOTES_V2_BETA23.md#mysql-apps",
  "RELEASE_NOTES_V2_BETA25.md#apps-with-grant",
}

describe "installation, getting started and migration guides" do
  it "name no version of a companion shard" do
    INSTALL_GUIDES.each do |path|
      guide = File.read(File.join(INSTALL_GUIDES_REPO_ROOT, path))

      guide.scan(INSTALL_GUIDES_COMPANION_VERSION).map { |match| "#{path}: #{match[0]}" }.should be_empty
    end
  end

  it "link one release's notes only for the steps that release introduced" do
    INSTALL_GUIDES.each do |path|
      guide = File.read(File.join(INSTALL_GUIDES_REPO_ROOT, path))
      list_of_links = guide.scan(/RELEASE_NOTES_V2_BETA\d+\.md(?:#[\w-]+)?/).map(&.[0])

      list_of_links.reject { |link| INSTALL_GUIDES_PAST_STEPS.includes?(link) }.should be_empty
    end
  end

  # The guides send readers to this section of the newest release's notes.
  it "find the companion section in the current release's notes" do
    number = Amber::VERSION.match!(/-beta\.(\d+)\z/)[1]
    notes = File.read(File.join(INSTALL_GUIDES_REPO_ROOT, "RELEASE_NOTES_V2_BETA#{number}.md"))

    notes.lines.should contain("### Apps with Grant or asset_pipeline")
  end
end
