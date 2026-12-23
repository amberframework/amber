require "json"
require "./user"

module Contributing
  module Github
    # A pull request review, with the commit it was left on.
    struct Review
      include JSON::Serializable

      getter user : User? = nil
      getter state : String
      getter commit_id : String? = nil

      def initialize(@state : String, @user : User? = nil, @commit_id : String? = nil)
      end

      # Returns true for an approval.
      def approval? : Bool
        state == "APPROVED"
      end

      # Returns true for a review that replaces its author's earlier verdict
      # (an approval, a request for changes, or a dismissal); a plain comment
      # leaves the earlier verdict standing.
      def verdict? : Bool
        {"APPROVED", "CHANGES_REQUESTED", "DISMISSED"}.includes?(state)
      end
    end
  end
end
