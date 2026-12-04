{% if flag?(:unix) %}
  lib LibAmberResource
    # `setrlimit(2)`; Crystal's `LibC` binds only `getrlimit`.
    fun setrlimit(resource : LibC::Int, rlim : LibC::Rlimit*) : LibC::Int
  end
{% end %}

module Amber
  class Server
    # Raises the process's soft limit on open files to cover
    # `server.max_connections`, before the server binds.
    #
    # Each connection is a file descriptor. A service started by systemd gets
    # a soft limit of 1,024, so without this a server allowed 3,000
    # connections would fail its 1,000th accept with "Too many open files".
    # The hard limit (524,288 under systemd) is left as it is, and the soft
    # limit never goes above it or down.
    #
    # ```
    # Amber::Server::RaiseOpenFileLimit.new(needed_file_count: 3_256).perform # => 3256 or more
    # ```
    struct RaiseOpenFileLimit
      # Files a server keeps open besides its connections: listeners, log
      # files, database connections, the files it serves.
      FILES_BESIDES_CONNECTIONS = 256

      getter needed_file_count : Int64

      def initialize(needed_file_count : Int)
        @needed_file_count = needed_file_count.to_i64
      end

      # Returns the soft limit afterward, or -1 where the platform has no
      # such limit. When the hard limit is below *needed_file_count*, the
      # soft limit rises to the hard limit and a warning names the shortfall.
      def perform : Int64
        {% if flag?(:unix) %}
          limits = LibC::Rlimit.new
          return -1_i64 unless LibC.getrlimit(LibC::RLIMIT_NOFILE, pointerof(limits)) == 0

          soft_limit = limits.rlim_cur.to_i64!
          hard_limit = limits.rlim_max.to_i64!
          # RLIM_INFINITY reads as a negative or huge value; either way there
          # is no hard ceiling below the need.
          soft_limit = Int64::MAX if soft_limit < 0
          hard_limit = Int64::MAX if hard_limit < 0
          return soft_limit if soft_limit >= needed_file_count

          wanted_limit = {needed_file_count, hard_limit}.min
          limits.rlim_cur = typeof(limits.rlim_cur).new(wanted_limit)
          unless LibAmberResource.setrlimit(LibC::RLIMIT_NOFILE, pointerof(limits)) == 0
            Log.warn { "Could not raise the open file limit from #{soft_limit} to #{wanted_limit} for server.max_connections: #{Errno.value.message}" }
            return soft_limit
          end
          if wanted_limit < needed_file_count
            Log.warn { "The open file limit is #{wanted_limit}, below the #{needed_file_count} server.max_connections needs; raise LimitNOFILE" }
          end
          wanted_limit
        {% else %}
          -1_i64
        {% end %}
      end
    end
  end
end
