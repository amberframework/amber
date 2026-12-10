module Amber::Router::Cookies
  # Signed and encrypted cookie values carry their cookie name inside what is
  # signed, so a value moved to another cookie name is refused. Values
  # written before that (Amber 2.0.0-beta.21 and earlier) carry no name; the
  # stores still read them until `ACCEPTED_UNTIL`, and the session stores
  # write them back in the bound form on the response that read them.
  # Decision record 0010 explains the date.
  module UnboundValueWindow
    # The moment values without a cookie name stop being read.
    ACCEPTED_UNTIL = Time.utc(2027, 3, 1)

    # Returns `true` while values without a cookie name are still read.
    def self.open?(now : Time = Time.utc) : Bool
      now < ACCEPTED_UNTIL
    end
  end
end
