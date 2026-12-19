require "../support/field_list"

module Amber
  # Serves HTTP requests through the protocol-specific connection loops.
  class Server
    # :nodoc:
    # Follows Transfer-Encoding in wire order across field lines. RFC 9112
    # §§6.3 and 7.1 require a single final chunked coding for request framing.
    enum RequestTransferCodingState : UInt8
      Absent
      MissingFinalChunked
      Chunked
      Invalid

      # Returns the state after one bare chunked coding in any letter case.
      # collar: none, called by RequestHeadIO. request_transfer_coding_state_spec.cr tests #after_chunked directly and rfc_9112_spec.cr sends split lines.
      def after_chunked : self
        chunked? || invalid? ? Invalid : Chunked
      end

      # Returns the state after one field value. A quoted comma belongs
      # to its parameter. Once chunked has appeared, any coding is an error.
      # collar: none, called from the request parsers. request_transfer_coding_state_spec.cr tests #after_field directly and rfc_9112_spec.cr checks both statuses.
      def after_field(value : String) : self
        # Empty list elements are ignored within a line. A field line
        # with no coding of its own is invalid even after a valid line.
        state = self
        saw_coding = false
        valid = Support::FieldList.each_element(value) do |coding|
          saw_coding = true
          return Invalid if state.chunked? || state.invalid?
          state = Support::FieldList.same_token?(coding, "chunked") ? Chunked : MissingFinalChunked
        end
        valid && saw_coding ? state : Invalid
      end
    end
  end
end
