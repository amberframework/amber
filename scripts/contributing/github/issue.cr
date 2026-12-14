require "json"
require "../check_error"
require "./label"
require "./pull_request_link"
require "./user"

module Contributing
  module Github
    # An issue, or a pull request read through the issues API, with the
    # fields the contributor process reads.
    struct Issue
      include JSON::Serializable

      getter number : UInt32
      getter title : String = ""
      getter state : String = "open"
      getter body : String? = nil
      getter user : User = User::DELETED_ACCOUNT
      getter author_association : String = "NONE"
      getter created_at : Time
      getter updated_at : Time

      @[JSON::Field(key: "assignees")]
      @list_of_assignees : Array(User)? = nil

      # Some webhook events only identify the thread. They can supply a
      # number, but a missing list cannot establish that nobody holds it.
      def list_of_assignees : Array(User)
        @list_of_assignees || raise CheckError.new("GitHub omitted the assignees for ##{number}.")
      end

      @[JSON::Field(key: "labels")]
      getter list_of_labels : Array(Label) = [] of Label

      @[JSON::Field(key: "pull_request")]
      getter pull_request_link : PullRequestLink? = nil

      def initialize(
        @number : UInt32,
        @user : User,
        @created_at : Time,
        @updated_at : Time,
        @title : String = "",
        @state : String = "open",
        @body : String? = nil,
        @author_association : String = "NONE",
        @list_of_assignees : Array(User) = [] of User,
        @list_of_labels : Array(Label) = [] of Label,
        @pull_request_link : PullRequestLink? = nil,
      )
      end

      # Returns true when this thread is a pull request, not an issue.
      def thread_of_a_pull_request? : Bool
        !pull_request_link.nil?
      end

      # Returns true while the issue is open.
      def open? : Bool
        state == "open"
      end

      # Returns true when the issue carries the label named *label_name*.
      def has_label?(label_name : String) : Bool
        list_of_labels.any? { |label| label.name.downcase(:ascii) == label_name.downcase(:ascii) }
      end

      # Returns true when *login* is one of the issue's assignees.
      def assigned_to?(login : String) : Bool
        list_of_assignee_logins.includes?(login)
      end

      # Returns the logins of every assignee, in GitHub's order.
      def list_of_assignee_logins : Array(String)
        list_of_assignees.map(&.login)
      end
    end
  end
end
