# Reads one byte from *client* and reports whether the server closed the
# transport. Two outcomes count: end of stream (the server closed with
# nothing unread), or a connection reset (the server closed with bytes it
# had not read, as with a lone `P` of the HTTP/2 preface, and Linux answers
# with RST). A byte, a read timeout or any other error is not a close: the
# byte returns false, and the errors propagate.
def server_closed_transport?(client : IO) : Bool
  client.read_byte.nil?
rescue error : IO::Error
  raise error unless error.message.to_s.includes?("Connection reset by peer")
  true
end
