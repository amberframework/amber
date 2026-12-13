module Amber::Validators
  # Describes a failed parameter rule. The submitted value is available to
  # the application's error handler and stays out of the default response.
  record Error, param : String, value : String?, message : String
end
