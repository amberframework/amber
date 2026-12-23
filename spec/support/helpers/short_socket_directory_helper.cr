require "file_utils"

module ShortSocketDirectoryHelper
  # A UNIX socket path holds at most 103 bytes on macOS. A `TMPDIR` longer
  # than this leaves too little of them for the folder and the socket name.
  LONGEST_USABLE_TEMPDIR_BYTES = 60

  # Makes a new folder with a short path for the block's UNIX sockets, and
  # removes it with everything in it after the block. The folder is below
  # `Dir.tempdir`, or below `/tmp` when `Dir.tempdir` is long.
  def with_short_socket_directory(& : String -> _) : Nil
    base_directory = Dir.tempdir.bytesize > LONGEST_USABLE_TEMPDIR_BYTES ? "/tmp" : Dir.tempdir
    directory = File.join(base_directory, "ac-#{Random::Secure.hex(4)}")
    Dir.mkdir(directory, 0o700)
    begin
      yield directory
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end
