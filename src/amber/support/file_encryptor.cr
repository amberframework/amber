require "./message_encryptor"

module Amber::Support
  ENCRYPT_ENV = "AMBER_ENCRYPTION_KEY"
  FILE_PATH   = "./.encryption_key"

  module FileEncryptor
    # The shortest encryption key, in bytes: the size of the key the cipher
    # takes. A shorter key is refused, wherever it came from.
    MINIMUM_KEY_BYTESIZE = 32

    # How `read` and `write` name the key they were given when it is short:
    # it may have come from anywhere. A key read by `encryption_key` is
    # named by its source there first.
    private PASSED_KEY_SOURCE = "the encryption key passed to FileEncryptor"

    def self.read(filename : String, encryption_key = self.encryption_key)
      check_key_bytesize!(encryption_key, PASSED_KEY_SOURCE)
      encryptor = Amber::Support::MessageEncryptor.new(encryption_key)
      encryptor.verify_and_decrypt(File.open(filename, &.getb_to_end))
    end

    def self.write(filename : String, body : (String | Bytes), encryption_key = self.encryption_key)
      check_key_bytesize!(encryption_key, PASSED_KEY_SOURCE)
      encryptor = MessageEncryptor.new(encryption_key)
      File.write(filename, encryptor.encrypt_and_sign(body))
    end

    def self.read_as_string(filename, encryption_key = self.encryption_key)
      String.new(read(filename, encryption_key))
    end

    # Returns the key in `AMBER_ENCRYPTION_KEY`, or the first line of *file*
    # when that variable is missing or blank. Raises
    # `Amber::Exceptions::EncryptionKeyMissing` when neither holds a key, and
    # `Amber::Exceptions::ConfigurationError` naming where the key came from
    # when it is shorter than `MINIMUM_KEY_BYTESIZE` bytes.
    def self.encryption_key(file = FILE_PATH)
      environment_key = ENV[ENCRYPT_ENV]?.presence
      key = environment_key || File.open(file, &.read_line)
      raise Amber::Exceptions::EncryptionKeyMissing.new(file, ENCRYPT_ENV) if key.blank?

      check_key_bytesize!(key, environment_key ? ENCRYPT_ENV : file)
      key
    rescue IO::Error
      raise Amber::Exceptions::EncryptionKeyMissing.new(file, ENCRYPT_ENV)
    end

    # Raises `Amber::Exceptions::ConfigurationError` naming *source* when
    # *key* is shorter than `MINIMUM_KEY_BYTESIZE` bytes.
    def self.check_key_bytesize!(key : String, source : String) : Nil
      return if key.bytesize >= MINIMUM_KEY_BYTESIZE

      raise Amber::Exceptions::ConfigurationError.new(
        "#{source} must hold an encryption key of at least #{MINIMUM_KEY_BYTESIZE} bytes, got #{key.bytesize}"
      )
    end
  end
end
