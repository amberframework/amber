require "http/content"

# Crystal before 1.22 takes a trailer line with an invalid value (a control
# character) as the end of a chunked body, so whatever follows that line would
# be read as the next request. Crystal 1.22 raises instead, and this method
# does the same for the versions before it.
{% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
  class HTTP::ChunkedContent
    private def read_trailer
      max_size = @max_headers_size

      while true
        line = @io.read_line(max_size + 1, chomp: true)
        break if line.empty?
        max_size -= line.bytesize
        raise IO::Error.new("Trailing headers too long") if max_size < 0

        key, value = HTTP.parse_header(line)
        raise IO::Error.new("Invalid HTTP chunked content: invalid trailer") unless headers.add?(key, value)
      end
    end
  end
{% end %}
