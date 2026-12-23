require "../spec_helper"

# Runs the block with `TMPDIR` set to *value*, and puts the previous value back.
private def with_tmpdir(value : String, &)
  previous = ENV["TMPDIR"]?
  begin
    ENV["TMPDIR"] = value
    yield
  ensure
    ENV["TMPDIR"] = previous
  end
end

# Makes a folder below `/tmp` whose path is *bytes* long, sets `TMPDIR` to it
# for the block, and removes it afterward.
private def with_tmpdir_of_length(bytes : UInt8, &)
  prefix = "/tmp/amber-tmpdir-#{Random::Secure.hex(8)}-"
  path = prefix + "d" * (bytes - prefix.bytesize)
  Dir.mkdir(path, 0o700)
  begin
    with_tmpdir(path) { yield path }
  ensure
    FileUtils.rm_rf(path)
  end
end

private LIMIT = ShortSocketDirectoryHelper::LONGEST_BASE_DIRECTORY_BYTES

describe ShortSocketDirectoryHelper do
  describe "#with_short_socket_directory" do
    it "yields a folder only its owner may use and removes it with its contents" do
      yielded = ""
      with_short_socket_directory do |directory|
        yielded = directory
        File.info(directory).permissions.value.should eq 0o700
        File.write(File.join(directory, "left-behind"), "")
      end

      File.exists?(yielded).should be_false
    end

    it "removes the folder when the block raises" do
      yielded = ""
      expect_raises(RuntimeError, "the block failed") do
        with_short_socket_directory do |directory|
          yielded = directory
          raise RuntimeError.new("the block failed")
        end
      end

      File.exists?(yielded).should be_false
    end

    it "yields an absolute folder when TMPDIR is relative" do
      with_tmpdir(".") do
        with_short_socket_directory do |directory|
          Path[directory].absolute?.should be_true
          File.symlink(File.join(directory, "target"), File.join(directory, "link"))
          File.write(File.join(directory, "link"), "through the link")
          File.read(File.join(directory, "target")).should eq "through the link"
        end
      end
    end

    context "at the boundary: a TMPDIR of 60 bytes" do
      it "makes the folder below TMPDIR" do
        with_tmpdir_of_length(LIMIT) do |temporary_directory|
          with_short_socket_directory do |directory|
            File.dirname(directory).should eq temporary_directory
          end
        end
      end
    end

    context "just past the boundary: a TMPDIR of 61 bytes" do
      it "makes the folder below /tmp" do
        with_tmpdir_of_length(LIMIT + 1_u8) do
          with_short_socket_directory do |directory|
            File.dirname(directory).should eq "/tmp"
          end
        end
      end
    end
  end
end
