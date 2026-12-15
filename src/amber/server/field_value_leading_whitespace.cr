require "http/common"

# Crystal before 1.22.0 skips every ASCII whitespace byte before a field
# value, so a field such as `Host:\vexample.com` or `Content-Length: \r1`
# reaches the app as `example.com` or `1` with the VT, FF or CR dropped.
# RFC 9110 section 5.5 allows only SP and HTAB there. Crystal 1.22.3 skips only
# those two bytes, so the VT, FF or CR stays in the value and
# `HTTP::Headers#add?` refuses the line: the request gets 400 and the server
# closes the connection. On Crystal 1.22.0 to 1.22.2 Amber's own request loop
# refuses the same line (`RequestHeadIO#refused_line`); this brings 1.22.3's
# `parse_header` over for the versions before 1.22.0, where stdlib's own
# processor serves HTTP/1.1 (decision 0033).
#
# The method below is Crystal 1.22.3's own. It is also what stdlib's
# `HTTP::Client` reads response fields with on those versions, which now
# refuses a response field led by VT, FF or CR as 1.22.3 does.
{% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
  module HTTP
    # :nodoc:
    def self.parse_header(slice : Bytes) : {String, String}
      cstr = slice.to_unsafe
      bytesize = slice.size

      # Get the colon index and name
      colon_index = slice.index(':'.ord.to_u8) || 0
      name = header_name(slice[0, colon_index])

      # Get where the header value starts (skip only HTTP optional whitespace)
      middle_index = colon_index + 1
      while middle_index < bytesize && cstr[middle_index].in?(' '.ord, '\t'.ord)
        middle_index += 1
      end

      # Get where the header value ends (chomp line)
      right_index = bytesize
      if middle_index >= right_index
        return {name, ""}
      elsif right_index > 1 && cstr[right_index - 2] == '\r'.ord.to_u8 && cstr[right_index - 1] == '\n'.ord.to_u8
        right_index -= 2
      elsif right_index > 0 && cstr[right_index - 1] == '\n'.ord.to_u8
        right_index -= 1
      end

      value = String.new(slice[middle_index, right_index - middle_index])

      {name, value}
    end
  end
{% end %}
