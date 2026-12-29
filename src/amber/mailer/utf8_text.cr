require "./error"

module Amber::Mailer
  # The one rule for text an email carries: every message is written as
  # UTF-8 (RFC 2045 `charset=UTF-8` bodies, RFC 2047 and RFC 2231 `UTF-8`
  # headers), so text that is not valid UTF-8 (RFC 3629) is refused before
  # any of the message is sent.
  module Utf8Text
    # Returns *text* unchanged, or raises `InvalidEmailError` naming the
    # field, *described_as*, when *text* is not valid UTF-8.
    def self.require(text : String, described_as : String) : String
      return text if text.valid_encoding?
      raise InvalidEmailError.new("#{described_as} is not valid UTF-8")
    end
  end
end
