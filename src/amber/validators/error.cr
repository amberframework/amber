module Amber::Validators
  # Retains the submitted value for application handlers. ValidationFailed
  # formats only the parameter name and verbatim rule message.
  record Error, param : String, value : String?, message : String
end
