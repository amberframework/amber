require "json"

module Contributing
  module Github
    # The answer of `GET /collaborators/{login}/permission`.
    struct CollaboratorPermission
      include JSON::Serializable

      # The permission levels that make someone a maintainer for review.
      LIST_OF_MAINTAINER_PERMISSIONS = {"admin", "maintain", "write"}

      getter permission : String = "none"

      def initialize(@permission : String = "none")
      end

      # Returns true for write access or more.
      def maintainer? : Bool
        LIST_OF_MAINTAINER_PERMISSIONS.includes?(permission)
      end
    end
  end
end
