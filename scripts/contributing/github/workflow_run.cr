require "json"
require "./commit_ref"
require "./repository"

module Contributing
  module Github
    # The finished run a `workflow_run` event reports, with the fields the
    # contributor process checks a recorded result against. GitHub writes
    # every field here; none of them comes from the run's own output.
    struct WorkflowRun
      include JSON::Serializable

      # One pull request GitHub links to the run. The list is empty for a
      # pull request from a fork.
      struct LinkedPullRequest
        include JSON::Serializable

        getter number : UInt32
        getter head : CommitRef

        def initialize(@number : UInt32, @head : CommitRef)
        end
      end

      getter id : Int64
      getter event : String
      getter path : String = ""
      getter conclusion : String? = nil
      getter head_sha : String
      getter head_branch : String? = nil
      getter head_repository : Repository? = nil
      getter pull_requests : Array(LinkedPullRequest) = [] of LinkedPullRequest

      def initialize(
        @id : Int64,
        @event : String,
        @head_sha : String,
        @path : String = "",
        @conclusion : String? = nil,
        @head_branch : String? = nil,
        @head_repository : Repository? = nil,
        @pull_requests : Array(LinkedPullRequest) = [] of LinkedPullRequest,
      )
      end
    end
  end
end
