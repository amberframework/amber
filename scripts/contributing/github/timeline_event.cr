require "json"
require "./timeline_source"
require "./user"

module Contributing
  module Github
    # One entry of an issue's timeline. Which fields are present depends on
    # the event: `commented` has `user` and `body`, `assigned` has
    # `assignee`, `cross-referenced` has `source`.
    struct TimelineEvent
      include JSON::Serializable

      getter event : String = ""
      getter created_at : Time? = nil
      getter user : User? = nil
      getter assignee : User? = nil
      getter body : String? = nil
      getter source : TimelineSource? = nil

      def initialize(
        @event : String,
        @created_at : Time? = nil,
        @user : User? = nil,
        @assignee : User? = nil,
        @body : String? = nil,
        @source : TimelineSource? = nil,
      )
      end

      # Returns true for a comment written by *login*.
      def comment_by?(login : String) : Bool
        event == "commented" && user.try(&.login) == login
      end

      # Returns true for the event that assigned *login*.
      def assignment_of?(login : String) : Bool
        event == "assigned" && assignee.try(&.login) == login
      end

      # Returns the pull request that mentioned this issue, when this event
      # is such a mention.
      def mentioning_pull_request? : Issue?
        return nil unless event == "cross-referenced"
        mentioning_issue = source.try(&.issue)
        return nil unless mentioning_issue
        mentioning_issue.thread_of_a_pull_request? ? mentioning_issue : nil
      end
    end
  end
end
