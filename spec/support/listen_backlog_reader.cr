require "socket"

{% if flag?(:darwin) %}
  # netstat can return success with empty output under the macOS 27.2 test
  # runner. Query the open descriptor in this process through the SDK instead.
  @[Link(ldflags: %("#{__DIR__}/darwin_listen_backlog.c"))]
  lib LibAmberTestListener
    fun read = amber_test_listen_backlog(fd : LibC::Int, backlog : UInt16*) : Bool
  end
{% end %}

# Reads what the kernel applied to a live test listener, including any cap.
module ListenBacklogReader
  # Returns the queue limit, or nil when the listener cannot be observed.
  def self.backlog_of(listener : TCPServer) : UInt16?
    return if listener.closed?

    {% if flag?(:darwin) %}
      if LibAmberTestListener.read(listener.fd, out backlog)
        backlog
      end
    {% elsif flag?(:linux) %}
      port = listener.local_address.port
      output = run(Process.find_executable("ss") || "/usr/bin/ss", ["-H", "-ltn", "sport = :#{port}"])
      output.each_line do |line|
        list_of_columns = line.split
        # State, Recv-Q, Send-Q (the backlog of a listening socket), local address.
        return list_of_columns[2].to_u16? if list_of_columns.size >= 4 && list_of_columns[3].ends_with?(":#{port}")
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
