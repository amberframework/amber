require "../../spec_helper"

# Opens and closes *path*, returning the descriptor number it got. The system
# hands out the lowest free number, so the number rises when a call before it
# left a file open.
private def next_free_descriptor(path : String) : Int32
  File.open(path, &.fd)
end

describe Amber::Support::FileEncryptor do
  key = "mnDiAY4OyVjqg5u0wvpr0MoBkOGXBeYo7_ysjwsNzmw"

  describe ".read_as_string" do
    it "closes the file after one read" do
      path = File.tempname("amber-file-encryptor", ".enc")
      Amber::Support::FileEncryptor.write(path, "hello", key)
      begin
        descriptor_before = next_free_descriptor(path)
        Amber::Support::FileEncryptor.read_as_string(path, key).should eq "hello"
        next_free_descriptor(path).should eq descriptor_before
      ensure
        File.delete?(path)
      end
    end

    it "closes the file after each of several reads" do
      path = File.tempname("amber-file-encryptor", ".enc")
      Amber::Support::FileEncryptor.write(path, "hello", key)
      begin
        descriptor_before = next_free_descriptor(path)
        5.times { Amber::Support::FileEncryptor.read_as_string(path, key) }
        next_free_descriptor(path).should eq descriptor_before
      ensure
        File.delete?(path)
      end
    end
  end

  describe ".encryption_key" do
    it "closes the key file it reads" do
      path = File.tempname("amber-encryption-key")
      File.write(path, "#{key}\n")
      key_from_env = ENV[Amber::Support::ENCRYPT_ENV]?
      ENV.delete(Amber::Support::ENCRYPT_ENV)
      begin
        descriptor_before = next_free_descriptor(path)
        Amber::Support::FileEncryptor.encryption_key(path).should eq key
        next_free_descriptor(path).should eq descriptor_before
      ensure
        ENV[Amber::Support::ENCRYPT_ENV] = key_from_env
        File.delete?(path)
      end
    end
  end
end
