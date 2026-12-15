require "./check_error"

module Contributing
  # Reports missing evidence of ownership after a potentially completed write.
  class UnconfirmedAssignment < CheckError
  end
end
