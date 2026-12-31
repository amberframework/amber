require "../../../src/amber/tls"

# A mail server for spec/fixtures/tls/https_app.cr that writes down each
# conversation, line by line and with its line endings, and says which lines
# crossed inside TLS. One server holds the conversations it is given, in
# order, on one port, so a delivery after a refused one shows that the same
# server is reached again.
class RecordingMailServer
  {% if flag?(:use_openssl) %}
    alias ServerContext = Beryl::TLS::Context::Server | OpenSSL::SSL::Context::Server
  {% else %}
    alias ServerContext = Beryl::TLS::Context::Server
  {% end %}

  # What the server does in one conversation. *starttls_reply* answers
  # STARTTLS; `nil` ends the server's side in its place and reads on.
  # *list_of_extensions* follows the first EHLO reply line inside TLS.
  record Script,
    is_implicit_tls : Bool = false,
    report_version : Bool = false,
    stop_after : String? = nil,
    starttls_reply : String? = "220 ready\r\n",
    list_of_extensions : Array(String) = [] of String

  # The body line every recorded email ends with.
  BODY = "recorded body"

  getter port : Int32

  @transcripts = Channel(Array(String)).new(1)

  def initialize(chain_file : String, key_file : String, list_of_scripts : Array(Script), @context : ServerContext = Beryl::TLS::Context::Server.new)
    @context.certificate_chain = chain_file
    @context.private_key = key_file
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.local_address.port
    spawn(name: "recording mail server") { serve(list_of_scripts) }
  end

  # Waits for the next conversation to end and returns its lines in order:
  # `clear client: ` or `TLS server: ` and so on, then the line. The message
  # is one entry, its last body line and the terminating dot.
  def next_transcript : Array(String)
    select
    when transcript = @transcripts.receive
      transcript
    when timeout(10.seconds)
      ["no conversation ended within 10 s"]
    end
  end

  private def serve(list_of_scripts : Array(Script)) : Nil
    list_of_scripts.each do |script|
      connection = @server.accept
      connection.read_timeout = 5.seconds
      conversation = Conversation.new(connection, @context, script)
      conversation.perform
      @transcripts.send(conversation.transcript)
    end
  ensure
    @server.close
  end

  private class Conversation
    getter transcript = [] of String

    @io : IO
    @layer = "clear"

    def initialize(@connection : TCPSocket, @context : ServerContext, @script : Script)
      @io = @connection
    end

    def perform : Nil
      start_tls if @script.is_implicit_tls
      say "220 recording ESMTP\r\n"
      while line = hear
        break unless answer(line)
      end
    rescue Amber::TLS::WireError | Beryl::Error
      @transcript << "#{@layer} failed"
    ensure
      begin
        @io.close
      rescue Amber::TLS::WireError | Beryl::Error
      end
      @connection.close
    end

    # Answers *line* and returns whether the conversation goes on.
    private def answer(line : String) : Bool
      case line.rchop("\r\n")
      when .starts_with?("EHLO ")
        say_extensions
      when "STARTTLS"
        reply = @script.starttls_reply
        if reply
          say reply
          start_tls if reply.starts_with?("220")
        else
          @connection.close_write
        end
      when "AUTH LOGIN"
        say "334 VXNlcm5hbWU6\r\n"
        hear
        say "334 UGFzc3dvcmQ6\r\n"
        hear
        say "235 accepted\r\n"
      when "AUTH PLAIN"
        say "334 \r\n"
        hear
        say "235 accepted\r\n"
      when "DATA"
        say "354 go on\r\n"
        hear_message
        return false if @script.stop_after == @transcript.last
        say "250 queued\r\n"
      when "QUIT"
        return false if @script.stop_after == @transcript.last
        say "221 bye\r\n"
        return false
      else
        say "250 ok\r\n"
      end
      true
    end

    private def say_extensions : Nil
      list_of_extensions = @layer == "clear" ? ["STARTTLS"] : @script.list_of_extensions
      list_of_lines = ["recording"] + list_of_extensions
      list_of_lines.each_with_index(1) do |text, number|
        say "250#{number == list_of_lines.size ? ' ' : '-'}#{text}\r\n"
      end
    end

    private def say(line : String) : Nil
      @transcript << "#{@layer} server: #{line}"
      @io << line
      @io.flush
    end

    private def hear : String?
      line = @io.gets(chomp: false)
      @transcript << "#{@layer} client: #{line}" if line
      line
    end

    private def hear_message : Nil
      last_line = ""
      while line = @io.gets(chomp: false)
        break if line == ".\r\n"
        last_line = line
      end
      @transcript << "#{@layer} client: #{last_line}#{line}"
    end

    private def open_session(context : Beryl::TLS::Context::Server) : String
      socket = Beryl::TLS::Socket::Server.new(@connection, context, sync_close: true)
      @io = socket
      socket.tls_version
    end

    {% if flag?(:use_openssl) %}
      private def open_session(context : OpenSSL::SSL::Context::Server) : String
        socket = OpenSSL::SSL::Socket::Server.new(@connection, context, sync_close: true)
        @io = socket
        socket.tls_version
      end
    {% end %}

    # Finishes the handshake before the next line is written or read.
    private def start_tls : Nil
      @layer = "TLS handshake"
      version = open_session(@context)
      @transcript << version if @script.report_version
      @layer = "TLS"
    end
  end
end
