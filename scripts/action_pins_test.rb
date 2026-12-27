# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "action_pins"

class ActionPinsTest < Minitest::Test
  PIN = "a" * 40
  REF = "actions/cache/restore@#{PIN}"
  TAG = "v6.1.0"

  def in_workflow(text, lookup = ->(*) { PIN })
    Dir.mktmpdir do |root|
      file = File.join(root, "ci.yml")
      File.write(file, text)
      ActionPins.check([file], lookup).map { |error| error.sub(file, "ci.yml") }
    end
  end

  def test_references
    calls = []
    source = <<~YAML
      steps:
        - uses: "#{REF}" # #{TAG}
        - uses: actions/cache/save@#{PIN} # #{TAG}
        - uses: ./local
        - run: |
            uses: actions/ignored@main
    YAML
    assert_empty in_workflow(source, ->(*args) { calls << args; PIN })
    assert_equal [["https://github.com/actions/cache.git", TAG]], calls
    [39, 41].map { |size| "a" * size }.concat(["A" * 40, TAG, ""]).each do |value|
      assert_equal ["ci.yml:2: x/y@#{value} expected full SHA"], in_workflow("steps:\n- uses: x/y@#{value} # #{TAG}")
    end
    assert_equal ["ci.yml:1: x/y expected full SHA"], in_workflow("uses: x/y")
    ["", "v6", "v6.1", "6.1.0", "v6.1.0.0", "v6.1.0x"].each do |label|
      assert_equal ["ci.yml:1: #{REF} expected version # vX.Y.Z"], in_workflow("uses: #{REF} # #{label}")
    end
    assert_equal ["ci.yml:1: #{REF} expected version # vX.Y.Z"], in_workflow("uses: #{REF}")
  end

  def test_mismatch
    other = "b" + PIN[1..-1]
    actual = in_workflow("steps:\n  - uses: #{REF} # #{TAG}\n", ->(*) { other })
    assert_equal ["ci.yml:2: #{REF} # #{TAG} resolves to #{other}"], actual, "one changed digit fails"
    assert_equal ["ci.yml:1: #{REF} # #{TAG} lookup failed"], in_workflow("uses: #{REF} # #{TAG}", ->(*) { nil })
  end

  def test_missing_or_invalid_workflow
    assert_equal ["no external action pins"], ActionPins.check([])
    assert_equal ["no external action pins"], in_workflow("steps: []")
    assert_equal ["ci.yml: cannot read workflow (Psych::SyntaxError)"], in_workflow("steps: [")
    assert_equal ["missing.yml: cannot read workflow (Errno::ENOENT)"], ActionPins.check(["missing.yml"])
  end

  def test_tag_resolution
    Dir.mktmpdir do |repo|
      git = lambda do |*args|
        result, status = Open3.capture2e("git", "-C", repo, "-c", "user.name=AgentC",
                                        "-c", "user.email=agent_c@agentc.consulting", *args)
        assert status.success?, result
        result.strip
      end
      git.call("init", "-q")
      git.call("commit", "--allow-empty", "-qm", "fixture")
      git.call("tag", "v1.0.0")
      git.call("tag", "-a", "v1.0.1", "-m", "annotated")
      commit = git.call("rev-parse", "HEAD")
      assert_equal commit, ActionPins.resolve(repo, "v1.0.0")
      assert_equal commit, ActionPins.resolve(repo, "v1.0.1")
      assert_nil ActionPins.resolve(repo, "v1.0.2")
      assert_nil ActionPins.resolve(File.join(repo, "absent"), "v1.0.0")
      direct = "#{commit}\trefs/tags/v1.0.0\n"
      status = Struct.new(:success?).new(true)
      Open3.stub(:capture3, [direct * 2, "", status]) { assert_nil ActionPins.resolve(repo, "v1.0.0") }
      Open3.stub(:capture3, [direct + "invalid\n", "", status]) { assert_nil ActionPins.resolve(repo, "v1.0.0") }
    end
  end
end
