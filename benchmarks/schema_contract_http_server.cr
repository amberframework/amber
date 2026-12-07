require "option_parser"
require "../src/amber"
# Round 28 card AC1 measures TLS 1.3 on both dependency chains. A benchmark build picks its TLS
# library at compile time, so each binary links only its own chain:
#   -Dbenchmark_tls_openssl  stock Crystal's OpenSSL listener (the old chain)
#   -Dbenchmark_tls_beryl    Amber's own listener, `amber/tls` on Beryl (the new chain)
# Card AC3 adds runtime settings on the same binary (see `ServerSettings`): `--http2` serves
# through `Amber::HTTP2::DualProtocolServer` (h2 by ALPN, prior-knowledge h2c, HTTP/1.1 for
# the rest), `--tls-groups` sets the key-exchange groups the TLS listener accepts, in order,
# `--hpack-table-size` and `--max-concurrent-streams` set the HTTP/2 SETTINGS the server
# advertises, and `--trim-response-headers` answers the filler routes (the P0 health check)
# with an empty body (benchmarks/digitalocean/round28/AC3/HEADERS.md).
# Card AC12 serves both transports through Amber's own server, as an app does: HTTP/1.1 through
# `Amber::HTTP2::DualProtocolServer` with HTTP/2 off (Amber's request loop), and request slots
# under `server.request_slots`, read from the `AMBER_SERVER_REQUEST_SLOTS_*` environment
# overrides through the same configuration path an app uses. A SLOTS line before READY states
# the setting.
{% if flag?(:benchmark_tls_openssl) %}
  require "openssl"

  # The one OpenSSL call stdlib does not bind that the benchmark listener needs.
  lib LibBenchmarkSSL
    fun ssl_ctx_set_num_tickets = SSL_CTX_set_num_tickets(ctx : LibSSL::SSLContext, count : LibC::SizeT) : LibC::Int
  end
{% elsif flag?(:benchmark_tls_beryl) %}
  require "../src/amber/tls"
{% end %}
{% if flag?(:benchmark_memory_census) %}
  require "./memory_census"
{% end %}

module Amber::Benchmarks::SchemaContractHTTP
  extend self

  REQUEST_ID = "01J8Z3M5N70000000000421987"
  ACCOUNT_ID = "018f1e2d-3c4b-7a69-8f01-000000004219"
  EMAIL      = "performance@example.com"
  NOTE       = "Created from the mobile checkout flow"

  PAYLOAD = {
    "request_id" => JSON::Any.new(REQUEST_ID),
    "account_id" => JSON::Any.new(ACCOUNT_ID),
    "email"      => JSON::Any.new(EMAIL),
    "quantity"   => JSON::Any.new(7_i64),
    "active"     => JSON::Any.new(true),
    "priority"   => JSON::Any.new(3_i64),
    "tags"       => JSON::Any.new([
      JSON::Any.new("mobile"),
      JSON::Any.new("priority"),
      JSON::Any.new("returning"),
    ]),
    "note" => JSON::Any.new(NOTE),
  }

  KEY_PROVIDER = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 42_u8), "benchmark-2026-08")

  class RequestContract < Amber::Schema::Definition
    content_type "application/json", "application/cbor", "application/cose"
    additional_properties false

    field :request_id, String, required: true, min_length: 20, max_length: 40
    field :account_id, String, required: true, format: "uuid"
    field :email, String, required: true, format: "email"
    field :quantity, Int32, required: true, min: 1, max: 100
    field :active, Bool, required: true
    field :priority, Int32, required: true, enum: [1, 2, 3]
    field :tags, Array(String), required: true
    field :note, String, required: true, max_length: 200
  end

  class ResponseContract < Amber::Schema::Definition
    content_type "application/json", "application/cbor", "application/cose"
    additional_properties false

    field :request_id, String, required: true
    field :account_id, String, required: true
    field :quantity, Int32, required: true
    field :active, Bool, required: true
    field :tag_count, Int32, required: true
  end

  class BaselineController < Amber::Controller::Base
    def create : Nil
      data = JSON.parse(request.body.not_nil!).as_h
      response_data = acknowledgement(
        data["request_id"].as_s,
        data["account_id"].as_s,
        data["quantity"].as_i,
        data["active"].as_bool,
        data["tags"].as_a.size
      )
      response.status_code = 200
      response.content_type = "application/json"
      response.print response_data.to_json
      response.close
    end

    private def acknowledgement(request_id, account_id, quantity, active, tag_count)
      {
        "request_id" => JSON::Any.new(request_id),
        "account_id" => JSON::Any.new(account_id),
        "quantity"   => JSON::Any.new(quantity),
        "active"     => JSON::Any.new(active),
        "tag_count"  => JSON::Any.new(tag_count),
      }
    end
  end

  class ValidatedController < Amber::Controller::Base
    schema :create, RequestContract
    response_schema :create, ResponseContract, status: 200, description: "Validated acknowledgement"

    def create : Nil
      input = validated_as(RequestContract)
      respond_with({
        "request_id" => JSON::Any.new(input.request_id.not_nil!),
        "account_id" => JSON::Any.new(input.account_id.not_nil!),
        "quantity"   => JSON::Any.new(input.quantity.not_nil!),
        "active"     => JSON::Any.new(input.active.not_nil!),
        "tag_count"  => JSON::Any.new(input.tags.not_nil!.size),
      })
    end
  end

  def controller_handler(controller : T.class, action : Symbol) : HTTP::Server::Context -> forall T
    ->(context : HTTP::Server::Context) do
      instance = controller.new(context)
      instance.run_before_filter(action)
      unless context.content
        instance.create
        instance.run_after_filter(action)
      end
    end
  end

  def add_route(path : String, controller : T.class) : Nil forall T
    Amber::Server.router.add(Amber::Route.new(
      "POST",
      path,
      controller_handler(controller, :create),
      :create,
      :web,
      Amber::Router::Scope.new,
      controller.name
    ))
  end

  # Adds *count* routes that no request can reach: `GET /bench/filler/N/dead` drawn after
  # `GET /bench/filler/N/:id`, which the router's first-drawn rule always picks first (the
  # `/pets/:id` before `/pets/new` mistake). AC1 measures the table with them (R1002D1000)
  # against the same table pruned (R1002), as `amber routes --check` would have it.
  def install_shadowed_routes(count : Int32) : Nil
    count.times do |index|
      Amber::Server.router.add(Amber::Route.new(
        "GET",
        "/bench/filler/#{index}/dead",
        ->(context : HTTP::Server::Context) do
          context.response.content_type = "text/plain"
          context.response.print "shadowed"
          context.response.close
        end,
        :show,
        :web,
        Amber::Router::Scope.new,
        "ShadowedController"
      ))
    end
  end

  # Answers a filler route: a short `text/plain` body (AC0 and AC1), or with
  # *trims_response_headers* the health-check shape, `200` with an empty body and so no
  # `Content-Type` (only the `Content-Length: 0` the standard library adds remains).
  def filler_handler(trims_response_headers : Bool) : HTTP::Server::Context ->
    if trims_response_headers
      ->(context : HTTP::Server::Context) { context.response.close }
    else
      ->(context : HTTP::Server::Context) do
        context.response.content_type = "text/plain"
        context.response.print "unused"
        context.response.close
      end
    end
  end

  def install_routes(filler_routes : Int32, trims_response_headers : Bool = false) : Nil
    handler = filler_handler(trims_response_headers)
    filler_routes.times do |index|
      Amber::Server.router.add(Amber::Route.new(
        "GET",
        "/bench/filler/#{index}/:id",
        handler,
        :show,
        :web,
        Amber::Router::Scope.new,
        "FillerController"
      ))
    end
    add_route("/bench/json-decode-only", BaselineController)
    add_route("/bench/validated", ValidatedController)
  end

  def emit_payloads(directory : String) : Nil
    Dir.mkdir_p(directory)
    cbor = Amber::Schema::CBOR.encode(PAYLOAD)
    File.write(File.join(directory, "request.json"), PAYLOAD.to_json)
    File.write(File.join(directory, "request.cbor"), cbor)
    File.write(File.join(directory, "request.cose"), Amber::Schema::COSE.encrypt0(cbor, KEY_PROVIDER))
  end

  # Benchmark builds only (`-Dbenchmark_diagnostics`): each SIGUSR1 appends one
  # tab-separated line of collector statistics to `path`, so the Round 28
  # harness can read allocation per request without adding a route to the
  # measured table. Columns: unix_ms, heap_size, free_bytes, unmapped_bytes,
  # bytes_since_gc, total_bytes, gc_no, slot_miss (responses that found the
  # request slot pool empty; 0 with request slots off).
  def record_collector_statistics_on_signal(path : String, request_slot_pool : Amber::Server::RequestSlotPool? = nil) : Nil
    {% if flag?(:benchmark_diagnostics) %}
      Signal::USR1.trap do
        stats = GC.stats
        collections = GC.prof_stats.gc_no
        File.open(path, "a") do |file|
          file << Time.utc.to_unix_ms << '\t' << stats.heap_size << '\t' << stats.free_bytes << '\t'
          slot_miss_count = request_slot_pool ? request_slot_pool.slot_miss_count : 0_i64
          file << stats.unmapped_bytes << '\t' << stats.bytes_since_gc << '\t' << stats.total_bytes << '\t' << collections
          file << '\t' << slot_miss_count << '\n'
        end
      end
    {% end %}
  end

  # Benchmark builds only (`-Dbenchmark_memory_census`): each SIGUSR2 appends a census of the
  # reachable heap, fiber stacks and Beryl buffers to *path* (see `memory_census.cr`).
  def install_memory_census(path : String) : Nil
    {% if flag?(:benchmark_memory_census) %}
      Amber::Benchmarks::MemoryCensus.install(path)
    {% else %}
      raise ArgumentError.new("--memory-census needs a build with -Dbenchmark_memory_census")
    {% end %}
  end

  # Raised when the server is asked for TLS but the binary was built without a TLS library.
  class TLSNotBuiltIn < Exception
    def initialize
      super("this build has no TLS listener; build with -Dbenchmark_tls_openssl or -Dbenchmark_tls_beryl")
    end
  end

  # OpenSSL's control code behind the SSL_CTX_set1_groups_list macro.
  SSL_CTRL_SET_GROUPS_LIST = 92

  # The OpenSSL listener's groups when `--tls-groups` is not given (AC1's setting).
  LIST_OF_DEFAULT_OPENSSL_GROUPS = ["X25519", "P-256"]

  # Raised for a `--tls-groups` name the binary's TLS library does not know.
  class UnknownTLSGroup < Exception
    def initialize(group_name : String)
      super("unknown TLS group #{group_name.inspect} for #{SchemaContractHTTP.tls_library}")
    end
  end

  # The runtime settings AC3 varies on one binary. Every value left nil keeps the library's
  # default, so a run without the AC3 flags serves exactly as AC1's did.
  record ServerSettings,
    serves_http2 : Bool = false,
    list_of_tls_groups : Array(String)? = nil,
    hpack_table_size : Int32? = nil,
    max_concurrent_streams : Int32? = nil,
    trims_response_headers : Bool = false do
    # The HTTP/2 settings for `--http2`. A measured run sends far more than the preset's
    # 10,000 streams over one connection, so the graceful GOAWAY that closes a connection
    # after its last stream is moved out of reach (h2load opens no new connection after
    # one); held idle connections stay open for the whole idle cell.
    def http2_config : Amber::Configuration::HTTP2Config
      config = Amber::Configuration::HTTP2Config.new
      config.header_table_size = hpack_table_size
      config.max_concurrent_streams = max_concurrent_streams
      config.max_streams_per_connection = 1_000_000_000
      config.idle_timeout_seconds = 3_600.0
      config.validate!
      config
    end

    # Describes the settings for the READY line: what the server advertises in its
    # SETTINGS frame and which groups its TLS listener takes, in order.
    def describe(io : IO) : Nil
      io << " http2=" << (serves_http2 ? "on" : "off")
      if serves_http2
        limits = Amber::HTTP2::ConnectionPolicy.limits_for(http2_config)
        io << " settings_header_table_size=" << limits.hpack_limits.max_table_bytes
        io << " settings_max_concurrent_streams=" << limits.max_concurrent_streams
        io << " settings_initial_window_size=" << limits.initial_window_size
        io << " settings_max_header_list_size=" << limits.max_header_list_bytes
        io << " max_streams_per_connection=" << limits.max_streams_per_connection
      end
      groups = list_of_tls_groups
      io << " tls_groups=" << (groups ? groups.join(',') : "library-default")
      io << " trimmed_response_headers=" << trims_response_headers
    end
  end

  # Names the TLS library compiled into this binary, for the READY line the harness records.
  def tls_library : String
    {% if flag?(:benchmark_tls_openssl) %}
      "openssl-#{LibSSL::OPENSSL_VERSION}"
    {% elsif flag?(:benchmark_tls_beryl) %}
      "beryl-#{::Beryl::VERSION}"
    {% else %}
      "none"
    {% end %}
  end

  # A TCP listener that sets TCP_NODELAY on every accepted connection, as Amber's Beryl
  # listener does, so both TLS chains run with the same socket options.
  class NoDelayTCPServer < TCPServer
    def accept? : TCPSocket?
      socket = super
      socket.tcp_nodelay = true if socket
      socket
    end
  end

  # Binds *server* over TLS 1.3 with the PEM *key_file* and *cert_file*, using the library this
  # binary was built with. Both listeners run each handshake in its connection's fiber, prefer
  # TLS_AES_128_GCM_SHA256, and refuse TLS 1.2 and older. *list_of_tls_groups* names the
  # key-exchange groups the listener takes, in order; nil keeps X25519 then P-256 on OpenSSL
  # (AC1) and the library's order on Beryl (X25519MLKEM768 first from Beryl 7ae0e3b on).
  def bind_tls(server : HTTP::Server, host : String, port : Int32, key_file : String, cert_file : String,
               list_of_tls_groups : Array(String)? = nil) : Socket::IPAddress
    {% if flag?(:benchmark_tls_openssl) %}
      context = OpenSSL::SSL::Context::Server.new
      context.certificate_chain = cert_file
      context.private_key = key_file
      context.add_options(OpenSSL::SSL::Options::NO_SSL_V3 | OpenSSL::SSL::Options::NO_TLS_V1 |
                          OpenSSL::SSL::Options::NO_TLS_V1_1 | OpenSSL::SSL::Options::NO_TLS_V1_2 |
                          OpenSSL::SSL::Options::CIPHER_SERVER_PREFERENCE)
      context.cipher_suites = "TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_256_GCM_SHA384"
      groups = (list_of_tls_groups || LIST_OF_DEFAULT_OPENSSL_GROUPS).join(':')
      if LibSSL.ssl_ctx_ctrl(context, SSL_CTRL_SET_GROUPS_LIST, 0, groups.to_unsafe.as(Void*)) != 1
        raise OpenSSL::Error.new("SSL_CTX_set1_groups_list(#{groups})")
      end
      # One session ticket per handshake, as Beryl sends (OpenSSL's TLS 1.3 default is two).
      if LibBenchmarkSSL.ssl_ctx_set_num_tickets(context, 1) != 1
        raise OpenSSL::Error.new("SSL_CTX_set_num_tickets(1)")
      end
      tcp_server = NoDelayTCPServer.new(host, port)
      tls_server = OpenSSL::SSL::Server.new(tcp_server, context)
      tls_server.start_immediately = false # HTTP::Server runs the handshake in the connection's fiber
      server.bind(tls_server)
      tcp_server.local_address
    {% elsif flag?(:benchmark_tls_beryl) %}
      if list_of_tls_groups
        # Amber's listener with the context's group list replaced, as Amber::TLS::Backend.bind_listener
        # builds it otherwise (ALPN h2 then http/1.1, TCP_NODELAY, no SO_REUSEPORT).
        context = Amber::TLS::Backend.server_context(key_file, cert_file)
        context.list_of_groups = list_of_tls_groups.map { |name| beryl_group(name) }
        tcp_server = TCPServer.new(host, port, reuse_port: false)
        tls_server = ::Beryl::TLS::Server.new(tcp_server, context)
        tls_server.tcp_nodelay = true
        server.bind(tls_server)
        tcp_server.local_address
      else
        Amber::TLS::Backend.bind_listener(server, host, port, key_file, cert_file, false, true)
      end
    {% else %}
      raise TLSNotBuiltIn.new
    {% end %}
  end

  {% if flag?(:benchmark_tls_beryl) %}
    # Returns Beryl's group for a name as `--tls-groups` writes it (`X25519MLKEM768`, `X25519`).
    def beryl_group(name : String) : ::Beryl::TLS::NamedGroup
      ::Beryl::TLS::NamedGroup.parse?(name) || raise UnknownTLSGroup.new(name)
    end
  {% end %}

  # The `server.request_slots` settings an app started in this environment would have: the
  # defaults with the `AMBER_SERVER_REQUEST_SLOTS_*` environment overrides applied, validated.
  def request_slots_config : Amber::Configuration::RequestSlotsConfig
    app_config = Amber::Configuration::AppConfig.new
    Amber::Configuration::EnvOverride.apply_all(app_config)
    request_slots = app_config.server.request_slots
    request_slots.validate!
    request_slots
  end

  # Returns Amber's server for *settings*, as an app runs it: HTTP/2 by ALPN and prior-knowledge
  # h2c for `--http2`, else HTTP/1.1 only, both through Amber's request loop, with
  # *request_slot_pool* (nil with request slots off).
  def http_server(pipeline : HTTP::Handler, settings : ServerSettings, request_slots : Amber::Configuration::RequestSlotsConfig,
                  request_slot_pool : Amber::Server::RequestSlotPool?) : HTTP::Server
    buffer_bytesize = request_slot_pool ? request_slot_pool.buffer_bytesize : request_slots.buffer_bytesize
    http2_config = if settings.serves_http2
                     settings.http2_config
                   else
                     config = Amber::Configuration::HTTP2Config.new
                     config.enabled = false
                     config
                   end
    Amber::HTTP2::DualProtocolServer.new(pipeline, http2_config, request_slot_pool, buffer_bytesize)
  end

  def run(host : String, port : Int32, filler_routes : Int32, payload_directory : String?, gc_stats_path : String? = nil,
          tls_key_file : String? = nil, tls_cert_file : String? = nil, shadowed_routes : Int32 = 0,
          settings : ServerSettings = ServerSettings.new, memory_census_path : String? = nil) : Nil
    Amber::Schema::COSE.configure(KEY_PROVIDER)
    emit_payloads(payload_directory) if payload_directory
    install_routes(filler_routes, settings.trims_response_headers)
    raise ArgumentError.new("--shadowed-routes cannot exceed --filler-routes") if shadowed_routes > filler_routes
    install_shadowed_routes(shadowed_routes)
    request_slots = request_slots_config
    request_slot_pool = Amber::Server.instance.build_request_slot_pool(request_slots, 0)
    record_collector_statistics_on_signal(gc_stats_path, request_slot_pool) if gc_stats_path
    install_memory_census(memory_census_path) if memory_census_path

    pipeline = Amber::Pipe::Pipeline.new
    pipeline.prepare_pipelines
    server = http_server(pipeline, settings, request_slots, request_slot_pool)
    transport = "http"
    address = if tls_key_file && tls_cert_file
                transport = "https"
                bind_tls(server, host, port, tls_key_file, tls_cert_file, settings.list_of_tls_groups)
              else
                server.bind_tcp(host, port, false)
              end
    Signal::INT.trap { server.close }
    Signal::TERM.trap { server.close }
    ready_line = String.build do |io|
      io << "READY " << address << " filler_routes=" << filler_routes << " shadowed_routes=" << shadowed_routes
      io << " scope=full_http_schema_contract transport=" << transport << " tls_library=" << tls_library
      settings.describe(io)
    end
    STDOUT.puts "SLOTS #{Amber::Server.describe_request_slots(request_slots, request_slot_pool)}"
    STDOUT.puts ready_line
    STDOUT.flush
    server.listen
  end
end

host = "127.0.0.1"
port = 41021
filler_routes = 1_000
payload_directory = nil.as(String?)
gc_stats_path = nil.as(String?)
tls_key_file = nil.as(String?)
tls_cert_file = nil.as(String?)
shadowed_routes = 0
serves_http2 = false
list_of_tls_groups = nil.as(Array(String)?)
hpack_table_size = nil.as(Int32?)
max_concurrent_streams = nil.as(Int32?)
trims_response_headers = false
memory_census_path = nil.as(String?)

OptionParser.parse do |parser|
  parser.banner = "Usage: schema_contract_http_server [options]"
  parser.on("--host=HOST", "Bind host") { |value| host = value }
  parser.on("--port=PORT", "Bind port") { |value| port = value.to_i }
  parser.on("--filler-routes=COUNT", "Additional routes in the application table") { |value| filler_routes = value.to_i }
  parser.on("--shadowed-routes=COUNT", "Unreachable routes drawn after the filler routes (AC1 pruning cells)") { |value| shadowed_routes = value.to_i }
  parser.on("--emit-payloads=PATH", "Write matched JSON, CBOR, and COSE request bodies") { |value| payload_directory = value }
  parser.on("--gc-stats=PATH", "Benchmark builds: append collector statistics to PATH on SIGUSR1") { |value| gc_stats_path = value }
  parser.on("--memory-census=PATH", "Benchmark builds: append a memory census to PATH on SIGUSR2") { |value| memory_census_path = value }
  parser.on("--tls-key=PATH", "Serve HTTPS (TLS 1.3) with this PEM private key; needs --tls-cert") { |value| tls_key_file = value }
  parser.on("--tls-cert=PATH", "Serve HTTPS (TLS 1.3) with this PEM certificate chain; needs --tls-key") { |value| tls_cert_file = value }
  parser.on("--http2", "Serve with Amber::HTTP2::DualProtocolServer: h2 by ALPN, prior-knowledge h2c, HTTP/1.1 otherwise") { serves_http2 = true }
  parser.on("--tls-groups=LIST", "Comma-separated key-exchange groups the TLS listener takes, in order (X25519MLKEM768,X25519)") { |value| list_of_tls_groups = value.split(',') }
  parser.on("--hpack-table-size=BYTES", "HTTP/2 SETTINGS_HEADER_TABLE_SIZE the server advertises (0 turns the dynamic table off)") { |value| hpack_table_size = value.to_i }
  parser.on("--max-concurrent-streams=N", "HTTP/2 SETTINGS_MAX_CONCURRENT_STREAMS the server advertises") { |value| max_concurrent_streams = value.to_i }
  parser.on("--trim-response-headers", "Answer the filler routes (P0) with an empty body and no Content-Type") { trims_response_headers = true }
end

abort "--tls-key and --tls-cert go together" if tls_key_file.nil? != tls_cert_file.nil?

settings = Amber::Benchmarks::SchemaContractHTTP::ServerSettings.new(serves_http2, list_of_tls_groups, hpack_table_size,
  max_concurrent_streams, trims_response_headers)
Amber::Benchmarks::SchemaContractHTTP.run(host, port, filler_routes, payload_directory, gc_stats_path, tls_key_file, tls_cert_file,
  shadowed_routes, settings, memory_census_path)
