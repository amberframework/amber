require "socket"

# Signals the second head read either just before blocking in the kernel
# or with a complete request already buffered. Both handoffs are explicit.
class ObservedRequestSocket < TCPSocket
  # Signals the selected read to the test fiber.
  getter reached : Channel(Nil) = Channel(Nil).new(1)

  # Closing this channel lets a buffered peek return.
  getter resume : Channel(Nil) = Channel(Nil).new(1)
  @armed = false
  @hold_buffer = false

  # Selects the next peek, after the first handler has run.
  def observe_next_head(hold_buffer : Bool) : Nil
    @hold_buffer = hold_buffer
    @armed = true
  end

  # Exposes the real socket buffer once the test has selected the timing.
  def peek : Bytes
    return super unless @armed
    @armed = false
    if @hold_buffer
      bytes = super
      @reached.send(nil)
      @resume.receive?
      bytes
    else
      @reached.send(nil)
      super
    end
  end
end
