module Amber::HTTP2
  # Response outputs, with their buffers, kept for the next requests of
  # every HTTP/2 connection of one server.
  #
  # HTTP/1.1 reuses one response, and so one output buffer, for every
  # request on a connection; an HTTP/2 connection runs many requests at
  # once, so each needs its own. Allocating a fresh output buffer
  # (`IO::DEFAULT_BUFFER_SIZE`) per request would keep the garbage collector
  # busy, so the pool keeps the outputs of finished requests, buffers
  # included. It holds at most *capacity* idle outputs: about the peak
  # number of requests in flight at once, never more. One pool serves every
  # connection of a server, so the idle buffers stay within *capacity*
  # however many connections are open.
  #
  # Every request gets a new `StreamResponse` and `OutputHandle` around a
  # pooled output. When the request is done the output comes back and the
  # response is left with a closed one, so a handler that kept the response
  # cannot write into, or set headers or cookies on, a later request's
  # response, and an idle output keeps no response, connection, socket or
  # protocol core alive.
  #
  # Each connection also keeps the output of its last finished request as
  # a spare for its next one (`ServeConnection#take_response`), which skips
  # this pool's lock. That spare is an output like the pooled ones: the
  # request that takes it still gets its own response and handle, and the
  # spare comes back here when the connection ends.
  class ResponsePool
    DEFAULT_CAPACITY = 1024

    @lock = Mutex.new
    @list_of_idle_outputs = [] of StreamResponse::StreamOutput

    def initialize(@capacity : Int32 = DEFAULT_CAPACITY)
    end

    # Returns a new response for *stream*, around an idle output when the
    # pool holds one.
    def take(stream : Stream) : StreamResponse
      output = @lock.synchronize { @list_of_idle_outputs.pop? }
      if output
        output.attach(stream)
      else
        output = StreamResponse::StreamOutput.new(stream)
      end
      StreamResponse.new(stream, output)
    end

    # Takes back the output of *response*, whose request is finished, for
    # a later request. *response* keeps a closed output.
    def give_back(response : StreamResponse) : Nil
      output = response.release_output
      give_back_output(output) if output
    end

    # Keeps *output*, already released by its response
    # (`StreamResponse#release_output`), for a later request, unless the
    # pool is full.
    def give_back_output(output : StreamResponse::StreamOutput) : Nil
      @lock.synchronize do
        @list_of_idle_outputs << output if @list_of_idle_outputs.size < @capacity
      end
    end

    # Returns how many idle outputs the pool holds.
    def idle_count : Int32
      @lock.synchronize { @list_of_idle_outputs.size }
    end
  end
end
