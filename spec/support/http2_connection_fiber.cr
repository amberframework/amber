# Gives each accepted connection its own fiber. A variable in a while loop
# would be shared by every fiber the listener starts.
module HTTP2ConnectionFiber
  # Starts *connection* and signals *performed* after it finishes, when given.
  def self.start(connection : Amber::HTTP2::ServeConnection, fiber_name : String, performed : Channel(Nil)? = nil) : Nil
    spawn(name: fiber_name) do
      connection.perform
      performed.try &.send(nil)
    end
  end
end
