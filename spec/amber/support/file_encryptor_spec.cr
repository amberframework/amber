require "file_utils"
require "../../spec_helper"

private def open_fd_count : Int32?
  fd_directory = {% if flag?(:linux) %}
                   "/proc/self/fd"
                 {% elsif flag?(:darwin) %}
                   "/dev/fd"
                 {% else %}
                   nil
                 {% end %}
  return nil unless fd_directory && Dir.exists?(fd_directory)

  Dir.children(fd_directory).size
end

{% if flag?(:unix) %}
  # Opens and closes *path* and returns the descriptor number it got. Unix
  # hands out the lowest free number, so the number rises when a call before
  # it left a file open. It needs no descriptor directory, so it also checks
  # on the systems where `open_fd_count` returns nil.
  private def next_free_descriptor(path : String) : Int32
    File.open(path, &.fd)
  end
{% end %}

private def with_temporary_encryptor_env(key : String? = nil, &)
  previous_key = ENV[Amber::Support::ENCRYPT_ENV]?
  begin
    if key
      ENV[Amber::Support::ENCRYPT_ENV] = key
    else
      ENV.delete(Amber::Support::ENCRYPT_ENV)
    end
    yield
  ensure
    if previous_key
      ENV[Amber::Support::ENCRYPT_ENV] = previous_key
    else
      ENV.delete(Amber::Support::ENCRYPT_ENV)
    end
  end
end

# Runs the block in a fresh, empty working directory with `AMBER_ROOT` set to
# *amber_root* (unset when nil) and `AMBER_ENCRYPTION_KEY` unset. Yields the
# working directory's absolute path.
private def with_key_lookup(amber_root : String?, & : String ->) : Nil
  previous_root = ENV["AMBER_ROOT"]?
  working_directory = File.tempname("amber-key-cwd")
  Dir.mkdir_p(working_directory)
  begin
    ENV["AMBER_ROOT"] = amber_root
    with_temporary_encryptor_env(nil) do
      Dir.cd(working_directory) { yield Dir.current }
    end
  ensure
    ENV["AMBER_ROOT"] = previous_root
    FileUtils.rm_rf(working_directory)
  end
end

# Makes an application root holding a `.encryption_key` with *key* (no file
# when nil) for the block.
private def with_root_key(key : String?, & : String ->) : Nil
  root = File.tempname("amber-key-root")
  Dir.mkdir_p(root)
  begin
    File.write(File.join(root, ".encryption_key"), "#{key}\n") if key
    yield root
  ensure
    FileUtils.rm_rf(root)
  end
end

private ROOT_KEY    = "r" * 32
private WORKING_KEY = "w" * 32

describe Amber::Support::FileEncryptor do
  secret_key = ENV[Amber::Support::ENCRYPT_ENV]

  describe ".encryption_key" do
    context "at the boundary: the 32-byte minimum for a file key" do
      it "counts UTF-8 bytes and reads exactly the first line even for a longer key" do
        key_path = File.tempname("amber-key-size")
        begin
          with_temporary_encryptor_env do
            {"é" * 16, "a" * 33}.each do |key|
              File.write(key_path, "#{key}\nignored\n")
              actual = Amber::Support::FileEncryptor.encryption_key(key_path)
              actual.bytesize.should eq(key.bytesize)
              actual.should eq(key)
            end
          end
        ensure
          File.delete?(key_path)
        end
      end
    end

    context "just past the boundary: the first line supplies 31 bytes or no key" do
      it "names the file and byte count and reads the replacement on the next call" do
        key_path = File.tempname("amber-short-key")
        begin
          with_temporary_encryptor_env do
            File.write(key_path, "#{"é" * 15}a\nignored\n")
            error = expect_raises(Amber::Exceptions::ConfigurationError) do
              Amber::Support::FileEncryptor.encryption_key(key_path)
            end
            error.message.should eq("#{key_path} must hold an encryption key of at least 32 bytes, got 31")
            replacement = "é" * 16
            File.write(key_path, "#{replacement}\n")
            reread = Amber::Support::FileEncryptor.encryption_key(key_path)
            reread.should eq(replacement)
            reread.bytesize.should eq(32)
          end
        ensure
          File.delete?(key_path)
        end
      end

      it "reports the exact source for a missing file and a blank first line" do
        key_path = File.tempname("amber-missing-key")
        begin
          with_temporary_encryptor_env do
            expected = "Encryption key not found. Please set it via '#{key_path}' or 'ENV[AMBER_ENCRYPTION_KEY]'.\n\n"
            missing = expect_raises(Amber::Exceptions::EncryptionKeyMissing) do
              Amber::Support::FileEncryptor.encryption_key(key_path)
            end
            missing.message.should eq(expected)
            File.write(key_path, "\n#{"a" * 32}\n")
            blank = expect_raises(Amber::Exceptions::EncryptionKeyMissing) do
              Amber::Support::FileEncryptor.encryption_key(key_path)
            end
            blank.message.should eq(expected)
          end
        ensure
          File.delete?(key_path)
        end
      end
    end

    it "drops the trailing newline when it reads the key from a file" do
      key_path = File.tempname("amber-file-encryptor-key")
      begin
        File.write(key_path, "#{secret_key}\n")

        with_temporary_encryptor_env(nil) do
          Amber::Support::FileEncryptor.encryption_key(key_path).should eq(secret_key)
        end
      ensure
        File.delete?(key_path)
      end
    end

    context "at the boundary: repeated key file reads without garbage collection" do
      it "closes the file descriptor on every call" do
        key_path = File.tempname("amber-file-encryptor-key-fd")
        begin
          File.write(key_path, "#{secret_key}\n")

          with_temporary_encryptor_env(nil) do
            if before_fds = open_fd_count
              GC.disable
              begin
                10.times do
                  Amber::Support::FileEncryptor.encryption_key(key_path).should eq(secret_key)
                end
                open_fd_count.should eq(before_fds)
              ensure
                GC.enable
              end
            end
          end
        ensure
          File.delete?(key_path)
        end
      end
    end

    context "with a blank AMBER_ENCRYPTION_KEY" do
      it "reads the key file" do
        key_path = File.tempname("amber-file-encryptor-blank-variable")
        begin
          File.write(key_path, "#{secret_key}\n")

          ["", "  "].each do |blank_key|
            with_temporary_encryptor_env(blank_key) do
              Amber::Support::FileEncryptor.encryption_key(key_path).should eq(secret_key)
            end
          end
        ensure
          File.delete?(key_path)
        end
      end

      it "names the variable and the file when the key file is missing or blank" do
        key_path = File.tempname("amber-file-encryptor-no-key")
        expected_message = "Please set it via '#{key_path}' or 'ENV[AMBER_ENCRYPTION_KEY]'"
        begin
          [nil, "\n", "  \n"].each do |key_file_content|
            File.write(key_path, key_file_content) if key_file_content
            [nil, "", "  "].each do |blank_key|
              with_temporary_encryptor_env(blank_key) do
                expect_raises(Amber::Exceptions::EncryptionKeyMissing, expected_message) do
                  Amber::Support::FileEncryptor.encryption_key(key_path)
                end
              end
            end
          end
        ensure
          File.delete?(key_path)
        end
      end
    end

    context "just past the boundary: missing or empty key file" do
      it "raises EncryptionKeyMissing when the key file does not exist or is empty" do
        missing_key_path = File.tempname("amber-file-encryptor-missing-key")
        File.delete?(missing_key_path)
        empty_key_path = File.tempname("amber-file-encryptor-empty-key")
        begin
          File.write(empty_key_path, "")

          with_temporary_encryptor_env(nil) do
            expect_raises(Amber::Exceptions::EncryptionKeyMissing, "Encryption key not found. Please set it via '#{missing_key_path}' or 'ENV[AMBER_ENCRYPTION_KEY]'.\n\n") do
              Amber::Support::FileEncryptor.encryption_key(missing_key_path)
            end
            expect_raises(Amber::Exceptions::EncryptionKeyMissing, "Encryption key not found. Please set it via '#{empty_key_path}' or 'ENV[AMBER_ENCRYPTION_KEY]'.\n\n") do
              Amber::Support::FileEncryptor.encryption_key(empty_key_path)
            end
          end
        ensure
          File.delete?(empty_key_path)
        end
      end
    end
  end

  describe ".list_of_key_file_paths" do
    it "is <AMBER_ROOT>/.encryption_key, then ./.encryption_key (#2229)" do
      with_root_key(nil) do |root|
        Amber::Support::FileEncryptor.list_of_key_file_paths(root).should eq([File.join(root, ".encryption_key"), "./.encryption_key"])
      end
    end

    context "at the boundary: AMBER_ROOT unset, the working directory itself, or relative (#2229)" do
      it "is only ./.encryption_key when AMBER_ROOT is unset" do
        Amber::Support::FileEncryptor.list_of_key_file_paths(nil).should eq(["./.encryption_key"])
      end

      it "names a file once when AMBER_ROOT is the working directory" do
        Amber::Support::FileEncryptor.list_of_key_file_paths(Dir.current).should eq([File.join(Dir.current, ".encryption_key")])
      end

      it "expands a relative AMBER_ROOT against the working directory" do
        with_key_lookup(nil) do |working_directory|
          Dir.mkdir("app")
          Amber::Support::FileEncryptor.list_of_key_file_paths("app").should eq([File.join(working_directory, "app", ".encryption_key"), "./.encryption_key"])
        end
      end
    end

    context "just past the boundary: an AMBER_ROOT the settings lookup refuses (#2229)" do
      it "raises AmberRootNotReadable for an empty or missing AMBER_ROOT" do
        with_root_key(nil) do |root|
          ["", File.join(root, "missing")].each do |value|
            expect_raises(Amber::Exceptions::AmberRootNotReadable,
              "AMBER_ROOT is #{value.inspect}, which is not a directory this process can enter and read. " \
              "Set AMBER_ROOT to the application's root directory (the one that holds config/environments), " \
              "or unset it to look in the working directory.") do
              Amber::Support::FileEncryptor.list_of_key_file_paths(value)
            end
          end
        end
      end
    end
  end

  describe ".encryption_key under AMBER_ROOT" do
    it "reads <AMBER_ROOT>/.encryption_key from another working directory (#2229)" do
      with_root_key(ROOT_KEY) do |root|
        with_key_lookup(root) do
          Amber::Support::FileEncryptor.encryption_key.should eq(ROOT_KEY)
        end
      end
    end

    context "at the boundary: which key file is read (#2229)" do
      it "reads ./.encryption_key when AMBER_ROOT is unset" do
        with_key_lookup(nil) do
          File.write(".encryption_key", "#{WORKING_KEY}\n")
          Amber::Support::FileEncryptor.encryption_key.should eq(WORKING_KEY)
        end
      end

      it "falls back to ./.encryption_key when the root has none" do
        with_root_key(nil) do |root|
          with_key_lookup(root) do
            File.write(".encryption_key", "#{WORKING_KEY}\n")
            Amber::Support::FileEncryptor.encryption_key.should eq(WORKING_KEY)
          end
        end
      end

      it "reads the root's key over the working directory's" do
        with_root_key(ROOT_KEY) do |root|
          with_key_lookup(root) do
            File.write(".encryption_key", "#{WORKING_KEY}\n")
            Amber::Support::FileEncryptor.encryption_key.should eq(ROOT_KEY)
          end
        end
      end

      it "takes AMBER_ENCRYPTION_KEY over both files" do
        with_root_key(ROOT_KEY) do |root|
          with_key_lookup(root) do
            File.write(".encryption_key", "#{WORKING_KEY}\n")
            with_temporary_encryptor_env("v" * 32) do
              Amber::Support::FileEncryptor.encryption_key.should eq("v" * 32)
            end
          end
        end
      end
    end

    context "just past the boundary: no usable key file (#2229)" do
      it "names both files and the variable when neither file exists" do
        with_root_key(nil) do |root|
          with_key_lookup(root) do
            expect_raises(Amber::Exceptions::EncryptionKeyMissing,
              "Encryption key not found. Please set it via '#{File.join(root, ".encryption_key")}' or './.encryption_key' " \
              "or 'ENV[AMBER_ENCRYPTION_KEY]'.\n\n") do
              Amber::Support::FileEncryptor.encryption_key
            end
          end
        end
      end

      it "names the root's file when it is blank, without falling back" do
        with_root_key("") do |root|
          with_key_lookup(root) do
            File.write(".encryption_key", "#{WORKING_KEY}\n")
            expect_raises(Amber::Exceptions::EncryptionKeyMissing,
              "Encryption key not found. Please set it via '#{File.join(root, ".encryption_key")}' or 'ENV[AMBER_ENCRYPTION_KEY]'.\n\n") do
              Amber::Support::FileEncryptor.encryption_key
            end
          end
        end
      end

      it "names the root's file when its key is 31 bytes, without falling back" do
        with_root_key("r" * 31) do |root|
          with_key_lookup(root) do
            File.write(".encryption_key", "#{WORKING_KEY}\n")
            expect_raises(Amber::Exceptions::ConfigurationError,
              "#{File.join(root, ".encryption_key")} must hold an encryption key of at least 32 bytes, got 31") do
              Amber::Support::FileEncryptor.encryption_key
            end
          end
        end
      end

      it "reads only an explicit file, whatever AMBER_ROOT holds" do
        with_root_key(ROOT_KEY) do |root|
          with_key_lookup(root) do
            expect_raises(Amber::Exceptions::EncryptionKeyMissing,
              "Encryption key not found. Please set it via 'missing_key' or 'ENV[AMBER_ENCRYPTION_KEY]'.\n\n") do
              Amber::Support::FileEncryptor.encryption_key("missing_key")
            end
          end
        end
      end
    end
  end

  describe ".read" do
    it "decrypts files written by .write" do
      encrypted_path = File.tempname("amber-file-encryptor-data")
      begin
        Amber::Support::FileEncryptor.write(encrypted_path, "secret payload", secret_key)
        Amber::Support::FileEncryptor.read_as_string(encrypted_path, secret_key).should eq("secret payload")
      ensure
        File.delete?(encrypted_path)
      end
    end

    context "at the boundary: repeated reads without garbage collection" do
      it "leaks zero file descriptors across repeated reads" do
        encrypted_path = File.tempname("amber-file-encryptor-fd")
        begin
          Amber::Support::FileEncryptor.write(encrypted_path, "fd check payload", secret_key)

          if before_fds = open_fd_count
            GC.disable
            begin
              10.times do
                Amber::Support::FileEncryptor.read_as_string(encrypted_path, secret_key).should eq("fd check payload")
              end
              open_fd_count.should eq(before_fds)
            ensure
              GC.enable
            end
          end
        ensure
          File.delete?(encrypted_path)
        end
      end
    end

    context "just past the boundary: invalid encrypted file" do
      it "raises on invalid ciphertext while still closing the file descriptor" do
        invalid_path = File.tempname("amber-file-encryptor-invalid")
        begin
          File.write(invalid_path, "not valid ciphertext")

          if before_fds = open_fd_count
            GC.disable
            begin
              5.times do
                expect_raises(Exception, "Decryption failed with all available secrets") do
                  Amber::Support::FileEncryptor.read_as_string(invalid_path, secret_key)
                end
              end
              open_fd_count.should eq(before_fds)
            ensure
              GC.enable
            end
          end
        ensure
          File.delete?(invalid_path)
        end
      end
    end
  end

  {% if flag?(:unix) %}
    describe "file descriptors on any Unix" do
      it "closes the encrypted file after a read" do
        encrypted_path = File.tempname("amber-file-encryptor-next-fd")
        Amber::Support::FileEncryptor.write(encrypted_path, "fd check payload", secret_key)
        GC.disable
        begin
          descriptor_before = next_free_descriptor(encrypted_path)
          Amber::Support::FileEncryptor.read_as_string(encrypted_path, secret_key).should eq("fd check payload")
          next_free_descriptor(encrypted_path).should eq(descriptor_before)
        ensure
          GC.enable
          File.delete?(encrypted_path)
        end
      end

      it "closes the key file after reading the key" do
        key_path = File.tempname("amber-file-encryptor-key-next-fd")
        File.write(key_path, "#{secret_key}\n")
        GC.disable
        begin
          with_temporary_encryptor_env(nil) do
            descriptor_before = next_free_descriptor(key_path)
            Amber::Support::FileEncryptor.encryption_key(key_path).should eq(secret_key)
            next_free_descriptor(key_path).should eq(descriptor_before)
          end
        ensure
          GC.enable
          File.delete?(key_path)
        end
      end
    end
  {% end %}
end
