require "./check_pull_request_gates"
require "./gate_result"
require "./github/pull_request"
require "./github/workflow_run"
require "./github_connection"
require "./recorded_gate_results"
require "./recorded_results_refused"

module Contributing
  # Reads the results a read-only pull request run recorded and returns
  # them only when every field is one this process could have written and
  # they name the pull request and head of the run GitHub reports. Raises
  # `RecordedResultsRefused` otherwise. The artifact comes from a run whose
  # workflow the pull request can change, so each field is checked against
  # an allowlist or against what GitHub itself says about the run.
  class CheckRecordedResultsBelongToRun
    # Five statuses of about 300 bytes each fit with room to spare.
    MAXIMUM_RECORDED_BYTES = 4096

    # The largest zipped artifact the workflow downloads; the download step
    # in contributor-process.yml repeats this number.
    MAXIMUM_ARTIFACT_BYTES = 65_536

    # The pull_request actions the recording workflow runs on.
    LIST_OF_EVENT_ACTIONS = {"opened", "edited", "synchronize", "reopened", "ready_for_review"}

    LIST_OF_STATES = {"pending", "success", "failure"}

    getter pull_request : Github::PullRequest? = nil

    def initialize(@recorded_text : String, @workflow_run : Github::WorkflowRun, @repository : String, @connection : GithubConnection)
    end

    def perform : RecordedGateResults
      refuse "the run's event is #{@workflow_run.event}, not pull_request" unless @workflow_run.event == "pull_request"
      refuse "the recorded results are empty" if @recorded_text.empty?
      if @recorded_text.bytesize > MAXIMUM_RECORDED_BYTES
        refuse "the recorded results are #{@recorded_text.bytesize} bytes; at most #{MAXIMUM_RECORDED_BYTES} are read"
      end
      recorded = parse
      check_fields(recorded)
      check_pull_request_belongs_to_run(recorded.pull_request_number)
      recorded
    end

    private def parse : RecordedGateResults
      RecordedGateResults.from_json(@recorded_text)
    rescue error : JSON::ParseException
      if error.is_a?(JSON::SerializableError) && error.attribute == "pull_request_number"
        refuse "pull_request_number must be an unsigned integer from 1 to 4294967295"
      end
      refuse "the recorded results are not the expected JSON: #{error.message}"
    end

    private def check_fields(recorded : RecordedGateResults) : Nil
      refuse "pull request number #{recorded.pull_request_number} is not positive" unless recorded.pull_request_number > 0
      refuse "the recorded head is not a full commit SHA" unless full_commit_sha?(recorded.head_sha)
      unless recorded.head_sha == @workflow_run.head_sha
        refuse "the recorded head #{recorded.head_sha} is not the run's head #{@workflow_run.head_sha}"
      end
      unless LIST_OF_EVENT_ACTIONS.includes?(recorded.event_action)
        refuse "the recorded event action is not one of #{LIST_OF_EVENT_ACTIONS.join(", ")}"
      end
      list_of_contexts = recorded.statuses.map(&.context)
      unless list_of_contexts.uniq.size == list_of_contexts.size
        refuse "a status is recorded twice"
      end
      recorded.statuses.each { |status| check_status(status) }
    end

    private def check_status(status : RecordedGateResults::RecordedStatus) : Nil
      unless CheckPullRequestGates::LIST_OF_CONTEXTS.includes?(status.context)
        refuse "the recorded status name is not one of the five contributor-process statuses"
      end
      refuse "the state of #{status.context} is not one of #{LIST_OF_STATES.join(", ")}" unless LIST_OF_STATES.includes?(status.state)
      if status.description.size > GateResult::STATUS_DESCRIPTION_LIMIT
        refuse "the description of #{status.context} is #{status.description.size} characters; at most #{GateResult::STATUS_DESCRIPTION_LIMIT} are allowed"
      end
      refuse "the description of #{status.context} holds a control character" if status.description.each_char.any?(&.control?)
    end

    # The run must be the pull request's: GitHub lists it on the run (same
    # repository), or its head branch and repository are the run's (a fork,
    # which GitHub does not list). The head SHA is compared by the caller,
    # because a newer push is not a forgery.
    private def check_pull_request_belongs_to_run(number : UInt32) : Nil
      list_of_linked = @workflow_run.pull_requests
      if !list_of_linked.empty? && list_of_linked.none? { |linked| linked.number == number }
        refuse "pull request ##{number} is not among the pull requests GitHub links to the run"
      end
      pull_request = begin
        @connection.pull_request(number)
      rescue error : GithubRequestFailed
        raise error unless error.not_found?
        refuse "pull request ##{number} does not exist in #{@repository}"
      end
      head_repository = pull_request.head.repo
      run_repository = @workflow_run.head_repository
      unless head_repository && run_repository && head_repository.full_name == run_repository.full_name
        refuse "pull request ##{number}'s head repository is not the run's"
      end
      unless pull_request.head.ref == @workflow_run.head_branch
        refuse "pull request ##{number}'s head branch is not the run's"
      end
      @pull_request = pull_request
    end

    private def full_commit_sha?(text : String) : Bool
      text.size == 40 && text.each_char.all? { |char| char.ascii_number? || ('a'..'f').includes?(char) }
    end

    private def refuse(reason : String) : NoReturn
      raise RecordedResultsRefused.new("Refused the recorded results of run #{@workflow_run.id}: #{reason}.")
    end
  end
end
