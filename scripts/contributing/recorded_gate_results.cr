require "json"
require "./gate_result"

module Contributing
  # The file the read-only pull request run uploads as an artifact: which
  # pull request and head it judged, the event that started it, and the
  # status each check would set. The privileged run reads it as untrusted
  # data (a pull request can change the workflow that wrote it), so the
  # reader refuses any key it does not know.
  struct RecordedGateResults
    include JSON::Serializable
    include JSON::Serializable::Strict

    # The artifact name and the file inside it, shared by both workflows.
    ARTIFACT_NAME = "contributor-process-results"
    FILE_NAME     = "results.json"

    # One commit status as the pull request run judged it.
    struct RecordedStatus
      include JSON::Serializable
      include JSON::Serializable::Strict

      getter context : String
      getter state : String
      getter description : String

      def initialize(@context : String, @state : String, @description : String)
      end
    end

    getter pull_request_number : UInt32
    getter head_sha : String
    getter event_action : String
    getter statuses : Array(RecordedStatus)

    def initialize(@pull_request_number : UInt32, @head_sha : String, @event_action : String, @statuses : Array(RecordedStatus))
    end

    # Returns the record of *list_of_results* for pull request
    # *pull_request_number* at *head_sha*, started by *event_action*.
    def self.from_results(pull_request_number : UInt32, head_sha : String, event_action : String, list_of_results : Array(GateResult)) : RecordedGateResults
      list_of_statuses = list_of_results.map do |result|
        RecordedStatus.new(result.context, result.state.to_api_state, result.status_description)
      end
      new(pull_request_number, head_sha, event_action, list_of_statuses)
    end
  end
end
