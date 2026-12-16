require "./cookies/*"
require "../support/*"

# Defines a better cookie store for the request
# The cookies being read are the ones received along with the request,
# the cookies being written will be sent out with the response.
# Reading a cookie does not get the cookie object itself back, just the value it holds.
module Amber::Router
  module Cookies
    # The most bytes a cookie's name and value may hold together, as sent
    # (draft-ietf-httpbis-rfc6265bis-22 section 5.6 step 5).
    MAX_COOKIE_SIZE = 4096_u16

    # The `Amber::Exceptions::CookieOverflow` message for a cookie whose
    # name and value together exceed `MAX_COOKIE_SIZE` bytes.
    COOKIE_OVERFLOW_MESSAGE = "Cookie name and encoded value exceed #{MAX_COOKIE_SIZE} bytes together"
  end
end
