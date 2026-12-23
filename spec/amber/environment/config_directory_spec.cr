require "file_utils"
require "../../spec_helper"

private def not_readable_message(value : String) : String
  "AMBER_ROOT is #{value.inspect}, which is not a directory this process can enter and read. " \
  "Set AMBER_ROOT to the application's root directory (the one that holds config/environments), " \
  "or unset it to look in the working directory."
end

private def with_directory(& : String ->) : Nil
  directory = File.tempname("amber-root")
  Dir.mkdir_p(directory)
  begin
    yield directory
  ensure
    File.chmod(directory, 0o755)
    FileUtils.rm_rf(directory)
  end
end

describe Amber::Environment do
  describe ".config_directory" do
    it "is <AMBER_ROOT>/config/environments for a readable directory (#2129)" do
      with_directory do |directory|
        Amber::Environment.config_directory(directory).should eq(File.join(File.expand_path(directory), "config", "environments"))
      end
    end

    context "at the boundary: AMBER_ROOT unset or a directory the process can enter and read (#2129, #2230)" do
      it "is the working directory's config/environments when AMBER_ROOT is unset" do
        Amber::Environment.config_directory(nil).should eq("./config/environments/")
      end

      it "accepts a directory with only read and search permission (mode 0500)" do
        with_directory do |directory|
          File.chmod(directory, 0o500)
          Amber::Environment.config_directory(directory).should eq(File.join(File.expand_path(directory), "config", "environments"))
        end
      end

      it "expands a relative AMBER_ROOT against the working directory" do
        Amber::Environment.config_directory(".").should eq(File.join(Dir.current, "config", "environments"))
      end
    end

    context "just past the boundary: AMBER_ROOT set but not a directory the process can enter and read (#2129, #2230)" do
      it "refuses an empty AMBER_ROOT" do
        expect_raises(Amber::Exceptions::AmberRootNotReadable, not_readable_message("")) do
          Amber::Environment.config_directory("")
        end
      end

      it "refuses an AMBER_ROOT that does not exist" do
        with_directory do |directory|
          missing = File.join(directory, "missing")
          expect_raises(Amber::Exceptions::AmberRootNotReadable, not_readable_message(missing)) do
            Amber::Environment.config_directory(missing)
          end
        end
      end

      it "refuses an AMBER_ROOT that is a regular file" do
        with_directory do |directory|
          file = File.join(directory, "file")
          File.write(file, "")
          expect_raises(Amber::Exceptions::AmberRootNotReadable, not_readable_message(file)) do
            Amber::Environment.config_directory(file)
          end
        end
      end

      it "refuses an AMBER_ROOT directory without read permission" do
        with_directory do |directory|
          File.chmod(directory, 0o000)
          pending!("running as a user that can read mode 000 directories") if File::Info.readable?(directory)
          expect_raises(Amber::Exceptions::AmberRootNotReadable, not_readable_message(directory)) do
            Amber::Environment.config_directory(directory)
          end
        end
      end

      it "refuses an AMBER_ROOT directory the process can read but not enter (mode 0444)" do
        with_directory do |directory|
          File.chmod(directory, 0o444)
          pending!("running as a user that can enter mode 0444 directories") if File::Info.executable?(directory)
          expect_raises(Amber::Exceptions::AmberRootNotReadable, not_readable_message(directory)) do
            Amber::Environment.config_directory(directory)
          end
        end
      end

      it "refuses an AMBER_ROOT directory the process can enter but not read (mode 0111)" do
        with_directory do |directory|
          File.chmod(directory, 0o111)
          pending!("running as a user that can read mode 0111 directories") if File::Info.readable?(directory)
          expect_raises(Amber::Exceptions::AmberRootNotReadable, not_readable_message(directory)) do
            Amber::Environment.config_directory(directory)
          end
        end
      end

      it "refuses an AMBER_ROOT under a parent directory the process may not search" do
        with_directory do |directory|
          root = File.join(directory, "app")
          Dir.mkdir(root)
          File.chmod(directory, 0o000)
          pending!("running as a user that can search mode 000 directories") if File::Info.readable?(directory)
          expect_raises(Amber::Exceptions::AmberRootNotReadable, not_readable_message(root)) do
            Amber::Environment.config_directory(root)
          end
        end
      end

      it "refuses an AMBER_ROOT that is a symlink loop" do
        with_directory do |directory|
          first = File.join(directory, "loop1")
          second = File.join(directory, "loop2")
          File.symlink(second, first)
          File.symlink(first, second)
          expect_raises(Amber::Exceptions::AmberRootNotReadable, not_readable_message(first)) do
            Amber::Environment.config_directory(first)
          end
        end
      end

      it "raises a ConfigurationError, so a caller rescuing configuration errors sees it" do
        error = expect_raises(Amber::Exceptions::ConfigurationError, not_readable_message("")) do
          Amber::Environment.config_directory("")
        end
        error.list_of_errors.should eq([not_readable_message("")])
      end
    end
  end
end
