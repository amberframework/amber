{% if flag?(:unix) %}
  lib LibAmberResource
    # `setrlimit(2)`; Crystal's `LibC` binds only `getrlimit`.
    fun setrlimit(resource : LibC::Int, rlim : LibC::Rlimit*) : LibC::Int

    {% if flag?(:darwin) %}
      # `sysctlbyname(3)`, to read `kern.maxfilesperproc`.
      fun sysctlbyname(name : LibC::Char*, oldp : Void*, oldlenp : LibC::SizeT*, newp : Void*, newlen : LibC::SizeT) : LibC::Int
    {% end %}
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
      # soft limit rises to the hard limit (on macOS, to
      # `kern.maxfilesperproc` when the system refuses more; when every
      # attempt fails, it stays as it was), and the result is below
      # *needed_file_count*: the caller decides what to do about the shortfall
      # (`Amber::Server#effective_max_connections` logs it once).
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
          return wanted_limit if raise_soft_limit_to?(limits, wanted_limit)

          # macOS reports an unlimited hard limit but refuses a soft limit
          # above kern.maxfilesperproc; try that ceiling before giving up.
          if (ceiling = largest_open_file_count_per_process) && ceiling > soft_limit && ceiling < wanted_limit
            return ceiling if raise_soft_limit_to?(limits, ceiling)
          end
          soft_limit
        {% else %}
          -1_i64
        {% end %}
      end

      {% if flag?(:unix) %}
        private def raise_soft_limit_to?(limits : LibC::Rlimit, soft_limit : Int64) : Bool
          limits.rlim_cur = typeof(limits.rlim_cur).new(soft_limit)
          LibAmberResource.setrlimit(LibC::RLIMIT_NOFILE, pointerof(limits)) == 0
        end
      {% end %}

      # `kern.maxfilesperproc` on macOS; nil elsewhere or when unreadable.
      private def largest_open_file_count_per_process : Int64?
        {% if flag?(:darwin) %}
          value = 0_i32
          size = LibC::SizeT.new(sizeof(Int32))
          return nil unless LibAmberResource.sysctlbyname("kern.maxfilesperproc", pointerof(value).as(Void*), pointerof(size), Pointer(Void).null, 0) == 0
          value.to_i64
        {% else %}
          nil
        {% end %}
      end
    end
  end
end
