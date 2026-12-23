require "./check_error"

module Contributing
  # Raised when a recorded result from a pull request run is malformed or
  # does not belong to the run that reported it. Nothing is posted for it.
  class RecordedResultsRefused < CheckError
  end
end
