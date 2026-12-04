module Amber::HTTP2
  # Finished `StreamResponse`s kept for the next requests of every HTTP/2
  # connection of one server.
  #
  # HTTP/1.1 reuses one response, and so one output buffer, for every
  # request on a connection; an HTTP/2 connection runs many requests at
  # once, so each needs its own. Building one per request would allocate a
  # fresh output buffer (`IO::DEFAULT_BUFFER_SIZE`) each time and keep the
  # garbage collector busy; the pool hands back responses whose buffers are
  # already allocated. It holds at most *capacity* idle responses: about
  # the peak number of requests in flight at once, never more.
  class ResponsePool
    DEFAULT_CAPACITY = 1024

    @lock = Mutex.new
    @list_of_idle_responses = [] of StreamResponse

    def initialize(@capacity : Int32 = DEFAULT_CAPACITY)
    end

    # Returns a response for *stream*: an idle one, cleared, or a new one.
    def take(stream : Stream) : StreamResponse
      if response = @lock.synchronize { @list_of_idle_responses.pop? }
        response.attach(stream)
        response
      else
        StreamResponse.new(stream)
      end
    end

    # Keeps *response*, whose request is finished, for a later stream.
    def give_back(response : StreamResponse) : Nil
      @lock.synchronize do
        @list_of_idle_responses << response if @list_of_idle_responses.size < @capacity
      end
    end

    # Returns how many idle responses the pool holds.
    def idle_count : Int32
      @lock.synchronize { @list_of_idle_responses.size }
    end
  end
end
