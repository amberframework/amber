# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

# Runs the real guide check on a copy of the real guides with one line changed
# at a time. The compiler step is replaced by a program that always succeeds.
class CheckBetaContractTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FILES = %w[
    shard.yml src/amber/version.cr README.md RELEASE_NOTES_V2_BETA8.md docs/README.md docs/getting-started.md
    docs/beta-installation.md docs/migration-guide.md scripts/check_beta_contract.sh scripts/ordered_lines.sh
    scripts/ordered_lines_test.sh
  ].freeze
  INSTALL = "docs/release-candidate-1/install.md"
  FIRST_APP = "docs/release-candidate-1/first-app.md"
  MAC = 'shasum -a 256 -c "${asset}.sha256"'
  LINUX = 'sha256sum -c "${asset}.sha256"'
  ASSET = 'asset="amber_cli-${platform}.tar.gz"'
  VERSION = File.read(File.join(ROOT, INSTALL))[/^version=v.*$/]

  # Returns whether the check passed, and what it printed, after `change` got
  # the text of `path`.
  def check(path = nil)
    Dir.mktmpdir do |copy|
      (FILES + Dir.glob("docs/release-candidate-1/*.md", base: ROOT)).each do |file|
        FileUtils.mkdir_p(File.dirname(File.join(copy, file)))
        FileUtils.cp(File.join(ROOT, file), File.join(copy, file))
      end
      if path
        before = File.read(File.join(copy, path))
        after = yield before
        refute_equal before, after, "the change to #{path} found nothing"
        File.write(File.join(copy, path), after)
      end
      output, status = Open3.capture2e({"CRYSTAL" => "true"}, "bash", "scripts/check_beta_contract.sh", chdir: copy)
      [status.success?, output]
    end
  end

  def assert_refused(message, path)
    passed, output = check(path) { |text| yield text }
    refute passed, "accepted: #{message}"
    assert_includes output, message
  end

  def missing(line)
    "#{INSTALL} does not have the required lines as one unbroken, ordered run; expected next: #{line}\n"
  end

  def test_the_guides_as_they_are
    passed, output = check
    assert passed, output
    assert_includes output, "Amber framework beta contract checks passed"
  end

  [[:mac, MAC], [:linux, LINUX]].each do |name, command|
    define_method("test_#{name}_checksum_command_must_run") do
      assert_refused(missing(command), INSTALL) { |text| text.sub("\n#{command}\n", "\n# #{command}\n") }
      assert_refused(missing(command), INSTALL) { |text| text.sub("\n#{command}\n", "\n") }
      assert_refused(missing(command), INSTALL) { |text| text.sub("\n#{command}\n", "\necho #{command}\n") }
      assert_refused(missing("```"), INSTALL) { |text| text.sub("\n#{command}\n", "\n#{command}\ntrue\n") }
    end
  end

  def test_the_two_checksum_commands_keep_their_platforms
    assert_refused(missing(MAC), INSTALL) do |text|
      text.sub(MAC, "@").sub(LINUX, MAC).sub("@", LINUX)
    end
  end

  def test_the_archive_commands_name_one_release
    none = "#{INSTALL} has no single CLI release in its archive commands"
    assert_refused(none, INSTALL) { |text| text.sub("#{VERSION}\n", "") }
    assert_refused(none, INSTALL) { |text| text.sub("#{VERSION}\n", "#{VERSION}\n#{VERSION}\n") }
    assert_refused("#{INSTALL} does not contain: Amber CLI **1.0.0**", INSTALL) { |text| text.sub(VERSION, "version=v1.0.0") }
    assert_refused("#{FIRST_APP} does not contain: With CLI ", FIRST_APP) { |text| text.sub("With CLI ", "With the CLI ") }
  end

  def test_the_version_stands_right_before_the_downloads
    assert_refused(missing(ASSET), INSTALL) { |text| text.sub("#{VERSION}\n", "#{VERSION}\necho\n") }
    assert_refused(missing(ASSET), INSTALL) do |text|
      text.sub("#{VERSION}\n", "").sub("\n#{MAC}\n", "\n#{MAC}\n```\n\n```bash\n#{VERSION}\n")
    end
  end

  def test_homebrew_trusts_the_formulae_before_it_installs
    trust = "brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli"
    install = "brew install amberframework/amber_cli/amber_cli"
    assert_refused(missing(trust), INSTALL) { |text| text.sub("#{trust}\n#{install}\n", "#{install}\n#{trust}\n") }
  end

  def test_every_entry_page_links_to_the_two_guides
    {"README.md" => "docs/", "docs/README.md" => "", "docs/getting-started.md" => "", "docs/beta-installation.md" => "",
     "docs/migration-guide.md" => ""}.each do |page, folder|
      %w[install first-app].each do |guide|
        link = "](#{folder}release-candidate-1/#{guide}.md)"
        assert_refused("#{page} does not contain: #{link}", page) { |text| text.gsub(link, "](elsewhere.md)") }
      end
    end
  end

  # Entry pages lead to the guides. Only the guides name the repositories of
  # Grant and Gemma.
  def test_repository_names
    stale = "Amber beta docs contain a stale install or dependency instruction"
    %w[amber grant gemma].each do |library|
      assert_refused(stale, "docs/README.md") { |text| "#{text}\ncrimson-knight/#{library}\n" }
    end
    %w[grant gemma].each do |library|
      passed, output = check(FIRST_APP) { |text| "#{text}\ncrimson-knight/#{library}\n" }
      assert passed, output
    end
    ["crimson-knight/amber", "amberframework/amber-cli", "brew install amber-cli", "brew install amber_cli", "branch: v2-dev",
     "docs.amberframework.org/amber"].each do |stale_text|
      assert_refused("The release candidate's guides contain a stale install or dependency instruction", FIRST_APP) do |text|
        "#{text}\n#{stale_text}\n"
      end
    end
  end
end
