require "socket"

{% if flag?(:darwin) %}
  # netstat can return success with empty output under the macOS 27.2 test
  # runner. Query the open descriptor in this process through the SDK instead.
  @[Link(ldflags: %("#{__DIR__}/darwin_listen_backlog.c"))]
  lib LibAmberTestListener
    fun read = amber_test_listen_backlog(fd : LibC::Int, backlog : Int16*) : Bool
  end
{% elsif flag?(:linux) %}
  @[Link(ldflags: %("#{__DIR__}/linux_listen_state.c"))]
  lib LibAmberTestListener
    fun listening = amber_test_is_listening(fd : LibC::Int) : Bool
  end
{% end %}

# Reads what the kernel applied to a live test listener, including any cap.
module ListenBacklogReader
  # Returns the queue limit, or nil when the listener cannot be observed.
  def self.backlog_of(listener : TCPServer) : UInt16?
    return if listener.closed?

    {% if flag?(:darwin) %}
      if LibAmberTestListener.read(listener.fd, out backlog)
        darwin_backlog(backlog)
      end
    {% elsif flag?(:linux) %}
      # A bound SO_REUSEPORT socket and a listening one can share the
      # endpoint while only the latter has a row in ss.
      return unless LibAmberTestListener.listening(listener.fd)
      address = listener.local_address
      port = address.port.to_u16
      output = command_output(Process.find_executable("ss") || "/usr/bin/ss", ["-H", "-ltn", "sport = :#{port}"])
      return if listener.closed?
      linux_backlog(output, address)
    {% else %}
      nil
    {% end %}
  end

  # Rejects negative values of the SDK's signed soi_qlimit before converting
  # the nonnegative range to the queue type shared by both readers.
  def self.darwin_backlog(limit : Int16) : UInt16?
    limit.to_u16 if limit >= 0_i16
  end

  # Returns Send-Q for a single matching LISTEN row. The sport filter can
  # match other interfaces or several sockets sharing the same endpoint.
  def self.linux_backlog(output : String, address : Socket::IPAddress) : UInt16?
    endpoint = address.to_s
    backlog = nil
    output.each_line do |line|
      list_of_columns = line.split
      # State, Recv-Q, Send-Q, local endpoint, peer endpoint.
      next if list_of_columns.empty?
      # An incomplete row could be a second match for this listener.
      return if list_of_columns.size < 5 || list_of_columns[0] != "LISTEN"
      next unless list_of_columns[3] == endpoint
      return if backlog
      queue = list_of_columns[2]
      queue.each_byte do |byte|
        return unless byte.unsafe_chr.ascii_number?
      end
      backlog = queue.to_u16? || return
    end
    backlog
  end

  # The kernel's cap on a listen backlog: `kern.ipc.somaxconn` on macOS,
  # `net.core.somaxconn` on Linux. Returns nil where it cannot be read.
  def self.somaxconn : Int32?
    {% if flag?(:darwin) %}
      command_output("/usr/sbin/sysctl", ["-n", "kern.ipc.somaxconn"]).strip.to_i?
    {% elsif flag?(:linux) %}
      File.read("/proc/sys/net/core/somaxconn").strip.to_i?
    {% else %}
      nil
    {% end %}
  rescue File::NotFoundError | IO::Error
    nil
  end

  # Keeps output only from a successful observation. An unavailable command
  # or an unsuccessful exit leaves the caller with an empty result.
  def self.command_output(command : String, list_of_arguments : Array(String)) : String
    output = IO::Memory.new
    status = Process.run(command, list_of_arguments, output: output, error: Process::Redirect::Close)
    status.success? ? output.to_s : ""
  rescue File::NotFoundError | IO::Error
    ""
  end
end
