require "../support/field_list"

module Amber
  # Serves HTTP requests through the protocol-specific connection loops.
  class Server
    # :nodoc:
    # Follows Transfer-Encoding in wire order across field lines. RFC 9112
    # §§6.3 and 7.1 require a single final chunked coding for request framing.
    enum RequestTransferCoding : UInt8
      Absent
      Other
      Chunked
      Invalid

      # Returns the state after one bare chunked coding in any letter case.
      def after_chunked : self
        chunked? || invalid? ? Invalid : Chunked
      end

      # Returns the state after one field value. A quoted comma belongs
      # to its parameter. Once chunked has appeared, any coding is an error.
      def after_field(value : String) : self
        state = self
        valid = Support::FieldList.each_element(value) do |coding|
          return Invalid if state.chunked? || state.invalid?
          state = Support::FieldList.same_token?(coding, "chunked") ? Chunked : Other
        end
        valid && !state.absent? ? state : Invalid
      end
    end
  end
end
