# Exposes just the first fragment, then the rest of a peekable stream.
# Can also simulate a stream that exposes fragments only through reads.
class FragmentedRequest < IO
  # Uses a first fragment no longer than the supplied request.
  def initialize(raw : String, @first_size : UInt8, @can_peek : Bool = true)
    @input = IO::Memory.new(raw)
  end

  # Reports the current fragment without advancing the input.
  def peek : Bytes?
    return unless @can_peek
    bytes = @input.peek
    @input.pos.zero? && bytes.size > @first_size ? bytes[0, @first_size] : bytes
  end

  # Reads the current fragment before advancing to the rest of the request.
  def read(slice : Bytes) : Int32
    if @input.pos.zero? && !@first_size.zero? && slice.size > @first_size
      slice = slice[0, @first_size]
    end
    @input.read(slice)
  end

  # Rejects writes on the request side of the connection.
  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Read-only request input")
  end
end
