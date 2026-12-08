require "json"
require "./user"

module Contributing
  module Github
    # A comment on an issue or on a pull request's conversation.
    struct Comment
      include JSON::Serializable

      getter id : Int64
      getter body : String = ""
      getter user : User
      getter author_association : String = "NONE"
      getter created_at : Time

      def initialize(@id : Int64, @user : User, @created_at : Time, @body : String = "", @author_association : String = "NONE")
      end

      # Returns true when the comment's author is an owner, member or
      # collaborator of the repository.
      def from_a_maintainer? : Bool
        {"OWNER", "MEMBER", "COLLABORATOR"}.includes?(author_association)
      end
    end
  end
end
