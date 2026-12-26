require "./params"
require "./router"
require "./route"
require "./request_scheme"
require "./client_address"
require "../http2/request_line_method"
require "../server/request_server_body"

class HTTP::Request
  METHOD          = "_method"
  private QUERY_START     = '?'.ord.to_u8
  private FRAGMENT_START  = '#'.ord.to_u8
  OVERRIDE_HEADER = "X-HTTP-Method-Override"

  @matched_route : Amber::Router::RoutedResult(Amber::Route)?
  @request_constraint_checked_match : Amber::Router::RoutedResult(Amber::Route)?
  @request_constraint_check_passed = false

  # Records whether an Accept constraint participated in route selection,
  # even when it failed and the next route handled this request.
  getter? negotiated_by_accept : Bool = false

  # Marks this request as varying by Accept before examining the field.
  # collar: none, Accept#matches? calls this for each candidate. Pipeline#call exercises nested and fallback routes.
  def note_accept_negotiation : Nil
    @negotiated_by_accept = true
  end

  @requested_method : String?
  @effective_method : String?
  @params : Amber::Router::Params?
  @param_budget : Amber::Router::Parsers::ParamBudget?
  @document_body : String?
  @body_rejection : (Amber::Exceptions::BadRequest | Amber::Schema::RequestParseError)?
  @schema_request_data : Hash(String, JSON::Any)? # JSON::Any: Amber::Schema's raw input map

  # The method this request is routed by: a POST's `_method` parameter, then
  # its `X-HTTP-Method-Override` header, then the method on the request line.
  #
  # Reading it leaves `body` as readable as it was. A form body is searched
  # for `_method` only when it can be put back whole: its length is known and
  # within `params.max_form_body_bytes` (URL-encoded) or
  # `params.max_multipart_restore_bytes` (multipart). A longer body, or one
  # with no `Content-Length`, is not read; the query string and the header
  # still count.
  def method
    {% if flag?(:amber_bench_legacy_request_method) %}
      case @method
      when "POST" then requested_method.to_s.upcase
      else             @method
      end
    {% else %}
      return @method unless @method == "POST"

      @effective_method ||= begin
        requested = requested_method
        requested == @method ? @method : requested.upcase
      end
    {% end %}
  end

  def requested_method
    {% if flag?(:amber_bench_legacy_request_method) %}
      @requested_method ||= params.override_method?(METHOD) || headers[OVERRIDE_HEADER]? || @method
    {% else %}
      @requested_method ||= begin
        override = query_params[METHOD]? || override_in_form_body? if method_override_params?
        override || headers[OVERRIDE_HEADER]? || @method
      end
    {% end %}
  end

  # Searches the form body for `_method`. A fault of the server ends the
  # search for good: the request keeps the method on its request line, so the
  # error page and the log can name it without reading the body again. A
  # refused body is remembered by `#guard_body_read` instead.
  private def override_in_form_body? : String?
    params.override_in_form_body?(METHOD)
  rescue ex
    unless ex.is_a?(Amber::Exceptions::BadRequest) || ex.is_a?(Amber::Schema::RequestParseError)
      @requested_method = @method
    end
    raise ex
  end

  def params
    @params ||= Amber::Router::Params.new(self)
  end

  # The parameter budget shared by every parsing step of this request, so
  # counts and array padding stay cumulative across the query string, the
  # body, and schema conversion.
  def param_budget : Amber::Router::Parsers::ParamBudget
    @param_budget ||= Amber::Router::Parsers::ParamBudget.new
  end

  # Replaces this request's budget, for example from a pipe that gives one
  # route larger limits. Set it before anything reads the request's params.
  def param_budget=(budget : Amber::Router::Parsers::ParamBudget) : Amber::Router::Parsers::ParamBudget
    @param_budget = budget
  end

  # Parses the query string pair by pair through `param_budget`, which
  # checks each pair against the parameter limits as it is read. Pairs are
  # split on `&` only, as the WHATWG URL Standard's
  # `application/x-www-form-urlencoded` parser does (section 5.1), so
  # `a=1;b=2` is one pair, `a` = `1;b=2`. A rejected query raises on every access, so a
  # caught error never exposes an unchecked parse. A request with no query
  # string has no pairs to check, so it skips the scan and allocates nothing
  # for it.
  def query_params : URI::Params
    if parsed = @query_params
      return parsed
    end

    raw_query = raw_query_bytes
    return previous_def if raw_query.empty?

    parsed = URI::Params.new
    # Read-only, passed positionally: Crystal 1.20 names the parameter
    # `writeable` and 1.21 `writable`.
    param_budget.each_form_pair(IO::Memory.new(raw_query, false)) { |key, value| parsed.add(key, value) }
    @query_params = parsed
  end

  # Crystal re-parses the query with `URI::Params.parse` (which also splits
  # on `;`) after `query=`; forgetting the parse instead lets
  # the next `#query_params` read it again the WHATWG way.
  private def update_query_params
    @query_params = nil
  end

  # Runs one read or parse of the request body. A body rejected with
  # `Amber::Exceptions::BadRequest` or `Amber::Schema::RequestParseError`,
  # while it is read or after (a node limit, a CBOR or COSE decoding error),
  # is remembered, and every later guarded read (`params`, `form_params`,
  # schema contracts) raises it again: a caller that catches it never sees
  # a parse of the bytes that remain, or an empty body passed off as valid.
  #
  # When guarded reads nest, the outermost rejection is kept, so a schema
  # parse that maps a limit error to `RequestParseError` raises that same
  # `RequestParseError` again.
  def guard_body_read(& : -> T) : T forall T
    raise_body_rejection!

    begin
      yield
    rescue ex : Amber::Exceptions::BadRequest | Amber::Schema::RequestParseError
      @body_rejection = ex
      raise ex
    end
  end

  # Returns a copy of this request's schema data, computing it with the
  # block only once. Each schema parse of one request then sees the same
  # data, and charges the request's `param_budget` (counts and array
  # padding) only once. `Amber::Schema::Parser` is its only caller.
  # :nodoc:
  def schema_request_data(& : -> Hash(String, JSON::Any)) : Hash(String, JSON::Any) # JSON::Any: Amber::Schema's raw input map, read only by the Schema
    data = @schema_request_data ||= yield
    data.clone
  end

  # Raises the remembered body rejection, if there is one. Readers of a
  # cached parse call it first, so a body rejected later (for example by a
  # schema contract) is not served from the cache either.
  def raise_body_rejection! : Nil
    if rejection = @body_rejection
      raise rejection
    end
  end

  # Reads a JSON or other document body through `guard_body_read`,
  # bounded by `max_document_body_bytes`. Shares the original bytes between
  # typed and string field readers. A later rejection still wins over the
  # cache because every read enters the same guard.
  def read_document_body : String
    guard_body_read { @document_body ||= param_budget.read_document(body) }
  end

  # :nodoc:
  # Whether *body* can be moved back to an earlier position.
  def self.rewindable_body?(body : IO?) : Bool
    body.is_a?(IO::Memory) || (body.is_a?(::File) && body.info.file?)
  end

  # :nodoc:
  # The `Content-Length` as a non-negative number, or nil when it is missing
  # or not a number.
  def declared_content_length : UInt64?
    header_value = headers["Content-Length"]?
    return unless header_value

    declared_length = header_value.to_i64?
    return unless declared_length
    return if declared_length < 0
    declared_length.to_u64
  end

  # :nodoc:
  # The number of body bytes left to read, or nil when only reading the body
  # would tell. A rewindable body is measured; any other goes by its
  # `Content-Length`.
  def known_body_length : UInt64?
    current_body = body
    return 0_u64 unless current_body
    return declared_content_length unless HTTP::Request.rewindable_body?(current_body)

    if current_body.is_a?(IO::Memory) || current_body.is_a?(::File)
      # A body positioned past its end has nothing left to read.
      Math.max(current_body.size.to_i64 - current_body.pos, 0_i64).to_u64
    end
  end

  # :nodoc:
  # Holds the form body of a POST to `max_form_body_bytes` or
  # `max_multipart_body_bytes`, whoever reads it. The router calls it before
  # an action can run. A body known to be longer is rejected unread, one of
  # unknown length is rejected by the read that passes the limit, and a body
  # already rejected while `#method` searched it is rejected here.
  def enforce_form_body_limit : Nil
    return unless @method == "POST"

    content_type = headers["Content-Type"]?
    if Amber::Router::Params.media_type?(content_type, Amber::Router::Params::URL_ENCODED_FORM)
      limit_name = "max_form_body_bytes"
      limit = param_budget.limits.max_form_body_bytes.to_u64
    elsif Amber::Router::Params.media_type?(content_type, Amber::Router::Params::MULTIPART_FORM)
      limit_name = "max_multipart_body_bytes"
      limit = param_budget.limits.max_multipart_body_bytes
    else
      return
    end

    current_body = body
    guard_body_read do
      if body_length = known_body_length
        raise Amber::Exceptions::ParameterLimitExceeded.new(limit_name, limit) if body_length > limit
      elsif current_body && !current_body.is_a?(Amber::Router::Parsers::BoundedIO)
        self.body = Amber::Router::Parsers::BoundedIO.new(current_body, limit, limit_name)
      end
    end
  end

  # Returns the URL-encoded form fields of the body, for any request
  # method, or nil when the body is not `application/x-www-form-urlencoded`
  # or there is no body.
  #
  # Unlike Crystal's version, which reads the whole body into memory, this
  # reuses Amber's bounded parse (`Amber::Router::Params#form_params`), so
  # the body is read once and every pair is checked against `param_budget`.
  # The result is this request's own copy: a middleware that changes it
  # leaves the action's `params` on what the client sent.
  def form_params? : HTTP::Params?
    raise_body_rejection!
    if parsed = @form_params
      return parsed
    end
    return unless body && params.url_encoded_form?

    @form_params = params.form_params
  end

  # Whether a WebSocket route is registered for this request's path.
  def socket_route? : Bool
    router.socket_route_defined?(self)
  end

  # The raw query's bytes, read in place: from the parsed URI once there is
  # one, otherwise from the request target, so a rejected query is never
  # copied.
  private def raw_query_bytes : Bytes
    return (query || "").to_slice if @uri

    target = @resource.to_slice
    query_start = target.index(QUERY_START)
    return Bytes.empty unless query_start

    query_end = target.index(FRAGMENT_START, query_start + 1) || target.size
    target[query_start + 1, query_end - query_start - 1]
  end

  # Closes and removes the tempfiles of this request's uploads. Amber calls
  # it when the request finishes; an action keeps an upload with
  # `Amber::Router::File#move_to` or `Amber::Router::File#retain!`.
  def delete_uploaded_files : Nil
    if request_params = @params
      request_params.delete_uploaded_files
    end
    # Tempfiles that could not be deleted earlier, by this request or
    # another, are tried again.
    Amber::Router::File.retry_leftover_deletions
  end

  def port
    # Try to extract port from the Host header first
    if host_with_port = headers["Host"]?
      if port_in_host = host_header_port(host_with_port)
        return port_in_host
      end
    end

    # Fall back to parsed_uri for absolute-URI resources
    parsed_uri.port
  end

  # The port a `Host` header names after its last colon (`"example.com:8080"`,
  # `"[::1]:8080"`), or `nil` when the header names none. The colons inside a
  # bracketed IPv6 literal (`"[::1]"`) leave no port, because the text after
  # the last one is not all digits.
  private def host_header_port(host_with_port : String) : Int32?
    host, separator, port_text = host_with_port.rpartition(':')
    return if separator.empty? || port_text.empty?
    # An unbracketed IPv6 address (`"::1"`) has colons but no port.
    return if host.includes?(':') && !host.starts_with?('[')
    return unless port_text.each_char.all?(&.ascii_number?)
    port_text.to_i?
  end

  def url
    parsed_uri.to_s
  end

  # Returns the scheme the client used to reach the application, `"https"` or
  # `"http"`.
  #
  # Behind a TLS-terminating reverse proxy the connection Amber sees is plain
  # HTTP, so the scheme the proxy reports (`X-Forwarded-Proto`, or
  # `Forwarded: proto=` when `server.trusted_proxy_headers` is
  # `"forwarded"`) is believed only when the immediate peer is a trusted
  # proxy (`server.trusted_proxies`). See `Amber::Router::RequestScheme`.
  def scheme : String
    Amber::Router::RequestScheme.resolve(self, trusted_proxies, Amber.settings.server_terminates_tls?)
  end

  # Returns `true` when the client reached the application over HTTPS. This
  # is the one place Amber answers that question: the cookie jar's `Secure`
  # flag and `Amber::Pipe::SecurityHeaders`' `Strict-Transport-Security`
  # header both ask it, so they always agree. See `#scheme`.
  def https? : Bool
    scheme == Amber::Router::RequestScheme::HTTPS
  end

  # Returns the IP address of the client, or `nil` when none is known.
  #
  # From an untrusted peer this is the peer's own address. From a trusted
  # proxy it is the nearest untrusted hop in `X-Forwarded-For` (or
  # `Forwarded: for=`, per `server.trusted_proxy_headers`), read from the
  # right. See `Amber::Router::ClientAddress`.
  def client_ip : Socket::IPAddress?
    Amber::Router::ClientAddress.resolve(self, trusted_proxies)
  end

  # The proxies this application trusts and the header family they write,
  # from `server.trusted_proxies`, `server.trusted_proxy_headers` and
  # `server.unix_socket`.
  def trusted_proxies : Amber::Support::TrustedProxies
    server_config = Amber.settings.server
    Amber::Support::TrustedProxies.new(
      server_config.trusted_proxy_networks,
      trusts_unix_socket_peers: server_config.listens_on_unix_socket?,
      reads_forwarded_header: server_config.reads_forwarded_header?
    )
  end

  private def parsed_uri
    if resource.starts_with?("http://") || resource.starts_with?("https://")
      URI.parse(resource)
    else
      uri
    end
  end

  def route
    matched_route.payload.not_nil!
  end

  def valid_route?
    matched_route.payload? || router.socket_route_defined?(self)
  end

  def process_websocket
    router.get_socket_handler(self)
  end

  # The route that answers this request. When the router's choice sits in a
  # `constraint` block that rejects the request, a route drawn after it on
  # the same path (same verb, same path as written) answers instead: the
  # first, in drawn order, whose constraint accepts the request or that has
  # none. Header and media-type `api_version` blocks rely on this, since each
  # version draws the same path. When no later route on the path takes the
  # request, the router's choice stays matched, the rejection is recorded, and
  # `Amber::Pipe::Pipeline` answers 404 without asking the constraint again.
  def matched_route
    @matched_route ||= first_route_taking_request(router.match_by_request(self))
  end

  # Runs the block with *candidate* standing as the matched route, then
  # restores the previous value. The router uses it to evaluate a request
  # constraint that reads route parameters before the match is final.
  def matching_candidate(candidate : Amber::Router::RoutedResult(Amber::Route), & : -> T) : T forall T
    previous_match = @matched_route
    @matched_route = candidate
    begin
      yield
    ensure
      @matched_route = previous_match
    end
  end

  # Runs the block, then restores the request-constraint check recorded on
  # this request before it, so a lookup made for another purpose (such as
  # `Amber::Router::Router#allowed_methods_at`) leaves the check that
  # belongs to the route answering this request as it was.
  def keeping_constraint_check(& : -> T) : T forall T
    previous_checked_match = @request_constraint_checked_match
    previous_check_passed = @request_constraint_check_passed
    begin
      yield
    ensure
      @request_constraint_checked_match = previous_checked_match
      @request_constraint_check_passed = previous_check_passed
    end
  end

  # Records that the request constraint of *match*'s route accepted this
  # request while the router chose that route.
  def request_constraint_accepted!(match : Amber::Router::RoutedResult(Amber::Route)) : Nil
    @request_constraint_checked_match = match
    @request_constraint_check_passed = true
  end

  # Records that the request constraint of *match*'s route rejected this
  # request, and that no route drawn after it on the same path took the
  # request, so `Amber::Pipe::Pipeline` answers 404 without asking again.
  def request_constraint_rejected!(match : Amber::Router::RoutedResult(Amber::Route)) : Nil
    @request_constraint_checked_match = match
    @request_constraint_check_passed = false
  end

  # Whether the router's accepted check belongs to *match*, the very result
  # object, so `Amber::Pipe::Pipeline` need not ask that constraint again.
  # A check recorded for any other lookup vouches for nothing.
  def request_constraint_accepted?(match : Amber::Router::RoutedResult(Amber::Route)) : Bool
    checked_match?(match) && @request_constraint_check_passed
  end

  # Whether the router's rejecting check belongs to *match*, the very result
  # object. A check recorded for any other lookup says nothing.
  def request_constraint_rejected?(match : Amber::Router::RoutedResult(Amber::Route)) : Bool
    checked_match?(match) && !@request_constraint_check_passed
  end

  private def checked_match?(match : Amber::Router::RoutedResult(Amber::Route)) : Bool
    checked_match = @request_constraint_checked_match
    return false unless checked_match
    checked_match.same?(match)
  end

  private def router
    Amber::Server.router
  end

  private def first_route_taking_request(match : Amber::Router::RoutedResult(Amber::Route)) : Amber::Router::RoutedResult(Amber::Route)
    # The two cheap checks first, so a route with no constraint, or the only
    # route on its path, is matched exactly as the router chose it.
    first_route = match.payload?
    return match unless first_route && first_route.request_constraint

    route_set = router.routes
    return match unless route_set.has_a_later_route_at_same_path?(match)
    return match if request_constraint_accepts?(match)

    route_set.each_later_result_at_same_path(match) do |later_match|
      return later_match if request_constraint_accepts?(later_match)
    end
    # Every route on the path has rejected the request; the router's choice
    # stays matched, and the pipeline answers 404 without asking again.
    request_constraint_rejected!(match)
    match
  end

  # Asks *candidate*'s request constraint about this request, with
  # *candidate* standing as the matched route, and records an acceptance so
  # the pipeline does not ask again.
  private def request_constraint_accepts?(candidate : Amber::Router::RoutedResult(Amber::Route)) : Bool
    return true if request_constraint_accepted?(candidate)
    route = candidate.payload?
    return true unless route
    constraint = route.request_constraint
    return true unless constraint

    accepted = matching_candidate(candidate) { constraint.matches?(self) }
    request_constraint_accepted!(candidate) if accepted
    accepted
  end

  private def method_override_params? : Bool
    if content_type = headers["Content-Type"]?
      return true if Amber::Router::Params.media_type?(content_type, Amber::Router::Params::URL_ENCODED_FORM)
      return true if Amber::Router::Params.media_type?(content_type, Amber::Router::Params::MULTIPART_FORM)
    end

    return false unless query_start = @resource.index('?')
    # Searches the target in place rather than copying the query.
    !!(@resource.index(METHOD, query_start + 1) || @resource.index('%', query_start + 1))
  end
end
