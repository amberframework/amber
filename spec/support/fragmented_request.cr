require "../../src/amber/router/parsers/chained_reader"

# ChainedReader supplies the stdlib read contract, including read_utf8.
class FragmentedRequest < Amber::Router::Parsers::ChainedReader
  # Uses a first fragment no longer than the supplied request.
  def initialize(raw : String, first_size : UInt8, @can_peek : Bool = true)
    raise ArgumentError.new("First fragment exceeds request size") if first_size > raw.bytesize
    bytes = raw.to_slice
    @first = IO::Memory.new(bytes[0, first_size], false)
    @rest = IO::Memory.new(bytes[first_size..], false)
    super([@first, @rest] of IO)
  end

  # Reports the current fragment without advancing the input.
  def peek : Bytes?
    return unless @can_peek
    bytes = @first.peek
    bytes.empty? ? @rest.peek : bytes
  end
end
