require "json"
require "./user"

module Contributing
  module Github
    # A comment on an issue or on a pull request's conversation.
    struct Comment
      include JSON::Serializable

      getter id : Int64
      getter body : String = ""
      getter user : User = User::DELETED_ACCOUNT
      getter author_association : String = "NONE"
      getter created_at : Time

      def initialize(@id : Int64, @user : User, @created_at : Time, @body : String = "", @author_association : String = "NONE")
      end
    end
  end
end
