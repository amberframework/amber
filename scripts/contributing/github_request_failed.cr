require "./check_error"

module Contributing
  # Raised when the GitHub API answers a request with an error status.
  class GithubRequestFailed < CheckError
    getter status_code : Int32

    def initialize(@status_code : Int32, message : String)
      super(message)
    end

    # Returns true when GitHub answered 404: the thing asked for does not
    # exist, or this token may not see it.
    def not_found? : Bool
      status_code == 404
    end

    # Returns true when GitHub answered that the repository has no such
    # issue: moved to another repository (301), not found (404) or deleted (410).
    def issue_moved_or_missing? : Bool
      status_code.in?(301, 404, 410)
    end
  end
end
