require "base64"
require "crypto/subtle"
require "./message_authentication"

module Amber::Support
  # Signs a message so that it can travel through a cookie and come back
  # unchanged: `generate` returns `<base64 of the message>--<base64 of its
  # HMAC tag>`, and `verify` returns the message only when the tag matches.
  # An empty message uses a single period (`.`) in place of Base64 data.
  #
  # *digest* is `:sha256` (the default), `:sha384` or `:sha512`; `:sha1` is
  # accepted for cookies signed by Amber 1. Messages signed with any of
  # *previous_secrets* still verify, for key rotation; a blank one is ignored.
  # A blank *secret* raises `ArgumentError`: anyone could sign with it.
  #
  # `generate(value, purpose)` and `verified(signed_message, purpose)` bind a
  # message to a purpose (Amber's cookie stores pass the cookie name): the
  # tag covers the purpose as well as the message, so a message signed for
  # one purpose is refused for any other. A message signed without a purpose
  # verifies only through the methods that take none.
  class MessageVerifier
    Log = ::Log.for(self)

    private SEPARATOR = "--"
    # A period is outside standard Base64. Sign the marker itself so that
    # a missing data component remains invalid and nonempty encodings stay
    # byte-for-byte compatible.
    private EMPTY_MESSAGE = "."

    # The messages `verify` and `verify_raw` raise
    # `Amber::Exceptions::InvalidSignature` with, one for each check. None
    # quotes the token, its digest or the secret: the token can hold a
    # user's cookie value, and the digest is derived from the secret.
    BLANK_MESSAGE_REFUSAL   = "Signed message refused: it is blank"
    NO_SEPARATOR_REFUSAL    = "Signed message refused: it has no -- separator between its data and its digest"
    NO_DATA_REFUSAL         = "Signed message refused: it has no data before its -- separator"
    NO_DIGEST_REFUSAL       = "Signed message refused: it has no digest after its -- separator"
    DIGEST_MISMATCH_REFUSAL = "Signed message refused: its digest does not match its data under the current or any previous secret"
    DATA_NOT_BASE64_REFUSAL = "Signed message refused: its data is not valid Base64"

    getter secret : String
    getter previous_secrets : Array(String)

    @digest : Symbol

    def initialize(@secret : String, digest : Symbol | String = :sha256, @previous_secrets = [] of String)
      raise ArgumentError.new("MessageVerifier needs a secret that is not blank") if @secret.blank?

      @digest = MessageAuthentication.supported_digest_name(digest)
    end

    def valid_message?(data, digest)
      data.size > 0 && digest.size > 0 && Crypto::Subtle.constant_time_compare(digest, generate_digest(data))
    end

    def verified(signed_message : String)
      parts = data_and_digest(signed_message)
      return unless parts

      data, digest = parts
      if valid_message?(data, digest)
        String.new(decode(data))
      else
        # Try previous secrets for key rotation support
        try_previous_secrets(data, digest)
      end
    rescue Base64::Error
      nil
    rescue error : ArgumentError
      message = error.message
      return if message && message.includes?("invalid base64")
      raise error
    end

    # Returns the message inside *signed_message* as text. Raises
    # `Amber::Exceptions::InvalidSignature` with the message of the check
    # that refused it, as `verify_raw` does.
    def verify(signed_message : String) : String
      String.new(verify_raw(signed_message))
    end

    # Returns the message inside *signed_message* as bytes when it was signed
    # under the secret or one of *previous_secrets*. Raises
    # `Amber::Exceptions::InvalidSignature` with one message per check:
    # `BLANK_MESSAGE_REFUSAL`, `NO_SEPARATOR_REFUSAL`, `NO_DATA_REFUSAL`,
    # `NO_DIGEST_REFUSAL`, `DIGEST_MISMATCH_REFUSAL` or
    # `DATA_NOT_BASE64_REFUSAL`. An `ArgumentError` from decoding that does
    # not mention invalid Base64 is raised unchanged, as `verified` does.
    def verify_raw(signed_message : String) : Bytes
      parts = data_and_digest(signed_message)
      raise Exceptions::InvalidSignature.new(shape_refusal(signed_message)) unless parts

      data, digest = parts
      if valid_message?(data, digest)
        decode(data)
      else
        # Try previous secrets for key rotation support
        @previous_secrets.each do |old_secret|
          next if old_secret.blank?

          if signed_under?(old_secret, data, digest)
            Log.info { "Message verified with rotated secret key" }
            return decode(data)
          end
        end
        raise Exceptions::InvalidSignature.new(DIGEST_MISMATCH_REFUSAL)
      end
    rescue Base64::Error
      raise Exceptions::InvalidSignature.new(DATA_NOT_BASE64_REFUSAL)
    rescue error : ArgumentError
      message = error.message
      raise error unless message && message.includes?("invalid base64")
      raise Exceptions::InvalidSignature.new(DATA_NOT_BASE64_REFUSAL)
    end

    # Returns a signed message. The empty string has a distinct, nonempty
    # encoding so a truncated token never stands for an empty value.
    def generate(value : String | Bytes) : String
      encoded_message = value.empty? ? EMPTY_MESSAGE : encode(value)
      "#{encoded_message}#{SEPARATOR}#{generate_digest(encoded_message)}"
    end

    # Returns *value* signed for *purpose*: `<base64 of the message>--<base64
    # of its tag>`, where the tag covers *purpose* and the message, so only
    # `verified(signed_message, purpose)` with the same *purpose* accepts it.
    # The empty message uses the same period marker as the ordinary overload.
    def generate(value : String | Bytes, purpose : String) : String
      encoded_message = value.empty? ? EMPTY_MESSAGE : encode(value)
      "#{encoded_message}#{SEPARATOR}#{encode(MessageAuthentication.authentication_tag(@digest, @secret, purposed_input(encoded_message, purpose)))}"
    end

    # Returns the message inside *signed_message* when it was signed for
    # *purpose* under the secret or one of *previous_secrets*, and `nil`
    # otherwise: for a message signed for another purpose, signed with no
    # purpose, changed, or not in the signed shape.
    def verified(signed_message : String, purpose : String) : String?
      parts = data_and_digest(signed_message)
      return unless parts

      data, digest = parts
      signed_input = purposed_input(data, purpose)
      return String.new(decode(data)) if signed_under?(@secret, signed_input, digest)

      @previous_secrets.each do |old_secret|
        next if old_secret.blank?

        if signed_under?(old_secret, signed_input, digest)
          Log.info { "Message verified with rotated secret key" }
          return String.new(decode(data))
        end
      end
      nil
    rescue Base64::Error
      nil
    end

    # The bytes a purpose-bound tag covers. Base64 never holds `:`, so this
    # input never equals the input of a message signed with no purpose, and
    # the length in front keeps one purpose from running into the message.
    private def purposed_input(data : String, purpose : String) : String
      "amber.purpose:#{purpose.bytesize}:#{purpose}:#{data}"
    end

    # Splits a signed message into its data and its digest. A signed message
    # is exactly `<data>--<digest>` with both parts non-empty. Standard
    # Base64 has no `-`, so the first `--` ends the data, and everything
    # after it is the digest: text added after a valid digest makes the
    # digest differ, and the message is refused. A message with no
    # separator or an empty part returns `nil`.
    private def data_and_digest(signed_message : String) : {String, String}?
      separator_index = signed_message.index(SEPARATOR)
      return unless separator_index

      data = signed_message.byte_slice(0, separator_index)
      digest = signed_message.byte_slice(separator_index + SEPARATOR.bytesize)
      return if data.empty? || digest.empty?

      {data, digest}
    end

    # Names the shape check *signed_message* fails, for a message
    # `data_and_digest` could not split.
    private def shape_refusal(signed_message : String) : String
      return BLANK_MESSAGE_REFUSAL if signed_message.blank?

      separator_index = signed_message.index(SEPARATOR)
      return NO_SEPARATOR_REFUSAL unless separator_index
      return NO_DATA_REFUSAL if separator_index.zero?

      NO_DIGEST_REFUSAL
    end

    private def try_previous_secrets(data : String, digest : String) : String?
      @previous_secrets.each do |old_secret|
        next if old_secret.blank?

        if signed_under?(old_secret, data, digest)
          Log.info { "Message verified with rotated secret key" }
          return String.new(decode(data))
        end
      end
      nil
    end

    private def signed_under?(secret : String, data : String, digest : String) : Bool
      expected_digest = encode(MessageAuthentication.authentication_tag(@digest, secret, data))
      data.size > 0 && digest.size > 0 && Crypto::Subtle.constant_time_compare(digest, expected_digest)
    end

    private def encode(data)
      ::Base64.strict_encode(data)
    end

    private def decode(encoded_message : String) : Bytes
      ::Base64.decode(encoded_message == EMPTY_MESSAGE ? "" : encoded_message)
    end

    private def generate_digest(data)
      encode(MessageAuthentication.authentication_tag(@digest, @secret, data))
    end
  end
end
