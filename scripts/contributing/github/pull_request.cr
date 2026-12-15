require "json"
require "./commit_ref"
require "./user"

module Contributing
  module Github
    # A pull request, with the fields the contributor process reads.
    struct PullRequest
      include JSON::Serializable

      # The author associations GitHub gives someone with no merged change
      # in this repository yet.
      LIST_OF_FIRST_TIME_ASSOCIATIONS = {"FIRST_TIME_CONTRIBUTOR", "FIRST_TIMER", "NONE"}

      getter number : UInt32
      getter title : String = ""
      getter body : String? = nil
      getter state : String = "open"
      getter draft : Bool = false
      getter user : User = User::DELETED_ACCOUNT
      getter head : CommitRef
      getter base : CommitRef
      getter author_association : String = "NONE"

      def initialize(
        @number : UInt32,
        @user : User,
        @head : CommitRef,
        @base : CommitRef,
        @title : String = "",
        @body : String? = nil,
        @state : String = "open",
        @draft : Bool = false,
        @author_association : String = "NONE",
      )
      end

      # Returns true when the author has no merged change in this repository.
      def from_a_first_time_contributor? : Bool
        LIST_OF_FIRST_TIME_ASSOCIATIONS.includes?(author_association)
      end

      # Returns the description, or an empty string when there is none.
      def description : String
        body || ""
      end
    end
  end
end
