require "beryl"

# Signals the exact peek after the first response. All handshake, record
# handling and socket reads still run through the real Beryl server.
class ObservedTLSRequestSocket < ::Beryl::TLS::Socket::Server
  # Closed when the reader asks Beryl for the next request.
  getter waiting : Channel(Nil) = Channel(Nil).new

  @observe_next_head = false

  # Arms the signal from inside the first handler.
  def observe_next_head : Nil
    @observe_next_head = true
  end

  # Waits for real TLS data after announcing the selected read.
  def peek : Bytes
    if @observe_next_head
      @observe_next_head = false
      @waiting.close
    end
    super
  end
end
