require "option_parser"
require "../src/amber"
# Round 28 card AC1 measures TLS 1.3 on both dependency chains. A benchmark build picks its TLS
# library at compile time, so each binary links only its own chain:
#   -Dbenchmark_tls_openssl  stock Crystal's OpenSSL listener (the old chain)
#   -Dbenchmark_tls_beryl    Amber's own listener, `amber/tls` on Beryl (the new chain)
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

  def install_routes(filler_routes : Int32) : Nil
    filler_routes.times do |index|
      Amber::Server.router.add(Amber::Route.new(
        "GET",
        "/bench/filler/#{index}/:id",
        ->(context : HTTP::Server::Context) do
          context.response.content_type = "text/plain"
          context.response.print "unused"
          context.response.close
        end,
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
  # bytes_since_gc, total_bytes, gc_no.
  def record_collector_statistics_on_signal(path : String) : Nil
    {% if flag?(:benchmark_diagnostics) %}
      Signal::USR1.trap do
        stats = GC.stats
        collections = GC.prof_stats.gc_no
        File.open(path, "a") do |file|
          file << Time.utc.to_unix_ms << '\t' << stats.heap_size << '\t' << stats.free_bytes << '\t'
          file << stats.unmapped_bytes << '\t' << stats.bytes_since_gc << '\t' << stats.total_bytes << '\t' << collections << '\n'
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
  # TLS_AES_128_GCM_SHA256 with X25519 (Beryl's first choices), and refuse TLS 1.2 and older.
  def bind_tls(server : HTTP::Server, host : String, port : Int32, key_file : String, cert_file : String) : Socket::IPAddress
    {% if flag?(:benchmark_tls_openssl) %}
      context = OpenSSL::SSL::Context::Server.new
      context.certificate_chain = cert_file
      context.private_key = key_file
      context.add_options(OpenSSL::SSL::Options::NO_SSL_V3 | OpenSSL::SSL::Options::NO_TLS_V1 |
                          OpenSSL::SSL::Options::NO_TLS_V1_1 | OpenSSL::SSL::Options::NO_TLS_V1_2 |
                          OpenSSL::SSL::Options::CIPHER_SERVER_PREFERENCE)
      context.cipher_suites = "TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_256_GCM_SHA384"
      list_of_groups = "X25519:P-256"
      if LibSSL.ssl_ctx_ctrl(context, SSL_CTRL_SET_GROUPS_LIST, 0, list_of_groups.to_unsafe.as(Void*)) != 1
        raise OpenSSL::Error.new("SSL_CTX_set1_groups_list(#{list_of_groups})")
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
      Amber::TLS::Backend.bind_listener(server, host, port, key_file, cert_file, false, true)
    {% else %}
      raise TLSNotBuiltIn.new
    {% end %}
  end

  def run(host : String, port : Int32, filler_routes : Int32, payload_directory : String?, gc_stats_path : String? = nil,
          tls_key_file : String? = nil, tls_cert_file : String? = nil, shadowed_routes : Int32 = 0,
          memory_census_path : String? = nil) : Nil
    Amber::Schema::COSE.configure(KEY_PROVIDER)
    emit_payloads(payload_directory) if payload_directory
    install_routes(filler_routes)
    raise ArgumentError.new("--shadowed-routes cannot exceed --filler-routes") if shadowed_routes > filler_routes
    install_shadowed_routes(shadowed_routes)
    record_collector_statistics_on_signal(gc_stats_path) if gc_stats_path
    install_memory_census(memory_census_path) if memory_census_path

    pipeline = Amber::Pipe::Pipeline.new
    pipeline.prepare_pipelines
    server = HTTP::Server.new(pipeline)
    transport = "http"
    address = if tls_key_file && tls_cert_file
                transport = "https"
                bind_tls(server, host, port, tls_key_file, tls_cert_file)
              else
                server.bind_tcp(host, port, false)
              end
    Signal::INT.trap { server.close }
    Signal::TERM.trap { server.close }
    puts "READY #{address} filler_routes=#{filler_routes} shadowed_routes=#{shadowed_routes} scope=full_http_schema_contract transport=#{transport} tls_library=#{tls_library}"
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
end

abort "--tls-key and --tls-cert go together" if tls_key_file.nil? != tls_cert_file.nil?

Amber::Benchmarks::SchemaContractHTTP.run(host, port, filler_routes, payload_directory, gc_stats_path, tls_key_file, tls_cert_file, shadowed_routes,
  memory_census_path)
