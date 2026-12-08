module Contributing
  # The commit status a pull request gate sets.
  enum GateState
    Pending
    Success
    Failure

    # Returns the state as the commit statuses API spells it.
    def to_api_state : String
      to_s.downcase
    end
  end
end
