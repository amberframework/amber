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

describe Amber::Support::FileEncryptor do
  secret_key = ENV[Amber::Support::ENCRYPT_ENV]

  describe ".encryption_key" do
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
            expect_raises(Amber::Exceptions::EncryptionKeyMissing) do
              Amber::Support::FileEncryptor.encryption_key(missing_key_path)
            end
            expect_raises(Amber::Exceptions::EncryptionKeyMissing) do
              Amber::Support::FileEncryptor.encryption_key(empty_key_path)
            end
          end
        ensure
          File.delete?(empty_key_path)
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
                expect_raises(Exception) do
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
