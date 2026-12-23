require "file_utils"

module ShortSocketDirectoryHelper
  # A UNIX socket path holds at most 103 bytes on macOS. Below a base folder
  # come 13 bytes of `/ac-<8 hex digits>/` and then the socket name, at most
  # 18 bytes in these specs, so a base of up to 72 bytes would fit. The limit
  # here is 60, which leaves 12 bytes of margin for longer names.
  LONGEST_BASE_DIRECTORY_BYTES = 60_u8

  # Makes a new folder with a short path for the block's UNIX sockets, and
  # removes it with everything in it after the block. The block gets the
  # folder's absolute path, so a symlink to a path inside it resolves even
  # when `TMPDIR` is relative. The folder is below `Dir.tempdir`, or below
  # `/tmp` when the absolute path of `Dir.tempdir` is longer than
  # `LONGEST_BASE_DIRECTORY_BYTES`.
  def with_short_socket_directory(& : String -> _) : Nil
    temporary_directory = File.expand_path(Dir.tempdir)
    base_directory = temporary_directory.bytesize > LONGEST_BASE_DIRECTORY_BYTES ? "/tmp" : temporary_directory
    directory = File.join(base_directory, "ac-#{Random::Secure.hex(4)}")
    Dir.mkdir(directory, 0o700)
    begin
      yield directory
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end
