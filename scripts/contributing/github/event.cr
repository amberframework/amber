require "../commands_in_comment"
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

      # An edited webhook includes the previous body. GitHub also sends
      # changes to unrelated fields, in which case body is absent.
      struct Changes
        include JSON::Serializable

        struct Body
          include JSON::Serializable

          @[JSON::Field(key: "from")]
          getter previous_text : String? = nil
        end

        getter body : Body? = nil
      end

      getter changes : Changes? = nil
      getter action : String = ""
      getter issue : Issue? = nil
      getter comment : Comment? = nil
      getter pull_request : PullRequest? = nil
      getter workflow_run : WorkflowRun? = nil

      # Rejudge withdrawn approvals and author reports from the current
      # comment list. Ordinary quoted examples still leave statuses alone.
      def requests_status_check? : Bool
        current = comment
        return false unless current
        commands = CommandsInComment.new(current.body)
        return commands.holds_review_evidence? if action == "deleted"
        return true if commands.requests_status_check?
        return false unless action == "edited"
        edit = changes
        return false unless edit
        body_change = edit.body
        return false unless body_change
        previous = body_change.previous_text
        return false unless previous
        CommandsInComment.new(previous).holds_review_evidence?
      end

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
