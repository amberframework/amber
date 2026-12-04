require "../../spec_helper"

{% skip_file unless flag?(:unix) %}

private def open_file_limits : {Int64, Int64}
  limits = LibC::Rlimit.new
  LibC.getrlimit(LibC::RLIMIT_NOFILE, pointerof(limits)).should eq 0
  # RLIM_INFINITY reads as a negative value through to_i64!.
  soft_limit = limits.rlim_cur.to_i64!
  {soft_limit < 0 ? Int64::MAX : soft_limit, limits.rlim_max.to_i64!}
end

# Runs the block, then puts the soft open file limit back as it was.
private def keeping_the_open_file_limit(&)
  limits = LibC::Rlimit.new
  LibC.getrlimit(LibC::RLIMIT_NOFILE, pointerof(limits))
  begin
    yield
  ensure
    LibAmberResource.setrlimit(LibC::RLIMIT_NOFILE, pointerof(limits))
  end
end

describe Amber::Server::RaiseOpenFileLimit do
  describe "#perform" do
    it "raises the soft limit to the files the connection limit needs" do
      keeping_the_open_file_limit do
        limits = LibC::Rlimit.new
        LibC.getrlimit(LibC::RLIMIT_NOFILE, pointerof(limits))
        limits.rlim_cur = typeof(limits.rlim_cur).new(256)
        LibAmberResource.setrlimit(LibC::RLIMIT_NOFILE, pointerof(limits)).should eq 0

        # What a generated app's 3,000 connections need.
        needed_file_count = 3_000 + Amber::Server::RaiseOpenFileLimit::FILES_BESIDES_CONNECTIONS
        Amber::Server::RaiseOpenFileLimit.new(needed_file_count).perform.should eq needed_file_count
        open_file_limits[0].should eq needed_file_count
      end
    end

    it "raises the soft limit as far as the system allows when the need is beyond it" do
      keeping_the_open_file_limit do
        limits = LibC::Rlimit.new
        LibC.getrlimit(LibC::RLIMIT_NOFILE, pointerof(limits))
        limits.rlim_cur = typeof(limits.rlim_cur).new(256)
        LibAmberResource.setrlimit(LibC::RLIMIT_NOFILE, pointerof(limits)).should eq 0

        # Above any real hard limit or kern.maxfilesperproc.
        result = Amber::Server::RaiseOpenFileLimit.new(1_000_000_000).perform
        result.should be > 256
        open_file_limits[0].should eq result
      end
    end

    it "never lowers a soft limit that already covers the need" do
      keeping_the_open_file_limit do
        soft_limit, _ = open_file_limits
        Amber::Server::RaiseOpenFileLimit.new(16).perform.should eq soft_limit
        open_file_limits[0].should eq soft_limit
      end
    end
  end
end
