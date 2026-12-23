# frozen_string_literal: true

require "minitest/autorun"
require "yaml"

class CiConcurrencyTest < Minitest::Test
  WORKFLOWS = %w[ci version-references contributor-process-self-test coverage].freeze

  # Accept only this small expression grammar. Capture both predicates so the
  # cases exercise the workflow's actual event, numeric threshold and key.
  # CI alone adds one branch push group (decision 0042): pushes to that branch
  # share a group, so a newer push replaces a queued older one.
  GROUP = /\A\$\{\{ github\.workflow \}\}-\$\{\{ (.+) && format\('([^']+)', github\.event\.pull_request\.number\) (?:\|\| github\.event_name == 'push' && github\.ref == '(refs\/heads\/[a-z0-9.-]+)' && '([a-z0-9-]+)' )?\|\| github\.run_id \}\}\z/

  PREDICATE = /\Agithub\.event_name == '([^']+)' && github\.event\.pull_request\.number > (\d+)\z/

  def policy(workflow, event, number, run_id, ref = nil)
    settings = workflow.fetch("concurrency", {})
    expression = settings["group"].to_s
    match = GROUP.match(expression)
    refute_nil match, expression
    cancel = settings.fetch("cancel-in-progress").delete_prefix("${{ ").delete_suffix(" }}")
    key = if matches?(match[1], event, number)
            match[2].sub("{0}", number.to_s)
          elsif match[3] && event == "push" && ref == match[3]
            match[4]
          else
            run_id
          end
    ["#{workflow.fetch('name')}-#{key}", matches?(cancel, event, number)]
  end

  def matches?(predicate, event, number)
    match = PREDICATE.match(predicate)
    refute_nil match, predicate
    event == match[1] && number.to_i > match[2].to_i
  end

  def test_context_paths_require_literal_dots
    predicate = "github.event_name == 'pull_request' && github.event.pull_request.number > 0"
    group = "${{ github.workflow }}-${{ #{predicate} && format('pr-{0}', github.event.pull_request.number) || github.run_id }}"
    assert_match GROUP, group
    assert_match PREDICATE, predicate
    refute_match GROUP, group.sub("pull_request.number)", "pull_request_number)")
    refute_match PREDICATE, predicate.sub("pull_request.number", "pull_request_number")
    refute_match GROUP, group.sub("github.run_id", "github_run_id")
    refute_match PREDICATE, predicate.sub("github.event_name", "github_event_name")
  end

  def test_only_updates_to_the_same_numbered_pull_request_share_a_group
    names = WORKFLOWS.map do |file|
      workflow = YAML.safe_load(File.read(File.join(__dir__, "../.github/workflows/#{file}.yml")), aliases: true)
      name = workflow.fetch("name")
      [101, 102, 103].each do |run_id|
        [1, 2].each do |number|
          assert_equal ["#{name}-pr-#{number}", true], policy(workflow, "pull_request", number, run_id)
        end
        [0, nil].each do |number|
          assert_equal ["#{name}-#{run_id}", false], policy(workflow, "pull_request", number, run_id)
        end
        ["push", "workflow_dispatch", "release", nil].each do |event|
          assert_equal ["#{name}-#{run_id}", false], policy(workflow, event, 1, run_id)
          # Tags, release branches and other branches never share a group.
          %w[refs/tags/v2.0.0 refs/heads/release/v2 refs/heads/v2-dev-x refs/heads/master].each do |ref|
            assert_equal ["#{name}-#{run_id}", false], policy(workflow, event, 1, run_id, ref)
          end
        end
        # Pushes to v2-dev share one CI group and are never canceled while
        # running; GitHub keeps only the newest queued push.
        expected = file == "ci" ? "#{name}-push-v2-dev" : "#{name}-#{run_id}"
        assert_equal [expected, false], policy(workflow, "push", nil, run_id, "refs/heads/v2-dev")
        %w[workflow_dispatch pull_request].each do |event|
          refute_equal "#{name}-push-v2-dev", policy(workflow, event, nil, run_id, "refs/heads/v2-dev").first
        end
      end
      name.downcase
    end
    assert_equal names.uniq, names
  end
end
