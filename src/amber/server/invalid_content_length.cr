require "http/headers"

module Amber
  class Server
    # Raised by the call that would commit a response whose `Content-Length`
    # field is not 1*DIGIT within `UInt64` (RFC 9110 section 8.6): a value
    # with a sign, a space, a prefix, an underscore, a second value, no
    # digits, or more than 18446744073709551615. Nothing of the response was
    # sent. Over HTTP/1.1 the connection closes; over HTTP/2 the stream is
    # reset with INTERNAL_ERROR (decision 0036). Only a handler that writes
    # the field itself can cause it: `content_length=` always writes digits.
    class InvalidContentLength < ArgumentError
      # The field value as the handler wrote it (repeated fields joined with
      # ",", as `HTTP::Headers#[]?` joins them).
      getter field_value : String

      # Quotes *field_value* and says that nothing of the response was sent.
      # collar: none, raised only by .declared_length; the "just past the boundary" cases of response_content_length_spec.cr and response_body_limits_spec.cr assert the message for each refused value
      def initialize(@field_value : String)
        super("Response Content-Length #{field_value.inspect} is not 1*DIGIT within UInt64 " \
              "(RFC 9110 section 8.6); the response was not sent")
      end

      # Returns the length the `Content-Length` field of *headers* declares,
      # or `nil` when it has none. Raises `InvalidContentLength` unless the
      # field is one value of ASCII digits (leading zeros allowed) no larger
      # than `UInt64::MAX`. Both protocols' responses call it before their
      # headers commit, and their outputs call it for the body's limit.
      #
      # ```
      # headers = HTTP::Headers{"Content-Length" => "007"}
      # Amber::Server::InvalidContentLength.declared_length(headers) # => 7
      # headers["Content-Length"] = "+5"
      # Amber::Server::InvalidContentLength.declared_length(headers) # raises InvalidContentLength
      # ```
      # collar: none, called by SlotResponse#write_headers, StreamResponse#write_headers and both outputs' #declared_body_length; the "at the boundary" and "just past the boundary" cases of response_content_length_spec.cr and response_body_limits_spec.cr drive "0", "007", "18446744073709551615" and each refused value
      def self.declared_length(headers : HTTP::Headers) : UInt64?
        value = headers["Content-Length"]?
        return nil unless value
        raise new(value) if value.empty?
        value.each_byte do |byte|
          raise new(value) unless '0'.ord <= byte <= '9'.ord
        end
        # Only digits are left, so this fails only past UInt64::MAX.
        value.to_u64?(whitespace: false, underscore: false, prefix: false) || raise new(value)
      end
    end
  end
end
