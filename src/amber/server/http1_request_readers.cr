require "./http1_shutdown"
require "./request_head_io"

module Amber
  # Owns the readers waiting for HTTP/1 request heads.
  class Server
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # :nodoc:
      # Registers once per connection. Readers publish their waiting state
      # atomically, so requests on different connections share no read lock.
      # Only the flag reaches a response that a handler might retain.
      class HTTP1RequestReaders
        # The shutdown decision shared with response writers.
        getter shutdown = HTTP1Shutdown.new

        @lock = Mutex.new
        @reader_by_id = {} of UInt64 => RequestHeadIO

        # Returns whether every HTTP/1 reader has finished or handed off.
        def empty? : Bool
          @lock.synchronize { @reader_by_id.empty? }
        end

        # Registers a connection before its first read unless shutdown won.
        def register(reader : RequestHeadIO) : Bool
          @lock.synchronize do
            return false if @shutdown.requested?
            @reader_by_id[reader.object_id] = reader
          end
          true
        end

        # Releases a finished or upgraded connection.
        def unregister(reader : RequestHeadIO) : Nil
          @lock.synchronize { @reader_by_id.delete(reader.object_id) }
        end

        # Stops new reads and wakes blocked readers outside the registry lock.
        # Active handlers can finish their responses before their sockets close.
        def close : Nil
          readers = @lock.synchronize do
            return if @shutdown.requested?
            @shutdown.request
            @reader_by_id.values
          end
          readers.each(&.interrupt_head_read)
        end
      end
    {% end %}
  end
end
