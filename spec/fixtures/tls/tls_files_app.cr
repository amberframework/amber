# Compiled and run by spec/amber/ssl/tls_files_together_spec.cr.
#
# A whole Amber app that requires "amber/tls". `walk` prints what
# `Amber::Server#check_listener_settings!` answers for every pair of values
# of the two `server.ssl` files. `serve KEY CERT` starts the server with that
# pair (`-` leaves a file out) and prints what answers on its port. With
# just `serve` the app uses the settings it loaded at startup.
require "../../../src/amber"
require "../../../src/amber/tls"
require "../../support/tls_file_pairs"
require "http/client/response"

# Reports the scheme seen by an action behind the real listener.
class TLSSchemeProbe < Amber::Controller::Base
  # Returns the request scheme.
  def index : String
    request.scheme
  end
end

# Verifies the generated certificate and reads an actual HTTPS response.
private def https_response(port : UInt16) : String
  context = Beryl::TLS::Context::Client.new
  context.ca_certificates = "ca.pem"
  context.alpn_protocols = ["http/1.1"]
  TCPSocket.open("127.0.0.1", port) do |peer|
    peer.read_timeout = 5.seconds
    peer.write_timeout = 5.seconds
    socket = Beryl::TLS::Socket::Client.new(peer, context, hostname: "localhost")
    begin
      socket << "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
      socket.flush
      response = HTTP::Client::Response.from_io(socket)
      "#{response.status_code} #{response.body}"
    ensure
      socket.close
    end
  end
end

private def set_files(key_file : String?, cert_file : String?) : Nil
  Amber.settings.ssl_key_file = key_file
  Amber.settings.ssl_cert_file = cert_file
end

# Sends the ClientHello of a client that offers only TLS 1.2: Amber's HTTPS
# listener answers it with an alert (record type 21) and its plain listener
# with an HTTP/1.1 status line, so one byte tells them apart.
private def protocol_answering_on(port : Int32) : String
  hello_body = Bytes[3, 3] + Bytes.new(32, 9) + Bytes[0, 0, 2, 0xC0, 0x2F, 1, 0, 0, 0]
  hello = Bytes[1, 0, 0, hello_body.size.to_u8] + hello_body
  client = TCPSocket.new("127.0.0.1", port)
  client.read_timeout = 5.seconds
  client.write(Bytes[22, 3, 1, 0, hello.size.to_u8] + hello)
  client.write("\r\n\r\n".to_slice)
  client.flush
  case first_byte = client.read_byte
  when 21            then "https"
  when 'H'.ord.to_u8 then "http"
  else                    "byte #{first_byte.inspect}"
  end
ensure
  client.try &.close
end

case ARGV[0]
when "walk"
  key_path, cert_path = ARGV[1], ARGV[2]
  TLSFilePairs.each(key_path, cert_path) do |name, key_file, cert_file|
    set_files(key_file, cert_file)
    STDOUT.puts "#{name}=#{TLSFilePairs.outcome_of(Amber::Server.instance).to_json}"
  end
when "serve"
  if ARGV.size > 1
    set_files(ARGV[1] == "-" ? nil : ARGV[1], ARGV[2] == "-" ? nil : ARGV[2])
  else
    Amber::Server.configure do
      routes :web do
        get "/", TLSSchemeProbe, :index
      end
    end
  end
  free_port = TCPServer.open("127.0.0.1", 0, &.local_address.port)
  Amber.settings.host = "127.0.0.1"
  Amber.settings.port = free_port
  refusal = Channel(String).new
  spawn(name: "tls files app server") do
    Amber::Server.start
  rescue error : Amber::Exceptions::ConfigurationError
    refusal.send("refused: #{error.message}")
  end
  answer = nil
  deadline = Time.instant + 20.seconds
  until answer || Time.instant > deadline
    select
    when message = refusal.receive
      answer = message
    when timeout(50.milliseconds)
      begin
        answer = protocol_answering_on(free_port)
      rescue Socket::ConnectError
        # The server is still starting.
      end
    end
  end
  answer = https_response(free_port.to_u16) if ARGV.size == 1 && answer == "https"
  STDOUT.puts "answer=#{(answer || "nothing answered in 20 seconds").to_json}"
end
