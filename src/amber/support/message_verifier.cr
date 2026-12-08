require "base64"
require "crypto/subtle"
require "./message_authentication"

module Amber::Support
  # Signs a message so that it can travel through a cookie and come back
  # unchanged: `generate` returns `<base64 of the message>--<base64 of its
  # HMAC tag>`, and `verify` returns the message only when the tag matches.
  #
  # *digest* is `:sha256` (the default), `:sha384` or `:sha512`; `:sha1` is
  # accepted for cookies signed by Amber 1. Messages signed with any of
  # *previous_secrets* still verify, for key rotation; a blank one is ignored.
  # A blank *secret* raises `ArgumentError`: anyone could sign with it.
  class MessageVerifier
    Log = ::Log.for(self)

    private SEPARATOR = "--"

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
    rescue argument_error : ArgumentError
      message = argument_error.message
      return if message && message.includes?("invalid base64")
      raise argument_error
    end

    def verify(signed_message) : String
      verified(signed_message) || raise(Exceptions::InvalidSignature.new)
    end

    def verify_raw(signed_message : String) : Bytes
      parts = data_and_digest(signed_message)
      raise(Exceptions::InvalidSignature.new) unless parts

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
        raise(Exceptions::InvalidSignature.new)
      end
    rescue Base64::Error
      raise(Exceptions::InvalidSignature.new)
    end

    def generate(value : String | Bytes)
      data = encode(value)
      "#{data}#{SEPARATOR}#{generate_digest(data)}"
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

    private def decode(data)
      ::Base64.decode(data)
    end

    private def generate_digest(data)
      encode(MessageAuthentication.authentication_tag(@digest, @secret, data))
    end
  end
end
