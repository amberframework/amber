module Amber::Support
  # :nodoc:
  #
  # What a client is told when the server fails to answer (a 5xx). The message
  # of the exception is written for the application's developers and can hold
  # SQL, addresses or credentials, so it goes to the log. The client gets one
  # fixed text and a request id, and the log line carries the same id.
  # Decision record NNNN
  # (a-server-error-answers-a-fixed-text-and-a-request-id).
  module ServerFault
    # The text every 5xx answer carries outside development.
    PUBLIC_MESSAGE = "The server could not answer this request."

    # The random bytes in a request id, which is written as twice as many
    # hexadecimal digits.
    REQUEST_ID_BYTESIZE = 16_u8

    # Whether an answer with *status_code* reports a fault of the server.
    def self.status?(status_code : Int32) : Bool
      status_code >= 500
    end

    # Whether the client may see the message of the exception.
    def self.shows_details? : Bool
      Amber.env.development?
    end

    # Returns a new request id. It is random and never taken from the request,
    # so a client can neither choose it nor write into the log through it.
    def self.new_request_id : String
      Random::Secure.hex(REQUEST_ID_BYTESIZE)
    end
  end
end
