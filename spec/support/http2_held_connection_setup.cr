require "socket"
require "http/server"

# Lets a spec put requests at an exact instant of their request timeout.
struct Amber::HTTP2::Client::RequestClock
  # The instant every request clock reads while it is set; nil lets time run.
  class_property spec_instant : Time::Instant? = nil
  # How many times a wait asked whether the request timeout has passed.
  class_property spec_count_of_expiry_checks : UInt32 = 0_u32

  # Called with each wait a clock chooses, before the stretch below.
  class_property spec_as_it_chooses_a_wait : Proc(Phase, Time::Span, Nil)? = nil

  # A socket waits in real time, so while the clock is held it gets 5 s for
  # its wait whatever the held clock has left, as long as that is not zero.
  def next_wait(phase : Phase = Phase::SendingRequest) : Time::Span
    wait = previous_def
    RequestClock.spec_as_it_chooses_a_wait.try &.call(phase, wait)
    RequestClock.spec_instant && wait.positive? ? Math.max(wait, 5.seconds) : wait
  end

  def expired? : Bool
    has_expired = previous_def
    RequestClock.spec_count_of_expiry_checks &+= 1_u32
    has_expired
  end

  private def now : Time::Instant
    RequestClock.spec_instant || previous_def
  end
end

# Lets a spec see the socket of a dial and act at the moment the dial
# finishes: a fiber the callback wakes runs before the requests that wait
# for the dial.
class Amber::HTTP2::Client::PendingDial
  property spec_as_it_finishes : Proc(Nil)? = nil
  # The socket the dial used last, also once the dial has let go of it.
  getter spec_last_socket : UpstreamSocket? = nil

  def spec_has_a_socket? : Bool
    !spec_last_socket.nil?
  end

  # Whether `stop_opening` would still reach a socket.
  def spec_holds_a_socket? : Bool
    @socket_lock.synchronize { !@socket.nil? }
  end

  def spec_has_an_open_socket? : Bool
    socket = spec_last_socket
    socket ? !socket.closed? : false
  end

  def hold(socket : UpstreamSocket) : Nil
    @spec_last_socket = socket
    previous_def
  end

  def open(transport : Connection | HTTP1Session) : Bool
    call_spec_as_it_finishes
    previous_def
  end

  def fail(failure : Exception) : Nil
    call_spec_as_it_finishes
    previous_def
  end

  private def call_spec_as_it_finishes : Nil
    if callback = spec_as_it_finishes
      callback.call
    end
  end
end

# Lets a spec follow the dials of a client, hold one that has no socket yet
# or whose connection is open and not recorded yet, and make one fail.
class Amber::HTTP2::Client
  getter spec_list_of_dials = [] of PendingDial
  getter spec_count_of_ended_dials : UInt32 = 0_u32
  property spec_as_dials_finish : Proc(Nil)? = nil
  property spec_dial_failure : Exception? = nil
  property? spec_holds_new_dials = false
  property? spec_holds_opened_dials = false
  # The connection the last dial held by `spec_holds_opened_dials` had opened.
  @spec_held_transport : Connection | HTTP1Session | Nil = nil
  getter spec_held_dial_channel = Channel(Nil).new(1)
  getter spec_released_dial_channel = Channel(Nil).new(1)

  # Lets the client know the server speaks HTTP/1.1, as after a first
  # request, so each dial counts toward `max_http1_connections`.
  def spec_know_http1_1 : Nil
    @connection_lock.synchronize { @protocol = Protocol::HTTP1_1 }
  end

  # Whether the connection of the held dial would still take a request; a
  # closed one takes none.
  def spec_held_transport_takes_requests? : Bool
    held_transport = @spec_held_transport
    raise "no opened dial was held" unless held_transport
    held_transport.is_a?(Connection) ? held_transport.accepting_streams? : held_transport.usable?
  end

  def spec_count_of_callers : UInt32
    @connection_lock.synchronize { spec_list_of_dials.sum(0_u32, &.count_of_callers) }
  end

  # What the client holds: dials started, requests waiting for one, dials
  # counted toward the cap, whether later requests would join one, dials
  # with an open socket, and HTTP/1.1 sessions busy and idle. Without
  # *shows_open_sockets* it leaves the open sockets out: the dial's fiber
  # closes its socket some time after the last request has left.
  def spec_connection_state(*, shows_open_sockets : Bool = true) : String
    callers = spec_count_of_callers
    open_sockets = shows_open_sockets ? " open_sockets=#{spec_list_of_dials.count(&.spec_has_an_open_socket?)}" : ""
    @connection_lock.synchronize do
      "dials=#{spec_list_of_dials.size} callers=#{callers} counted=#{@http1_dial_count} " \
      "joinable=#{!@pending_dial.nil?}#{open_sockets} " \
      "busy=#{@list_of_busy_sessions.size} idle=#{@list_of_idle_sessions.size}"
    end
  end

  private def start_dial(dial : PendingDial, settings : SettingsSnapshot) : Nil
    dial.spec_as_it_finishes = spec_as_dials_finish
    spec_list_of_dials << dial
    previous_def
  end

  private def run_dial(dial : PendingDial, settings : SettingsSnapshot) : Nil
    if spec_holds_new_dials?
      self.spec_holds_new_dials = false
      spec_hold_dial
    end
    previous_def
  ensure
    @spec_count_of_ended_dials += 1_u32
  end

  private def open_transport(dial : PendingDial, settings : SettingsSnapshot) : Connection | HTTP1Session
    transport = previous_def
    if spec_holds_opened_dials?
      self.spec_holds_opened_dials = false
      @spec_held_transport = transport
      spec_hold_dial
    end
    if failure = spec_dial_failure
      self.spec_dial_failure = nil
      transport.close
      raise failure
    end
    transport
  end

  private def spec_hold_dial : Nil
    spec_held_dial_channel.send(nil)
    spec_released_dial_channel.receive
  end
end

# Answers every request with "ok".
class HeldConnectionHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print("ok")
  end
end

# Lets a spec hold a dial in its TCP connect, and see which fiber closed its
# socket.
class Amber::HTTP2::Client::UpstreamSocket
  # The gate the connects to one port wait at. A connect the kernel keeps
  # waiting ends when its socket is shut down; one that has not started to
  # wait yet does not (*ends_at_a_shutdown*).
  record SpecConnectGate, port : Int32, held_channel : Channel(Nil), opened_signal : Channel(Nil), ends_at_a_shutdown : Bool

  class_property spec_connect_gate : SpecConnectGate? = nil

  # A port that never answers a connect while it is set. No loopback listener
  # does that on every system: macOS resets a connect to a full accept queue.
  class_property spec_silent_port : UInt16? = nil

  # The name of the fiber that closed this socket.
  getter spec_closing_fiber_name : String? = nil
  @spec_is_shut_down = false

  def close_write : Nil
    @spec_is_shut_down = true
    super
  end

  def close : Nil
    @spec_closing_fiber_name = Fiber.current.name || "a fiber without a name" unless closed?
    super
  end

  # Waits at the gate, then connects. It waits where stdlib's connect does,
  # with the socket in use, so a `close` from another fiber meets what it
  # meets in a real connect.
  private def system_connect(addr, timeout = nil)
    if addr.is_a?(Socket::Addrinfo) && addr.ip_address.port == UpstreamSocket.spec_silent_port
      raise "the connect has no timeout" unless timeout
      sleep timeout
      # What stdlib's event loop returns once the timeout has passed.
      return IO::TimeoutError.new("Connect timed out")
    end
    gate = UpstreamSocket.spec_connect_gate
    if gate && addr.is_a?(Socket::Addrinfo) && addr.ip_address.port == gate.port
      gate.held_channel.send(nil) unless gate.opened_signal.closed?
      until gate.opened_signal.closed? || (gate.ends_at_a_shutdown && @spec_is_shut_down)
        sleep 1.millisecond
      end
    end
    super
  end
end

# Raised where the kernel answers a connect to a full accept queue at once.
class AcceptQueueHoldsNoConnect < Exception
end

# A loopback door in front of an upstream server that holds connection setup
# until the spec opens it, then relays every connection.
class HeldConnectionDoor
  # Where the door holds a dial.
  enum HoldPoint
    # In its connect, at a gate in front of the real connect.
    Connect
    # In its connect, at the same gate, before the connect starts to wait: a
    # shutdown does not end it. `let_the_connect_run` opens that gate alone;
    # the door then holds a TLS handshake as `Handshake` does.
    ConnectStart
    # In its connect, by the kernel: the listener's accept queue is full.
    # Some kernels reset such a connect; `AcceptQueueHoldsNoConnect` then.
    AcceptQueue
    # In its TLS handshake: the door reads the client's first handshake
    # bytes and passes nothing on.
    Handshake
  end

  getter port : Int32

  @listener : TCPServer
  @opened_signal = Channel(Nil).new
  @connect_signal = Channel(Nil).new
  @held_channel = Channel(Nil).new(16)
  @list_of_queue_fillers = [] of TCPSocket

  def initialize(@upstream_port : Int32, *, @hold_point : HoldPoint)
    @listener = TCPServer.new("127.0.0.1", 0, backlog: @hold_point.accept_queue? ? 1 : 16)
    @port = @listener.local_address.port
    if @hold_point.accept_queue?
      fill_the_accept_queue
    else
      spawn(name: "held door") { accept_connections }
    end
    if @hold_point.connect? || @hold_point.connect_start?
      Amber::HTTP2::Client::UpstreamSocket.spec_connect_gate =
        Amber::HTTP2::Client::UpstreamSocket::SpecConnectGate.new(@port, @held_channel, @connect_signal,
          ends_at_a_shutdown: @hold_point.connect?)
    end
  end

  # Returns once *dial* waits: in its connect, or for the server's part of
  # the handshake.
  def wait_until_held(dial : Amber::HTTP2::Client::PendingDial) : Nil
    if @hold_point.accept_queue?
      HeldConnectionDoor.wait_until("the dial never got its socket") { dial.spec_has_a_socket? }
    else
      HeldConnectionDoor.receive(@held_channel, "no dial reached the door")
    end
  end

  # Lets the connects at the gate run.
  def let_the_connect_run : Nil
    @connect_signal.close
  end

  # Lets every connection through, those already waiting included.
  def open : Nil
    let_the_connect_run
    return if @opened_signal.closed?
    @opened_signal.close
    @list_of_queue_fillers.each(&.close)
    spawn(name: "held door") { accept_connections } if @hold_point.accept_queue?
  end

  def close : Nil
    open
    @listener.close
    Amber::HTTP2::Client::UpstreamSocket.spec_connect_gate = nil if @hold_point.connect? || @hold_point.connect_start?
  end

  # Waits up to 5 s until the block is true.
  def self.wait_until(failure_message : String, & : -> Bool) : Nil
    deadline = Time.instant + 5.seconds
    until yield
      raise failure_message if Time.instant >= deadline
      sleep 1.millisecond
    end
  end

  # Waits up to 5 s for *channel*.
  def self.receive(channel : Channel(T), failure_message : String) : T forall T
    select
    when value = channel.receive
      value
    when timeout(5.seconds)
      raise failure_message
    end
  end

  private def fill_the_accept_queue : Nil
    loop do
      @list_of_queue_fillers << TCPSocket.new("127.0.0.1", @port, connect_timeout: 100.milliseconds)
    end
  rescue IO::TimeoutError
    # The queue is full: this connect found no place in it.
  rescue error : IO::Error
    @list_of_queue_fillers.each(&.close)
    @listener.close
    raise AcceptQueueHoldsNoConnect.new("a full accept queue answered a connect at once: #{error.message}")
  end

  private def accept_connections : Nil
    while downstream = @listener.accept?
      accepted = downstream
      spawn(name: "held door relay") { relay(accepted) }
    end
  end

  private def relay(downstream : TCPSocket) : Nil
    downstream.peek
    @held_channel.send(nil) if @hold_point.handshake? && !@opened_signal.closed?
    @opened_signal.receive?
    upstream = TCPSocket.new("127.0.0.1", @upstream_port)
    spawn(name: "held door answers") { copy(upstream, downstream) }
    copy(downstream, upstream)
  rescue IO::Error
    # The client left while its handshake was held.
    downstream.close
  end

  private def copy(source : TCPSocket, destination : TCPSocket) : Nil
    IO.copy(source, destination)
  rescue IO::Error
    # One side went away; both are closed below.
  ensure
    source.close
    destination.close
  end
end

# Runs one request story against a client whose connection setup a
# `HeldConnectionDoor` holds, and returns what happened, step by step, as one
# `step: what was seen` line each. The TCP examples run it in the spec
# process; the TLS examples run it in the fixture program that has TLS
# compiled in.
class HeldConnectionStory
  REQUEST_TIMEOUT = 100.milliseconds

  @started_at : Time::Instant = Time.instant
  @list_of_steps = [] of String

  def initialize(@client : Amber::HTTP2::Client, @door : HeldConnectionDoor)
  end

  # Where a story called *name* that is held in the TCP connect waits.
  def self.connect_hold_point(name : String) : HeldConnectionDoor::HoldPoint
    name.starts_with?("abandoned as its connect starts") ? HeldConnectionDoor::HoldPoint::ConnectStart : HeldConnectionDoor::HoldPoint::Connect
  end

  # Runs the story called *name* and gives real time back afterward.
  def tell(name : String) : String
    case name
    when "no limits"                                            then tell_no_limits
    when "answered just inside the limit"                       then tell_answered_inside_the_limit
    when "at the limit"                                         then tell_past_the_limit(REQUEST_TIMEOUT)
    when "just past the limit"                                  then tell_past_the_limit(REQUEST_TIMEOUT + 1.nanosecond)
    when "opened as the limit passes"                           then tell_opened_as_the_limit_passes
    when "failed as the limit passes"                           then tell_failed_as_the_limit_passes
    when "abandoned"                                            then tell_abandoned
    when "abandoned before its socket"                          then tell_abandoned_before_its_socket
    when "abandoned as its connect starts"                      then tell_abandoned_as_its_connect_starts(on_its_own_thread: false)
    when "abandoned as its connect starts, from another thread" then tell_abandoned_as_its_connect_starts(on_its_own_thread: true)
    when "WebSocket at the limit"                               then tell_websocket_past_the_limit
    when "failed as it is abandoned"                            then tell_failed_as_it_is_abandoned
    when "opened as it is abandoned"                            then tell_opened_as_it_is_abandoned
    when "abandoned after the answer"                           then tell_abandoned_after_the_answer
    when "shared, starter abandons"                             then tell_shared_and_one_abandons(starter_leaves: true)
    when "shared, joiner abandons"                              then tell_shared_and_one_abandons(starter_leaves: false)
    when "shared, joiner abandons late"                         then tell_shared_and_joiner_abandons_as_it_opens
    when "shared, starter times out"                            then tell_shared_and_one_times_out(starter_leaves: true)
    when "shared, joiner times out"                             then tell_shared_and_one_times_out(starter_leaves: false)
    when "shared, both abandon"                                 then tell_shared_and_both_abandon
    when "shared, both time out"                                then tell_shared_and_both_time_out
    else                                                             raise ArgumentError.new("no story is called #{name}")
    end
    @list_of_steps.join('\n')
  ensure
    Amber::HTTP2::Client::RequestClock.spec_instant = nil
    @client.close
    @door.close
  end

  private def tell_no_limits : Nil
    note "before"
    answer = start_held_get
    @door.open
    note_outcome "GET", answer
    note "after"
  end

  private def tell_answered_inside_the_limit : Nil
    hold_the_clock
    @client.spec_as_dials_finish = -> { move_the_clock_to(REQUEST_TIMEOUT - 1.nanosecond) }
    answer = start_held_get
    @door.open
    note_outcome "GET", answer
    note "after"
  end

  private def tell_past_the_limit(instant : Time::Span) : Nil
    hold_the_clock
    note "before"
    answer = start_held_get
    move_the_clock_to(REQUEST_TIMEOUT - 1.nanosecond)
    wait_for_an_expiry_check
    note "1 ns before the limit"
    move_the_clock_to(instant)
    note_outcome "GET", answer
    finish_after_everyone_left(names_the_closing_fiber: true)
  end

  private def tell_websocket_past_the_limit : Nil
    hold_the_clock
    answer = hold_get(start_websocket)
    move_the_clock_to(REQUEST_TIMEOUT - 1.nanosecond)
    wait_for_an_expiry_check
    note "1 ns before the limit"
    move_the_clock_to(REQUEST_TIMEOUT)
    note_outcome "WebSocket", answer
    finish_after_everyone_left(names_the_closing_fiber: true)
  end

  private def tell_opened_as_the_limit_passes : Nil
    hold_the_clock
    @client.spec_as_dials_finish = -> { move_the_clock_to(REQUEST_TIMEOUT) }
    answer = start_held_get
    @door.open
    note_outcome "GET", answer
    finish_after_everyone_left
  end

  private def tell_failed_as_the_limit_passes : Nil
    hold_the_clock
    @client.spec_dial_failure = Amber::HTTP2::Client::ConnectionFailedError.new("the dial failed by itself")
    @client.spec_as_dials_finish = -> { move_the_clock_to(REQUEST_TIMEOUT) }
    answer = start_held_get
    @door.open
    note_outcome "GET", answer
    finish_after_everyone_left
  end

  private def tell_abandoned : Nil
    abandon = Channel(Nil).new
    note "before"
    answer = start_held_get(abandon)
    abandon.close
    note_outcome "GET", answer
    finish_after_everyone_left(names_the_closing_fiber: true)
  end

  # The request leaves while the dial's connect has not started to wait, so
  # nothing can end that connect; then the connect runs and succeeds.
  private def tell_abandoned_as_its_connect_starts(*, on_its_own_thread : Bool) : Nil
    abandon = Channel(Nil).new
    answer = hold_get(start_get(abandon, on_its_own_thread: on_its_own_thread))
    abandon.close
    note_outcome "GET", answer
    note "the connect goes on"
    @door.let_the_connect_run
    finish_after_everyone_left(names_the_closing_fiber: true)
  end

  private def tell_abandoned_before_its_socket : Nil
    abandon = Channel(Nil).new
    @client.spec_holds_new_dials = true
    answer = start_get(abandon)
    HeldConnectionDoor.receive(@client.spec_held_dial_channel, "the GET started no dial")
    note "no socket yet"
    abandon.close
    note_outcome "GET", answer
    @client.spec_released_dial_channel.send(nil)
    finish_after_everyone_left(names_the_closing_fiber: true)
  end

  private def tell_failed_as_it_is_abandoned : Nil
    abandon = Channel(Nil).new
    @client.spec_dial_failure = Amber::HTTP2::Client::ConnectionFailedError.new("the dial failed by itself")
    @client.spec_as_dials_finish = -> { abandon.close }
    answer = start_held_get(abandon)
    @door.open
    note_outcome "GET", answer
    finish_after_everyone_left
  end

  private def tell_opened_as_it_is_abandoned : Nil
    abandon = Channel(Nil).new
    @client.spec_holds_opened_dials = true
    answer = start_held_get(abandon)
    @door.open
    HeldConnectionDoor.receive(@client.spec_held_dial_channel, "the connection never opened")
    abandon.close
    note_outcome "GET", answer
    @client.spec_released_dial_channel.send(nil)
    finish_after_everyone_left
    @list_of_steps << "the late connection takes requests: #{@client.spec_held_transport_takes_requests?}"
  end

  private def tell_abandoned_after_the_answer : Nil
    abandon = Channel(Nil).new
    answer = start_held_get(abandon)
    @door.open
    note_outcome "GET", answer
    abandon.close
    Fiber.yield
    note "after the signal"
    note_next_get
  end

  private def tell_shared_and_one_abandons(*, starter_leaves : Bool) : Nil
    abandon = Channel(Nil).new
    starter = start_held_get(starter_leaves ? abandon : nil)
    joiner = join_with_get(starter_leaves ? nil : abandon)
    abandon.close
    note_outcome "the one that leaves", starter_leaves ? starter : joiner
    note "one left"
    @door.open
    note_outcome "the one that stays", starter_leaves ? joiner : starter
    note "after"
    note_next_get
  end

  private def tell_shared_and_joiner_abandons_as_it_opens : Nil
    abandon = Channel(Nil).new
    @client.spec_as_dials_finish = -> { abandon.close }
    starter = start_held_get
    joiner = join_with_get(abandon)
    @door.open
    note_outcome "the one that leaves", joiner
    note_outcome "the one that stays", starter
    note "after"
    note_next_get
  end

  private def tell_shared_and_one_times_out(*, starter_leaves : Bool) : Nil
    hold_the_clock
    @client.request_timeout = starter_leaves ? REQUEST_TIMEOUT : nil
    starter = start_held_get
    @client.request_timeout = starter_leaves ? nil : REQUEST_TIMEOUT
    joiner = join_with_get
    move_the_clock_to(REQUEST_TIMEOUT)
    note_outcome "the one that leaves", starter_leaves ? starter : joiner
    note "one left"
    @door.open
    note_outcome "the one that stays", starter_leaves ? joiner : starter
    note "after"
    @client.request_timeout = nil
    note_next_get
  end

  private def tell_shared_and_both_abandon : Nil
    first_abandon = Channel(Nil).new
    second_abandon = Channel(Nil).new
    starter = start_held_get(first_abandon)
    joiner = join_with_get(second_abandon)
    first_abandon.close
    note_outcome "the first", starter
    note "one left"
    second_abandon.close
    note_outcome "the second", joiner
    finish_after_everyone_left(names_the_closing_fiber: true)
  end

  private def tell_shared_and_both_time_out : Nil
    hold_the_clock
    starter = start_held_get
    joiner = join_with_get
    move_the_clock_to(REQUEST_TIMEOUT)
    note_outcome "the first", starter
    note_outcome "the second", joiner
    finish_after_everyone_left(names_the_closing_fiber: true)
  end

  # The state as the last request leaves, then once the dial's fiber has
  # ended and its socket is closed, with the fiber that closed the socket
  # when the connection never opened (*names_the_closing_fiber*); then the
  # door lets late setups through and a new GET runs. A connection that had
  # opened is closed by its own writer fiber, which may finish after the dial.
  private def finish_after_everyone_left(*, names_the_closing_fiber : Bool = false) : Nil
    @list_of_steps << "everyone left: #{@client.spec_connection_state(shows_open_sockets: false)}"
    HeldConnectionDoor.wait_until("the dial of requests that left never ended") do
      @client.spec_count_of_ended_dials == @client.spec_list_of_dials.size
    end
    HeldConnectionDoor.wait_until("a connection its requests left kept its socket open") do
      @client.spec_list_of_dials.none?(&.spec_has_an_open_socket?)
    end
    note "the dial ended"
    if names_the_closing_fiber
      closing_fiber_name = @client.spec_list_of_dials.first.spec_last_socket.try(&.spec_closing_fiber_name)
      @list_of_steps << "its socket was closed by: #{closing_fiber_name}"
    end
    @client.spec_as_dials_finish = nil
    @client.request_timeout = nil
    @door.open
    note_next_get
  end

  # Starts a GET that opens a connection and returns once the door holds it.
  private def start_held_get(abandon : Channel(Nil)? = nil) : Channel(String)
    hold_get(start_get(abandon))
  end

  # Returns *answer* once the door holds the connection its request opens.
  private def hold_get(answer : Channel(String)) : Channel(String)
    HeldConnectionDoor.wait_until("the GET started no dial") { !@client.spec_list_of_dials.empty? }
    @door.wait_until_held(@client.spec_list_of_dials.first)
    note "held"
    answer
  end

  # Starts a GET that joins the held dial.
  private def join_with_get(abandon : Channel(Nil)? = nil) : Channel(String)
    answer = start_get(abandon)
    HeldConnectionDoor.wait_until("the second GET never joined the dial") { @client.spec_count_of_callers == 2 }
    note "joined"
    answer
  end

  # Starts a GET in a fiber of this thread, or on a thread of its own; its
  # dial runs in the default execution context either way.
  private def start_get(abandon : Channel(Nil)? = nil, *, on_its_own_thread : Bool = false) : Channel(String)
    answer = Channel(String).new(2)
    if on_its_own_thread
      Fiber::ExecutionContext::Isolated.new("held connection GET") { answer.send(get(abandon)) }
    else
      spawn(name: "held connection GET") { answer.send(get(abandon)) }
    end
    answer
  end

  private def start_websocket : Channel(String)
    answer = Channel(String).new(2)
    spawn(name: "held connection WebSocket") { answer.send(open_websocket) }
    answer
  end

  private def open_websocket : String
    @client.open_websocket("/socket").close
    "opened"
  rescue error
    "#{error.class}: #{error.message}"
  end

  private def get(abandon : Channel(Nil)? = nil) : String
    response = @client.exec(HTTP::Request.new("GET", "/"), abandon: abandon)
    "#{response.status_code} #{response.body}"
  rescue error
    "#{error.class}: #{error.message}"
  end

  private def note_next_get : Nil
    @list_of_steps << "next GET: #{HeldConnectionDoor.receive(start_get, "the next GET never ended")}"
    note "at the end"
  end

  private def note(step : String) : Nil
    @list_of_steps << "#{step}: #{@client.spec_connection_state}"
  end

  private def note_outcome(step : String, answer : Channel(String)) : Nil
    outcome = HeldConnectionDoor.receive(answer, "#{step} never ended")
    @list_of_steps << "#{step}: #{outcome.sub(@client.port.to_s, "PORT")}"
  end

  private def hold_the_clock : Nil
    @started_at = Time.instant
    move_the_clock_to(Time::Span.zero)
    @client.request_timeout = REQUEST_TIMEOUT
  end

  private def move_the_clock_to(time_since_start : Time::Span) : Nil
    Amber::HTTP2::Client::RequestClock.spec_instant = @started_at + time_since_start
  end

  private def wait_for_an_expiry_check : Nil
    earlier_count = Amber::HTTP2::Client::RequestClock.spec_count_of_expiry_checks
    HeldConnectionDoor.wait_until("the wait never looked at its clock") do
      Amber::HTTP2::Client::RequestClock.spec_count_of_expiry_checks != earlier_count
    end
  end
end
