require "json"

module Contributing
  module Github
    # The head or base of a pull request: a branch name and the commit it
    # points at.
    struct CommitRef
      include JSON::Serializable

      getter ref : String
      getter sha : String

      def initialize(@ref : String, @sha : String)
      end
    end
  end
end
