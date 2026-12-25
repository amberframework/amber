require "./request"
require "./cookies"
require "./session"
require "./flash"

class HTTP::Server::Context
  METHODS      = %i(get post put patch delete head)
  CONTENT_TYPE = "Content-Type"

  include Amber::Router::Session
  include Amber::Router::Flash

  setter flash : Amber::Router::Flash::FlashStore?
  setter cookies : Amber::Router::Cookies::Store?
  setter session : Amber::Router::Session::AbstractStore?
  property content : String?

  # Whether `halt!` has answered this request, whatever status and body it was
  # given. A redirect counts too, because `redirect_to` halts.
  getter? halted : Bool = false

  @halted_inside_the_block : Bool = false

  # :nodoc:
  # Runs the block and tells whether `halt!` answered inside it. Calls nest: a
  # halt in the inner block counts for the outer one too, and one before the
  # inner block counts for the outer one only, also when the inner one raises.
  def halts_inside?(&) : Bool
    halted_in_the_outer_block = @halted_inside_the_block
    @halted_inside_the_block = false
    yield
    @halted_inside_the_block
  ensure
    @halted_inside_the_block = true if halted_in_the_outer_block
  end

  def initialize(@request : HTTP::Request, @response : HTTP::Server::Response)
  end

  def params
    request.params
  end

  def cookies
    @cookies ||= Amber::Router::Cookies::Store.build(request, Amber.settings.secret_key_base)
  end

  # The cookie jar, when this request has already read or written a cookie;
  # `nil` while nothing has asked for it. Reading it here never builds one.
  def loaded_cookies : Amber::Router::Cookies::Store?
    @cookies
  end

  def session
    @session ||= Amber::Router::Session::Store.new(cookies, Amber.settings.session).build
  end

  # The session, when this request has already read or written it; `nil`
  # while nothing has asked for it. Reading it here never builds one.
  def loaded_session : Amber::Router::Session::AbstractStore?
    @session
  end

  # Returns `true` when this request cannot hold a session yet: sessions live
  # in the visitor's cookie, the request sent no `Cookie` header, and nothing
  # has asked for the session. Such a session is empty and unchanged, so the
  # pipes that finish a request have nothing to read from it or write for it.
  def session_untouched_and_absent? : Bool
    return false unless @session.nil?
    return false if request.headers.has_key?("Cookie")

    store = Amber.settings.session_store
    store == :signed_cookie || store == :encrypted_cookie
  end

  # Regenerates the session ID to prevent session fixation attacks.
  # This should be called after successful authentication or privilege escalation.
  # The session keeps its data under the new id, apart from the CSRF token
  # (`Amber::Pipe::CSRF::CSRF_KEY`): it is dropped, so the next request that
  # asks for a token gets a fresh one and a token handed out before sign-in
  # is refused. A WebSocket connection opened under the old id is closed with
  # code 1008 and can no longer be recovered. Returns what the store's
  # `regenerate_id` returns: the session's new id for the cookie stores, the
  # key the session is kept under (`<cookie name>:<new id>`) for the adapter
  # store.
  def regenerate_session! : String
    # Reads the session, so a sign-in action that calls this before it has
    # touched the session still gets a new id.
    store = session
    new_id = store.regenerate_id
    # The built-in stores drop the token in `regenerate_id`; this covers a
    # store defined outside Amber that keeps it.
    store.delete(Amber::Pipe::CSRF::CSRF_KEY)
    new_id
  end

  def flash
    @flash ||= Amber::Router::Flash.from_session(session.fetch(Amber::Pipe::Flash::PARAM_KEY, "{}"))
  end

  # The flash, when this request has already read or written it; `nil` while
  # nothing has asked for it. Reading it here never builds one.
  def loaded_flash : Amber::Router::Flash::FlashStore?
    @flash
  end

  # Whether this is a WebSocket handshake: an HTTP/2 extended CONNECT with
  # `:protocol websocket` (RFC 8441), or an HTTP/1.1 upgrade: `Upgrade:
  # websocket` in any letter case, and `Upgrade` among the `Connection`
  # header's comma-separated options.
  def websocket? : Bool
    return true if request.opens_websocket_over_http2?

    Amber::Support::ConnectionHeader.upgrades_to_websocket?(request.headers)
  end

  # TODO rename this method to something move descriptive
  def valve
    request.route.valve
  end

  {% for method in METHODS %}
  def {{method.id}}?
    request.method == {{method.id.stringify.upcase}}
  end
  {% end %}

  def format
    Amber::Support::MimeTypes.get_request_format(request)
  end

  def port
    request.port
  end

  def requested_url
    request.url
  end

  def halt!(status_code : Int32 = 200, @content = "")
    @halted = true
    @halted_inside_the_block = true
    response.headers[CONTENT_TYPE] = "text/plain"
    response.status_code = status_code
  end

  protected def valid_route?
    request.valid_route?
  end

  # Hands the handshake to *socket_handler*, the socket route the pipeline
  # selected, so a route constraint runs once per handshake. A handshake with a
  # supported version and no `Sec-WebSocket-Key` gets its 400 here, so the
  # headers already on the response stay; `HTTP::WebSocketHandler` would
  # clear them. A WebSocket over HTTP/2 carries no key (RFC 8441 section 5).
  protected def process_websocket_request(socket_handler : Amber::WebSockets::Server::Handler)
    if !request.opens_websocket_over_http2? &&
       request.headers["Sec-WebSocket-Version"]? == HTTP::WebSocket::Protocol::VERSION &&
       !request.headers.has_key?("Sec-WebSocket-Key")
      response.status = :bad_request
      response.content_type = "text/plain"
      response.print "400 Bad Request\n"
    else
      socket_handler.call(self)
    end
  end

  protected def process_request
    request.route.call(self)
  end

  # Writes the cookies an action set or deleted on a pipeline that has no
  # `Amber::Pipe::Session` to write them. After that pipe has run, nothing
  # is waiting and this adds nothing.
  private def write_cookies_still_waiting : Nil
    cookie_jar = @cookies
    return unless cookie_jar

    cookie_jar.write(response.headers) if cookie_jar.has_cookies_to_write?
  end

  # collar: none, protected, called by Amber::Pipe::Pipeline#call for each routed request; head_response_spec.cr drives its HEAD branch through the pipeline
  protected def finalize_response!
    {% if flag?(:amber_bench_legacy_keep_alive_headers) %}
      response.headers["Connection"] = "Keep-Alive"
      response.headers.add("Keep-Alive", "timeout=5, max=10000")
    {% end %}
    unless response.headers[CONTENT_TYPE]?
      response.headers[CONTENT_TYPE] = Amber::Support::MimeTypes.mime_type(format, "text/html")
    end
    write_cookies_still_waiting
    # A response that drops its own body still takes the content, so a HEAD
    # reports the Content-Length a GET would. The request line's method
    # decides, as in the request loop: a POST overridden to HEAD gets its body.
    response.print(@content) unless request.request_line_method == "HEAD" && !response.discards_its_body?
  end
end
