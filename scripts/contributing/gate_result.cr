require "./gate_state"

module Contributing
  # The outcome of one pull request check: the commit status it sets
  # (*context*, *state*, a one-line *summary*) and the full instructions
  # (*list_of_details*) printed in the run's summary.
  record GateResult,
    context : String,
    state : GateState,
    summary : String,
    list_of_details : Array(String) = [] of String do
    # GitHub keeps at most 140 characters of a commit status description.
    STATUS_DESCRIPTION_LIMIT = 140

    # Returns true when the check passed.
    def passed? : Bool
      state.success?
    end

    # Returns the summary cut to fit a commit status description.
    def status_description : String
      return summary if summary.size <= STATUS_DESCRIPTION_LIMIT
      summary[0, STATUS_DESCRIPTION_LIMIT - 3] + "..."
    end
  end
end
