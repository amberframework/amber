require "json"
require "./comment"
require "./issue"
require "./pull_request"
require "./workflow_run"

module Contributing
  module Github
    # The webhook payload a workflow run reads from `GITHUB_EVENT_PATH`.
    # Only the parts the contributor process reads are kept; each is absent
    # for events that do not carry it (a schedule carries none).
    struct Event
      include JSON::Serializable

      getter action : String = ""
      getter issue : Issue? = nil
      getter comment : Comment? = nil
      getter pull_request : PullRequest? = nil
      getter workflow_run : WorkflowRun? = nil

      def initialize(
        @action : String = "",
        @issue : Issue? = nil,
        @comment : Comment? = nil,
        @pull_request : PullRequest? = nil,
        @workflow_run : WorkflowRun? = nil,
      )
      end
    end
  end
end
