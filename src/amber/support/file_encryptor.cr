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

    # The key file's name under `AMBER_ROOT`.
    KEY_FILE_NAME = ".encryption_key"

    # Returns the key files `encryption_key` tries, in order:
    # `<amber_root>/.encryption_key` when *amber_root* (the value of
    # `AMBER_ROOT`) is set, then `FILE_PATH` in the working directory. A path
    # that names the same file as an earlier one is left out.
    #
    # Raises `Amber::Exceptions::AmberRootNotReadable` for an *amber_root*
    # that `Amber::Environment.config_directory` refuses, so the key and the
    # settings are found from the same, checked root.
    def self.list_of_key_file_paths(amber_root : String?) : Array(String)
      list_of_paths = [] of String
      if amber_root
        Amber::Environment.config_directory(amber_root)
        list_of_paths << File.join(File.expand_path(amber_root), KEY_FILE_NAME)
      end
      list_of_paths << FILE_PATH
      list_of_paths.uniq { |path| File.expand_path(path) }
    end

    # Returns the key in `AMBER_ENCRYPTION_KEY`, or, when that variable is
    # missing or blank, the first line of *file*. Without *file*, the first
    # existing file of `list_of_key_file_paths(Amber::Environment.amber_root)`
    # is read;
    # a file that exists is used even when its key is blank or short.
    #
    # Raises `Amber::Exceptions::EncryptionKeyMissing` when no key is found
    # (naming every file tried, or the blank file), and
    # `Amber::Exceptions::ConfigurationError` naming where the key came from
    # when it is shorter than `MINIMUM_KEY_BYTESIZE` bytes.
    def self.encryption_key(file : String? = nil) : String
      environment_key = ENV[ENCRYPT_ENV]?.presence
      if environment_key
        check_key_bytesize!(environment_key, ENCRYPT_ENV)
        return environment_key
      end

      list_of_file_paths = file ? [file] : list_of_key_file_paths(Amber::Environment.amber_root)
      key_file = list_of_file_paths.find { |path| File.exists?(path) }
      raise Amber::Exceptions::EncryptionKeyMissing.new(list_of_file_paths, ENCRYPT_ENV) unless key_file

      key = read_first_line(key_file)
      raise Amber::Exceptions::EncryptionKeyMissing.new(key_file, ENCRYPT_ENV) if key.nil? || key.blank?

      check_key_bytesize!(key, key_file)
      key
    end

    # Returns the first line of *path*, or nil when it cannot be read or is
    # empty.
    private def self.read_first_line(path : String) : String?
      File.open(path, &.read_line)
    rescue IO::Error
      nil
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
