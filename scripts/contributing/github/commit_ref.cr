require "json"
require "./repository"

module Contributing
  module Github
    # The head or base of a pull request: a branch name, the commit it
    # points at, and the repository that holds the branch (nil when that
    # repository was deleted).
    struct CommitRef
      include JSON::Serializable

      getter ref : String
      getter sha : String
      getter repo : Repository? = nil

      def initialize(@ref : String, @sha : String, @repo : Repository? = nil)
      end
    end
  end
end
