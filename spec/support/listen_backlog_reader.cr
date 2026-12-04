# Reads the listen backlog the kernel holds for a TCP port on 127.0.0.1, as
# the operating system reports it: `netstat -Lan` (maxqlen) on macOS and
# `ss -ltn` (Send-Q) on Linux. Returns nil where neither tool reports it.
# netstat and sysctl live in /usr/sbin, which a job runner's PATH can leave out.
#
# The kernel caps a backlog at `kern.ipc.somaxconn` (macOS, 128 by default)
# or `net.core.somaxconn` (Linux), so specs ask for a backlog below 128.
module ListenBacklogReader
  def self.backlog_of_port(port : Int32) : Int32?
    {% if flag?(:darwin) %}
      output = run("/usr/sbin/netstat", ["-Lan", "-p", "tcp"])
      output.each_line do |line|
        queue_sizes, _, local_address = line.strip.partition(/\s+/)
        next unless local_address.strip == "127.0.0.1.#{port}"

        return queue_sizes.split('/').last.to_i?
      end
      nil
    {% elsif flag?(:linux) %}
      output = run(Process.find_executable("ss") || "/usr/bin/ss", ["-H", "-ltn", "sport = :#{port}"])
      output.each_line do |line|
        list_of_columns = line.split
        # State, Recv-Q, Send-Q (the backlog of a listening socket), local address.
        return list_of_columns[2].to_i? if list_of_columns.size >= 4 && list_of_columns[3].ends_with?(":#{port}")
      end
      nil
    {% else %}
      nil
    {% end %}
  end

  # The kernel's cap on a listen backlog: `kern.ipc.somaxconn` on macOS,
  # `net.core.somaxconn` on Linux. Returns nil where it cannot be read.
  def self.somaxconn : Int32?
    {% if flag?(:darwin) %}
      run("/usr/sbin/sysctl", ["-n", "kern.ipc.somaxconn"]).strip.to_i?
    {% elsif flag?(:linux) %}
      File.read("/proc/sys/net/core/somaxconn").strip.to_i?
    {% else %}
      nil
    {% end %}
  rescue File::NotFoundError | IO::Error
    nil
  end

  private def self.run(command : String, list_of_arguments : Array(String)) : String
    output = IO::Memory.new
    Process.run(command, list_of_arguments, output: output, error: Process::Redirect::Close)
    output.to_s
  rescue File::NotFoundError | IO::Error
    ""
  end
end
