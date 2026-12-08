require "http/request"

# Kept apart from `router/request.cr`, because `Amber::HTTP2::Client` also
# runs without Amber's router.
class HTTP::Request
  # The method on the request line, before any `_method` override.
  def request_line_method : String
    @method
  end
end
