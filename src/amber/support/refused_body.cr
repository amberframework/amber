module Amber::Support
  # :nodoc:
  #
  # What a client is told about a request body that cannot be read or parsed
  # when the reason comes from another library. That library's text can name
  # hosts, paths or code, so it goes to the log, and the answer holds a text
  # Amber wrote and the id of the log line. Development shows both.
  module RefusedBody
    MALFORMED  = "Malformed request body"
    UNREADABLE = "The request body could not be read"

    # Logs *exception* with a new request id and returns the text for the
    # client: *summary*, one of the texts above, and that id.
    def self.text_for_client(summary : String, exception : Exception) : String
      request_id = ServerFault.new_request_id
      ::Log.for("error").warn(exception: exception) { "#{summary} - Request ID: #{request_id}" }
      return "#{summary}: #{exception.message}" if ServerFault.shows_details?

      "#{summary} (request ID #{request_id})"
    end
  end
end
