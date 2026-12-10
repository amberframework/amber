require "./check_pull_request_gates"
require "./check_recorded_results_belong_to_run"
require "./greet_first_time_pull_request"
require "./github/workflow_run"
require "./github_connection"

module Contributing
  # The privileged half of the two-step pattern. A read-only `pull_request`
  # run judged a pull request and recorded its results; this runs from
  # v2-dev on that run's `workflow_run` event, checks the record belongs to
  # the run, then judges the pull request again with v2-dev's own code and
  # sets those statuses. The record decides which pull request is judged and
  # whether it was just opened; the statuses set are never copied from it,
  # because the pull request can change the workflow that wrote it.
  # A first-time contributor's newly opened pull request is greeted.
  class SetStatusesFromRecordedRun
    def initialize(
      @recorded_text : String?,
      @workflow_run : Github::WorkflowRun,
      @repository : String,
      @connection : GithubConnection,
      @build_gates : Proc(Int32, Github::PullRequest, CheckPullRequestGates),
      @output : IO,
    )
    end

    def perform : Nil
      recorded_text = @recorded_text
      unless recorded_text
        @output.puts "Run #{@workflow_run.id} recorded no results; nothing to set."
        return
      end
      check = CheckRecordedResultsBelongToRun.new(recorded_text, @workflow_run, @repository, @connection)
      recorded = check.perform
      pull_request = check.pull_request
      raise RecordedResultsRefused.new("Run #{@workflow_run.id}: the pull request was not read.") unless pull_request
      unless pull_request.head.sha == @workflow_run.head_sha
        @output.puts "##{pull_request.number} moved on to #{pull_request.head.sha} after run #{@workflow_run.id} judged #{@workflow_run.head_sha}; the newer push's run sets the statuses."
        return
      end
      gates = @build_gates.call(pull_request.number, pull_request)
      gates.perform
      report_disagreements(recorded, gates.list_of_results)
      GreetFirstTimePullRequest.new(pull_request.number, @repository, @connection, @output).perform if recorded.event_action == "opened"
    end

    # Names each status the pull request run recorded differently from
    # v2-dev's judgment. A difference is expected when the pull request
    # changes the program or something changed between the runs.
    private def report_disagreements(recorded : RecordedGateResults, list_of_results : Array(GateResult)) : Nil
      list_of_results.each do |result|
        recorded_status = recorded.statuses.find { |status| status.context == result.context }
        next if recorded_status && recorded_status.state == result.state.to_api_state
        recorded_state = recorded_status ? recorded_status.state : "nothing"
        @output.puts "Note: the pull request run recorded #{recorded_state} for #{result.context}; v2-dev's code set #{result.state.to_api_state}."
      end
    end
  end
end
