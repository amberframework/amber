require "json"

module Contributing
  module Github
    # A GitHub account, as the REST API returns it inside issues, comments
    # and reviews.
    struct User
      include JSON::Serializable

      # The login of the workflow's own token, which posts every reply.
      ACTIONS_BOT_LOGIN = "github-actions[bot]"

      # Stands in for the null GitHub sends when an account was deleted. No
      # login holds a space, so it never matches a real account.
      DELETED_ACCOUNT = new("deleted account")

      getter login : String
      getter type : String = "User"

      def initialize(@login : String, @type : String = "User")
      end

      # Returns true for an app or bot account. The contributor process never
      # acts on a command a bot wrote.
      def bot? : Bool
        type == "Bot"
      end

      # Returns true for the account this repository's workflows post as.
      def actions_bot? : Bool
        bot? && login == ACTIONS_BOT_LOGIN
      end
    end
  end
end
