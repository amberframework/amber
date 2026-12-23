require "digest/sha256"
require "../../spec_helper"

# Reading `HTTP::Request#method` leaves the body as readable as it was (#1597).

private EIGHT_MIB      = 8 * 1024 * 1024
private NINE_MIB       = 9 * 1024 * 1024
private BOUNDARY       = "AmberMethodBoundary"
private FORM_TYPE      = "application/x-www-form-urlencoded"
private MULTIPART_TYPE = "multipart/form-data; boundary=#{BOUNDARY}"

# A body that streams: it can be read once and never rewound.
private class StreamingBody < IO
  getter bytes_read = 0

  def initialize(content : String)
    @content = IO::Memory.new(content)
  end

  def read(slice : Bytes) : Int32
    count = @content.read(slice)
    @bytes_read += count
    count
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("StreamingBody is read-only")
  end
end

# Reports what an action can read, without holding the body in memory.
class MethodKeepsBodyController < Amber::Controller::Base
  class_property calls = 0

  def raw
    self.class.calls += 1
    digest = Digest::SHA256.new
    byte_count = 0_i64
    if body = request.body
      buffer = Bytes.new(16_384)
      while (count = body.read(buffer)) > 0
        digest.update(buffer[0, count])
        byte_count += count
      end
    end
    "#{request.method} #{byte_count} #{digest.hexfinal}"
  end

  def fields
    self.class.calls += 1
    upload = params.files["upload"]?
    "#{request.method} note=#{params["note"]?} file=#{upload ? upload.file.size : "none"}"
  end

  # Answers without reading the body.
  def ignore
    self.class.calls += 1
    "#{request.method} ignored"
  end
end

# Records the method on each request line and echoes the body.
private class RecordRequestLineMethods
  include HTTP::Handler

  getter list_of_methods = [] of String

  def call(context : HTTP::Server::Context)
    @list_of_methods << context.request.request_line_method
    if body = context.request.body
      IO.copy(body, context.response)
    end
  end
end

# A multipart body *bytesize* bytes long: a `_method` field when *override*
# is given, a `note` field, and one file of `x` bytes.
private def multipart_of(bytesize : Int32, override : String? = nil) : String
  String.build(bytesize) do |io|
    io << "--" << BOUNDARY << "\r\nContent-Disposition: form-data; name=\"_method\"\r\n\r\n" << override << "\r\n" if override
    io << "--" << BOUNDARY << "\r\nContent-Disposition: form-data; name=\"note\"\r\n\r\nhello\r\n"
    io << "--" << BOUNDARY << "\r\nContent-Disposition: form-data; name=\"upload\"; filename=\"a.bin\"\r\n\r\n"
    tail = "\r\n--#{BOUNDARY}--\r\n"
    (bytesize - io.bytesize - tail.bytesize).times { io << 'x' }
    io << tail
  end
end

# A URL-encoded body *bytesize* bytes long, each value within
# `max_value_bytes`.
private def form_of(bytesize : Int32, override : String = "PUT") : String
  String.build(bytesize) do |io|
    io << "_method=" << override
    until io.bytesize == bytesize
      missing = bytesize - io.bytesize
      if missing < 4
        missing.times { io << '&' }
      else
        io << "&f="
        Math.min(missing - 3, 1_000_000).times { io << 'x' }
      end
    end
  end
end

private def streaming_request(content_type : String, content : String, declares_length : Bool = true, path : String = "/") : {HTTP::Request, StreamingBody}
  headers = HTTP::Headers{"Content-Type" => content_type}
  headers["Content-Length"] = content.bytesize.to_s if declares_length
  body = StreamingBody.new(content)
  {HTTP::Request.new("POST", path, headers, body), body}
end

private def body_text(request : HTTP::Request) : String
  body = request.body
  body ? body.gets_to_end : ""
end

# A Bool, so a failure does not print megabytes.
private def has_every_byte?(request : HTTP::Request, content : String) : Bool
  body_text(request) == content
end

private def method_body_pipeline(*, with_csrf : Bool = false) : Amber::Pipe::Pipeline
  Amber::Server.router.draw :method_body do
    post "/method_body/raw", MethodKeepsBodyController, :raw
    post "/method_body/fields", MethodKeepsBodyController, :fields
    put "/method_body/fields", MethodKeepsBodyController, :fields
    patch "/method_body/fields", MethodKeepsBodyController, :fields
    delete "/method_body/fields", MethodKeepsBodyController, :fields
    get "/method_body/fields", MethodKeepsBodyController, :fields
    post "/method_body/ignore", MethodKeepsBodyController, :ignore
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build :method_body do
    if with_csrf
      plug Amber::Pipe::Session.new
      plug Amber::Pipe::CSRF.new
    end
  end
  pipeline.prepare_pipelines
  MethodKeepsBodyController.calls = 0
  pipeline
end

private def serving(handler : HTTP::Handler, &)
  server = HTTP::Server.new(handler)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "method body spec server") { server.listen }
  begin
    yield address.port
  ensure
    server.close
  end
end

# Posts *content* with a Content-Length, or chunked.
private def post(port : Int32, path : String, content_type : String, content : String, *, chunked : Bool = false) : HTTP::Client::Response
  headers = HTTP::Headers{"Content-Type" => content_type, "Accept" => "application/json"}
  HTTP::Client.post("http://127.0.0.1:#{port}#{path}", headers, chunked ? StreamingBody.new(content) : content)
end

private def raw_answer(content : String) : String
  "POST #{content.bytesize} #{Digest::SHA256.hexdigest(content)}"
end

# Runs the block with smaller or larger limits, then restores them.
private def with_body_limits(form : Int32, multipart : Int64, restore : Int64, &)
  limits = Amber.settings.params
  original = {limits.max_form_body_bytes, limits.max_multipart_body_bytes, limits.max_multipart_restore_bytes}
  begin
    limits.max_form_body_bytes = form
    limits.max_multipart_body_bytes = multipart
    limits.max_multipart_restore_bytes = restore
    yield
  ensure
    limits.max_form_body_bytes, limits.max_multipart_body_bytes, limits.max_multipart_restore_bytes = original
  end
end

private def list_of_body_copies : Array(String)
  Dir.glob(File.join(Amber::Router::File.upload_directory, "amber-multipart-body*")).sort!
end

describe HTTP::Request do
  describe "#method and the request body" do
    context "with a body that can be rewound" do
      it "keeps the same form body, rewindable" do
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => FORM_TYPE}, "name=example&_method=put")
        body = request.body

        request.method.should eq "PUT"

        request.body.should be(body)
        body_text(request).should eq "name=example&_method=put"
        request.body.as(IO).rewind
        body_text(request).should eq "name=example&_method=put"
      end

      it "keeps the position of a body that was partly read" do
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => FORM_TYPE}, "skipped&_method=put")
        request.body.as(IO).skip(8)

        request.method.should eq "PUT"

        body_text(request).should eq "_method=put"
      end

      it "keeps the same multipart body, in memory or in a file" do
        content = multipart_of(1_024, "patch")
        file = File.tempfile("amber-method-body", &.print(content))
        opened_file = File.open(file.path)
        begin
          {IO::Memory.new(content), opened_file}.each do |body|
            request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => MULTIPART_TYPE}, body)

            request.method.should eq "PATCH"

            request.body.should be(body)
            body_text(request).should eq content
            request.delete_uploaded_files
          end
          File.exists?(file.path).should be_true
        ensure
          opened_file.close
          file.delete
        end
      end

      {EIGHT_MIB => "PUT", EIGHT_MIB + 1 => "POST"}.each do |bytesize, method|
        it "keeps every byte of a #{bytesize}-byte form and reads it as #{method}" do
          content = form_of(bytesize)
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => FORM_TYPE}, content)

          request.method.should eq method

          has_every_byte?(request, content).should be_true
          request.body.as(IO).rewind
          has_every_byte?(request, content).should be_true
        end
      end
    end

    context "at the boundary: a configured 2000-byte override budget" do
      it "reads the entire form at the limit and leaves the next byte over the limit unsearched" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_form_body_bytes = 2_000
        {2_000_u16, 2_001_u16}.each do |size|
          content = "_method=PUT&x=" + "a" * (size - 14_u16)
          request, stream = streaming_request(FORM_TYPE, content)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
          request.headers["Content-Length"]?.should eq size.to_s
          stream.bytes_read.should eq 0
          if size == 2_000_u16
            request.method.should eq "PUT"
            stream.bytes_read.should eq 2_000
            request.enforce_form_body_limit
          else
            request.method.should eq "POST"
            stream.bytes_read.should eq 0
            failure = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { request.enforce_form_body_limit }
            failure.status_code.should eq 400
            failure.message.should eq "Request parameters exceed the max_form_body_bytes limit of 2000."
            stream.bytes_read.should eq 0
          end
        end
      end
    end

    context "with a body that streams" do
      {FORM_TYPE, MULTIPART_TYPE}.each do |content_type|
        {EIGHT_MIB => "PUT", EIGHT_MIB + 1 => "POST"}.each do |bytesize, method|
          it "keeps every byte of a #{bytesize}-byte #{content_type} body and reads it as #{method}" do
            content = content_type == FORM_TYPE ? form_of(bytesize) : multipart_of(bytesize, "put")
            content.bytesize.should eq bytesize
            request, body = streaming_request(content_type, content)

            request.method.should eq method

            body.bytes_read.should eq(method == "PUT" ? bytesize : 0)
            has_every_byte?(request, content).should be_true
            request.delete_uploaded_files
          end
        end

        it "leaves a #{content_type} body with no Content-Length unread; the query string and the header still count" do
          content = content_type == FORM_TYPE ? "_method=put&a=1" : multipart_of(1_024, "put")
          {"POST" => {"/", nil}, "PATCH" => {"/?_method=patch", nil}, "DELETE" => {"/", "delete"}}.each do |method, (path, header)|
            request, body = streaming_request(content_type, content, declares_length: false, path: path)
            request.headers[HTTP::Request::OVERRIDE_HEADER] = header if header

            request.method.should eq method

            body.bytes_read.should eq 0
            body_text(request).should eq content
          end
        end

        it "keeps every byte of a #{content_type} body longer than its Content-Length" do
          content = content_type == FORM_TYPE ? "_method=put&a=1" : multipart_of(1_024, "put")
          request, _body = streaming_request(content_type, content)
          request.headers["Content-Length"] = "10"

          request.method.should eq "POST"

          body_text(request).should eq content
          request.delete_uploaded_files
        end

        it "keeps every byte of a #{content_type} body the parse rejects, and params raise the rejection" do
          content = content_type == FORM_TYPE ? "a=#{"x" * 1_048_577}&_method=put" : "not a multipart body"
          request, _body = streaming_request(content_type, content)

          request.method.should eq "POST"

          has_every_byte?(request, content).should be_true
          message = if content_type == FORM_TYPE
                      "Request parameters exceed the max_value_bytes limit of 1048576."
                    else
                      "The multipart body is malformed: Failed to parse multipart message: EOF reading delimiter"
                    end
          expect_raises(Amber::Exceptions::BadRequest, message) { request.params.override_method?("a") }
          request.delete_uploaded_files
        end
      end

      it "deletes every copy of a multipart body longer than its Content-Length" do
        list_of_copies_before = list_of_body_copies
        request, _body = streaming_request(MULTIPART_TYPE, multipart_of(1_024, "put"))
        request.headers["Content-Length"] = "10"
        request.method.should eq "POST"

        request.params.multipart_params["note"].should eq "hello"
        request.delete_uploaded_files

        list_of_body_copies.should eq list_of_copies_before
      end

      it "grows the form copy with the bytes that arrive, not with the declared length" do
        request, _body = streaming_request(FORM_TYPE, "_method=put")
        request.headers["Content-Length"] = EIGHT_MIB.to_s

        bytes_allocated_by { request.method.should eq "PUT" }.should be < 1_000_000
      end
    end

    it "leaves a 9 MiB multipart body whole for a plain HTTP::Server handler, with a Content-Length and chunked" do
      content = multipart_of(NINE_MIB)
      server = HTTP::Server.new do |context|
        method = context.request.method
        context.response.print "#{method} #{has_every_byte?(context.request, content)}"
      end
      address = server.bind_tcp("127.0.0.1", 0)
      spawn(name: "plain server spec") { server.listen }
      begin
        {false, true}.each do |chunked|
          post(address.port, "/", MULTIPART_TYPE, content, chunked: chunked).body.should eq "POST true"
        end
      ensure
        server.close
      end
    end
  end

  describe "a form POST to a drawn route" do
    {EIGHT_MIB, EIGHT_MIB + 1, NINE_MIB}.each do |bytesize|
      it "hands the action a #{bytesize}-byte multipart body whole, through the raw body and through params" do
        content = multipart_of(bytesize)
        file_bytesize = content.count('x')
        serving(method_body_pipeline) do |port|
          {false, true}.each do |chunked|
            post(port, "/method_body/raw", MULTIPART_TYPE, content, chunked: chunked).body.should eq raw_answer(content)
            post(port, "/method_body/fields", MULTIPART_TYPE, content, chunked: chunked).body.should eq "POST note=hello file=#{file_bytesize}"
          end
        end
      end
    end

    it "streams a 9 MiB multipart body to the action in bounded memory" do
      content = multipart_of(NINE_MIB)
      pipeline = method_body_pipeline
      {"/method_body/raw", "/method_body/fields"}.each do |path|
        {true, false}.each do |declares_length|
          request, _body = streaming_request(MULTIPART_TYPE, content, declares_length, path)
          context = create_context(request)

          bytes_allocated_by { pipeline.call(context) }.should be < 1_000_000

          context.response.status_code.should eq 200
        end
      end
      MethodKeepsBodyController.calls.should eq 4
    end

    it "routes small forms by `_method`" do
      serving(method_body_pipeline) do |port|
        %w[PUT PATCH DELETE].each do |method|
          post(port, "/method_body/fields", FORM_TYPE, "_method=#{method}&note=hello").body.should start_with "#{method} note=hello"
          post(port, "/method_body/fields", MULTIPART_TYPE, multipart_of(2_048, method.downcase)).body.should start_with "#{method} note=hello"
        end
      end
    end

    it "routes a 9 MiB multipart form by `_method` in the query string" do
      serving(method_body_pipeline) do |port|
        post(port, "/method_body/fields?_method=PATCH", MULTIPART_TYPE, multipart_of(NINE_MIB)).body.should start_with "PATCH note=hello"
      end
    end

    it "routes a 9 MiB multipart form by its `_method` field when max_multipart_restore_bytes covers it" do
      with_body_limits(form: EIGHT_MIB, multipart: 134_217_728_i64, restore: NINE_MIB.to_i64) do
        serving(method_body_pipeline) do |port|
          post(port, "/method_body/fields", MULTIPART_TYPE, multipart_of(NINE_MIB, "patch")).body.should start_with "PATCH note=hello"
        end
      end
    end

    it "needs a CSRF token whether or not `_method` was read from the body" do
      pipeline = method_body_pipeline(with_csrf: true)
      {1_024, EIGHT_MIB, EIGHT_MIB + 1}.each do |bytesize|
        {true, false}.each do |declares_length|
          %w[GET DELETE].each do |override|
            request, _body = streaming_request(MULTIPART_TYPE, multipart_of(bytesize, override), declares_length, "/method_body/fields")
            context = create_context(request)

            pipeline.call(context)

            context.response.status_code.should eq 403
          end
        end
      end
      MethodKeepsBodyController.calls.should eq 0
    end

    {FORM_TYPE => "max_form_body_bytes", MULTIPART_TYPE => "max_multipart_body_bytes"}.each do |content_type, limit_name|
      it "accepts a raw read of exactly #{limit_name} and answers 400 one byte past it" do
        at_limit = content_type == FORM_TYPE ? form_of(2_000, "POST") : multipart_of(2_000)
        one_past = content_type == FORM_TYPE ? form_of(2_001, "POST") : multipart_of(2_001)
        with_body_limits(form: 2_000, multipart: 2_000_i64, restore: 1_000_i64) do
          serving(method_body_pipeline) do |port|
            {false, true}.each do |chunked|
              {"", "?_method=POST"}.each do |query|
                post(port, "/method_body/raw#{query}", content_type, at_limit, chunked: chunked).body.should eq raw_answer(at_limit)

                response = post(port, "/method_body/raw#{query}", content_type, one_past, chunked: chunked)
                response.status_code.should eq 400
                response.body.should contain limit_name
              end
            end
          end
        end
      end
    end

    it "answers 400 for an empty, malformed or over-limit form before the action runs" do
      serving(method_body_pipeline) do |port|
        post(port, "/method_body/ignore", MULTIPART_TYPE, "").status_code.should eq 400
        post(port, "/method_body/ignore", MULTIPART_TYPE, "not a multipart body").status_code.should eq 400
        post(port, "/method_body/ignore", FORM_TYPE, "a=#{"x" * 1_048_577}").status_code.should eq 400
      end
      MethodKeepsBodyController.calls.should eq 0
    end

    it "gives the server its own body back when the action leaves it unread" do
      pipeline = method_body_pipeline
      {true, false}.each do |declares_length|
        request, body = streaming_request(MULTIPART_TYPE, multipart_of(EIGHT_MIB + 1), declares_length, "/method_body/ignore")

        pipeline.call(create_context(request))

        request.body.should be(body)
        body.bytes_read.should eq 0
      end
    end
  end
end

describe Amber::HTTP2::Client do
  {true, false}.each do |h2c|
    it "sends the method the caller gave when the form holds `_method` (#{h2c ? "HTTP/2" : "HTTP/1.1"})" do
      handler = RecordRequestLineMethods.new
      server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new)
      address = server.bind_tcp("127.0.0.1", 0)
      spawn(name: "outbound method spec server") { server.listen }
      client = Amber::HTTP2::Client.new("127.0.0.1", address.port, h2c: h2c)
      begin
        response = client.post("/", HTTP::Headers{"Content-Type" => FORM_TYPE}, "_method=DELETE&a=1")

        response.body.should eq "_method=DELETE&a=1"
        handler.list_of_methods.should eq ["POST"]
      ensure
        client.close
        server.close
      end
    end
  end

  it "does not count a POST whose form holds `_method=GET` as idempotent" do
    request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => FORM_TYPE}, "_method=GET")

    Amber::HTTP2::Client::HTTP1Session.idempotent?(request).should be_false
  end
end
