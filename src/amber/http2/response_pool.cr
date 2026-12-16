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
  # With request slots off, every pooled output owns a heap lease with the
  # same lease word as a request slot (design AC12, section 3.5). `#take`
  # binds it under a new generation, which the request's `OutputHandle`
  # enters for every call; `#give_back` releases that generation and pools
  # the output only when no write of the request is still in flight, so a
  # fiber of a finished request that resumes later never writes into the
  # next request's stream. With request slots on, the server does not use
  # the pool: every stream gets a fresh `StreamResponse::SlotStreamOutput`.
  #
  # Each connection also keeps the output of its last cleanly finished
  # request as a spare for its next one (`ServeConnection#take_response`),
  # which skips this pool's lock. The spare is an output like the pooled
  # ones, bound under a new generation by the request that takes it, and it
  # comes back here when the connection ends (`#give_back_output`).
  class ResponsePool
    DEFAULT_CAPACITY = 1_024_u16

    # Each pooled output's buffer size.
    getter buffer_bytesize : UInt32

    @lock = Mutex.new
    @list_of_idle_outputs = [] of StreamResponse::PooledStreamOutput

    # How many idle outputs the pool keeps at most.
    getter capacity : UInt16

    # *buffer_bytesize* runs from `Amber::Server::RequestSlotPool::MIN_BUFFER_BYTESIZE`
    # to `MAX_BUFFER_BYTESIZE`; anything else raises `ArgumentError`.
    def initialize(@capacity : UInt16 = DEFAULT_CAPACITY, @buffer_bytesize : UInt32 = Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE)
      Amber::Server::RequestSlotPool.buffer_bytesize_within_range(@buffer_bytesize)
    end

    # Returns a new response for *stream*, around an idle output when the
    # pool holds one whose lease binds; an output whose lease does not bind
    # is dropped and a new one made.
    def take(stream : Stream) : StreamResponse
      output = @lock.synchronize { @list_of_idle_outputs.pop? }
      generation = output ? output.bind_for(stream) : nil
      unless output && generation
        output = StreamResponse::PooledStreamOutput.new(stream, @buffer_bytesize)
        generation = output.bind_for(stream)
        raise Amber::Server::RequestSlotLease::StateError.new("A new pooled output's lease did not bind") unless generation
      end
      StreamResponse.new(stream, output, output.lease, generation)
    end

    # Retires *response*, whose request is finished, and keeps its output
    # for a later request when its lease went back with no write in
    # flight. An output with a write still in flight is left to the
    # collector. *response* keeps a closed output. Returns `true` when no
    # write of the request was in flight at the release, and for a response
    # already retired.
    def give_back(response : StreamResponse) : Bool
      retired = response.retire
      return true unless retired
      output, released_cleanly = retired
      give_back_output(output) if released_cleanly && output.is_a?(StreamResponse::PooledStreamOutput)
      released_cleanly
    end

    # Keeps *output*, whose lease its last request released with no write in
    # flight (`StreamResponse#retire`), for a later request, unless the pool
    # is full.
    def give_back_output(output : StreamResponse::PooledStreamOutput) : Nil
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
