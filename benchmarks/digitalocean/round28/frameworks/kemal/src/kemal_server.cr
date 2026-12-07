# Round 28 AC6 peer: Kemal on stock Crystal serving the AC6 workload (INTERFACE.md): 1,000 filler
# routes plus /bench/json-decode-only and /bench/validated, as
# benchmarks/schema_contract_http_server.cr registers them. Reads PORT, MODE (tls|plain),
# TLS_CERT, TLS_KEY and BIND once, at boot.
require "json"
require "openssl"
require "uuid"
require "kemal"

module Round28Kemal
  FILLER_ROUTE_COUNT = 1_000

  # OpenSSL's control code behind the SSL_CTX_set1_groups_list macro.
  SSL_CTRL_SET_GROUPS_LIST = 92

  # Raised when the environment names a mode this server does not have.
  class UnknownModeError < Exception
  end

  # Amber's RequestContract: Strict refuses unknown properties, and every field is required.
  struct RequestContract
    include JSON::Serializable
    include JSON::Serializable::Strict

    getter request_id : String
    getter account_id : String
    getter email : String
    getter quantity : Int32
    getter active : Bool
    getter priority : Int32
    getter tags : Array(String)
    getter note : String

    # RequestContract's rules: request_id 20..40 characters, account_id a UUID, email Amber's
    # loose email shape, quantity 1..100, priority one of 1, 2, 3, note at most 200 characters.
    def valid? : Bool
      request_id.size.in?(20..40) && !UUID.parse?(account_id).nil? && loose_email?(email) &&
        quantity.in?(1..100) && priority.in?(1..3) && note.size <= 200
    end

    # Amber::Support::TextFormats.loose_email?: one @, a non-empty local part, no whitespace,
    # and a dot in the domain after its first character and before its last.
    private def loose_email?(text : String) : Bool
      local_part, separator, domain = text.partition('@')
      return false if separator.empty? || local_part.empty? || domain.empty?
      return false if domain.includes?('@') || text.each_char.any?(&.whitespace?)

      dot_index = domain.byte_index('.', 1)
      !dot_index.nil? && dot_index + 1 < domain.bytesize
    end
  end

  # The reply, in the field order Amber writes.
  struct Acknowledgement
    include JSON::Serializable

    getter request_id : String
    getter account_id : String
    getter quantity : Int32
    getter active : Bool
    getter tag_count : Int32

    def initialize(contract : RequestContract)
      @request_id = contract.request_id
      @account_id = contract.account_id
      @quantity = contract.quantity
      @active = contract.active
      @tag_count = contract.tags.size
    end
  end

  # A TCP listener that sets TCP_NODELAY on every accepted connection.
  class NoDelayTCPServer < TCPServer
    def accept? : TCPSocket?
      socket = super
      socket.tcp_nodelay = true if socket
      socket
    end
  end

  # The boot-time settings, read from the environment once.
  record Settings, mode : String, bind : String, port : Int32, tls_cert : String?, tls_key : String? do
    def self.from_environment : Settings
      mode = ENV["MODE"]? || "tls"
      raise UnknownModeError.new("MODE must be tls or plain, got #{mode}") unless mode.in?("tls", "plain")
      bind = ENV["BIND"]? || (mode == "plain" ? "127.0.0.1" : "0.0.0.0")
      new(mode, bind, (ENV["PORT"]? || "41021").to_i, ENV["TLS_CERT"]?, ENV["TLS_KEY"]?)
    end
  end

  def self.decode_contract(context : HTTP::Server::Context) : RequestContract?
    body = context.request.body
    return unless body

    RequestContract.from_json(body)
  rescue JSON::ParseException
    nil
  end

  def self.acknowledge(context : HTTP::Server::Context, contract : RequestContract) : String
    context.response.content_type = "application/json"
    Acknowledgement.new(contract).to_json
  end

  def self.refuse(context : HTTP::Server::Context) : String
    context.response.status_code = 422
    ""
  end

  def self.draw_routes : Nil
    FILLER_ROUTE_COUNT.times do |index|
      get "/bench/filler/#{index}/:id" do |context|
        context.response.content_type = "text/plain"
        "unused"
      end
    end

    post "/bench/json-decode-only" do |context|
      if contract = decode_contract(context)
        acknowledge(context, contract)
      else
        refuse(context)
      end
    end

    post "/bench/validated" do |context|
      contract = decode_contract(context)
      if contract && contract.valid?
        acknowledge(context, contract)
      else
        refuse(context)
      end
    end
  end

  # TLS 1.3 only, TLS_AES_128_GCM_SHA256 first with server preference, X25519 then P-256.
  def self.tls_context(cert_file : String, key_file : String) : OpenSSL::SSL::Context::Server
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
    context
  end

  def self.bind_listener(server : HTTP::Server, settings : Settings) : Nil
    tcp_server = NoDelayTCPServer.new(settings.bind, settings.port)
    cert_file = settings.tls_cert
    key_file = settings.tls_key
    if settings.mode == "tls"
      raise ArgumentError.new("TLS_CERT and TLS_KEY are required in tls mode") unless cert_file && key_file
      tls_server = OpenSSL::SSL::Server.new(tcp_server, tls_context(cert_file, key_file))
      tls_server.start_immediately = false # HTTP::Server runs the handshake in the connection's fiber
      server.bind(tls_server)
    else
      server.bind(tcp_server)
    end
  end

  def self.run : Nil
    settings = Settings.from_environment
    Kemal.config.logging = false      # request logging off on every AC6 framework
    Kemal.config.serve_static = false # the app has no public folder
    draw_routes
    Kemal.run(settings.port, args: [] of String) do |config|
      if server = config.server
        bind_listener(server, settings)
      end
    end
  end
end

Round28Kemal.run
