require "http/headers"

module Amber::Support
  # :nodoc:
  # Reads the `Connection` header of an HTTP/1.1 request, a comma-separated
  # list of options (RFC 9110, section 7.6.1).
  module ConnectionHeader
    # Whether `Connection` lists *option* (lowercase ASCII) in any letter
    # case. Each comma-separated option is compared whole and in place, so a
    # check allocates nothing for one header line and takes time that grows
    # with the header's length. `HTTP::Headers#includes_word?` takes time
    # that grows with the square of it, and also finds `upgrade` inside
    # `x-upgrade`.
    def self.lists?(headers : HTTP::Headers, option : String) : Bool
      value = headers["Connection"]?
      return false unless value

      bytes = value.to_slice
      start = 0
      while start <= bytes.size
        stop = bytes.index(','.ord.to_u8, start) || bytes.size
        return true if option_is?(bytes[start, stop - start], option)
        start = stop + 1
      end
      false
    end

    # Whether *text*, without the spaces and tabs around it, is *option*.
    private def self.option_is?(text : Bytes, option : String) : Bool
      while !text.empty? && blank?(text[0])
        text += 1
      end
      while !text.empty? && blank?(text[-1])
        text = text[0, text.size - 1]
      end
      return false unless text.size == option.bytesize

      text.each_with_index do |byte, index|
        lowered = 'A'.ord <= byte <= 'Z'.ord ? byte + 32 : byte
        return false unless lowered == option.byte_at(index)
      end
      true
    end

    private def self.blank?(byte : UInt8) : Bool
      byte == ' '.ord || byte == '\t'.ord
    end
  end
end
