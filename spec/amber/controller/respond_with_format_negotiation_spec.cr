require "../../spec_helper"

class NegotiationJSONOnlyResponseSchema < Amber::Schema::Definition
  field :title, String, required: true
end

class NegotiationJSONOnlyController < Amber::Controller::Base
  response_schema :show, NegotiationJSONOnlyResponseSchema

  def show
    respond_with({title: "latest"})
  end
end

class NegotiationCBOROnlyResponseSchema < Amber::Schema::Definition
  content_type "application/cbor"
  field :title, String, required: true
end

class NegotiationCBOROnlyController < Amber::Controller::Base
  response_schema :show, NegotiationCBOROnlyResponseSchema

  def show
    respond_with({title: "latest"})
  end
end

class NegotiationOpenController < Amber::Controller::Base
  def show
    respond_with({title: "latest"})
  end

  # Runs the format negotiation alone, for the allocation spec.
  def negotiation_probe : Symbol
    negotiate_schema_format(:auto, SCHEMA_RESPONSE_CONTENT_TYPES)
  end
end

private class ObservedFormatController < NegotiationOpenController
  getter? ranked : Bool = false

  # Observes whether the production selector needed the range reader.
  def select_format(accept : String, offered : Array(String)) : Symbol?
    @ranked = false
    most_acceptable_format(accept, offered)
  end

  private def accepted_quality(accept : String, content_type : String, format_parameters : String) : {Int32, Int32}
    @ranked = true
    super
  end
end

private def negotiated_content_type(controller_class, accept : String?) : {Int32, String?}
  headers = HTTP::Headers{"Content-Type" => "application/json"}
  headers["Accept"] = accept if accept
  request = HTTP::Request.new("GET", "/notes/latest", headers)
  response = HTTP::Server::Response.new(IO::Memory.new)
  context = HTTP::Server::Context.new(request, response)
  controller = controller_class.new(context)
  controller.run_before_filter(:show)
  controller.show
  {response.status_code, response.headers["Content-Type"]?}
end

private def negotiated_format(accept : String) : Symbol
  request = HTTP::Request.new("GET", "/notes/latest", HTTP::Headers{"Accept" => accept})
  context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
  NegotiationOpenController.new(context).negotiation_probe
end

describe Amber::Schema::ControllerIntegration do
  describe "#respond_with format negotiation" do
    context "at the boundary: one bare offered type" do
      it "selects an exact offer without ranking and agrees with the range reader for every offer order" do
        controller = ObservedFormatController.new(create_context(HTTP::Request.new("GET", "/data")))
        types = Amber::Schema::ControllerIntegration::SCHEMA_RESPONSE_CONTENT_TYPES
        0_u8.upto(3_u8) do |size|
          # Indexable decrements its index through -1, including for the empty list.
          types.each_permutation(size.to_i) do |offered|
            types.each do |accept|
              selected = controller.select_format(accept, offered)
              controller.ranked?.should be_false if offered.includes?(accept)
              # An empty list member leaves the meaning intact and forces ranking.
              controller.select_format("#{accept},", offered).should eq(selected)
              controller.ranked?.should eq(!offered.empty?)
            end
          end
        end
      end

      it "keeps exact selection within the allocation budget across repeated requests" do
        controller = ObservedFormatController.new(create_context(HTTP::Request.new("GET", "/data")))
        types = Amber::Schema::ControllerIntegration::SCHEMA_RESPONSE_CONTENT_TYPES
        bytes_allocated_per_call(2_048) do
          controller.select_format("application/cbor", types)
        end.should eq(0_u64)
      end
    end

    context "just past the boundary: a weight or another range" do
      it "keeps exclusions, alternatives and case folding on the range reader" do
        controller = ObservedFormatController.new(create_context(HTTP::Request.new("GET", "/data")))
        types = Amber::Schema::ControllerIntegration::SCHEMA_RESPONSE_CONTENT_TYPES
        controller.select_format("application/json;q=0", types).should be_nil
        controller.ranked?.should be_true
        controller.select_format("application/json, application/cbor", types).should eq(:cbor)
        controller.ranked?.should be_true
        controller.select_format("APPLICATION/JSON", types).should eq(:json)
        controller.ranked?.should be_true
      end
    end

    describe "Vary on the response sent to a cache" do
      it "distinguishes an explicit extension and a fixed action from negotiated JSON" do
        Amber::Server.router.draw :vary_format do
          get "/notes", ResponsesController, :show
          get "/fixed", HelloController, :world
          get "/data", NegotiationOpenController, :show
        end
        pipeline = Amber::Pipe::Pipeline.new
        pipeline.build :vary_format { }
        pipeline.prepare_pipelines

        html = HTTP::Headers{"Accept" => "text/html"}
        json = HTTP::Headers{"Accept" => "application/json"}
        extension = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/notes.json", html))
        extension.status_code.should eq 200
        extension.headers["Content-Type"].should eq "application/json; charset=utf-8"
        extension.headers["Vary"]?.should be_nil
        fixed = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/fixed", json))
        fixed.body.should eq "Hello World!"
        fixed.headers["Vary"]?.should be_nil
        notes = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/notes", json))
        notes.status_code.should eq 200
        notes.headers["Content-Type"].should eq "application/json; charset=utf-8"
        notes.headers["Vary"]?.should eq "Accept"
        explicit = create_context(HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "application/cbor"}))
        controller = NegotiationOpenController.new(explicit)
        controller.run_before_filter(:show)
        controller.respond_with({title: "latest"}, format: :json)
        explicit.response.status_code.should eq 200
        explicit.response.headers["Content-Type"]?.should eq "application/json"
        explicit.response.headers["Vary"]?.should be_nil
        json_response = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/data", json))
        json_response.status_code.should eq 200
        json_response.headers["Content-Type"].should eq "application/json"
        json_response.headers["Vary"]?.should eq "Accept"
      end

      it "varies both default representations when Accept is missing" do
        context = create_context(HTTP::Request.new("GET", "/notes"))
        ResponsesController.new(context).show
        context.response.headers["Content-Type"]?.should eq "text/html"
        context.response.headers["Vary"]?.should eq "Accept"
        json_context = create_context(HTTP::Request.new("GET", "/data"))
        json_context.response.headers["Vary"]?.should be_nil
        controller = NegotiationOpenController.new(json_context)
        controller.run_before_filter(:show)
        controller.show
        json_context.response.headers["Content-Type"]?.should eq "application/json"
        json_context.response.headers["Vary"]?.should eq "Accept"
      end

      it "keeps the compression fields and adds Accept exactly once" do
        Amber::Server.router.draw :compressed_format do
          get "/compressed-data", NegotiationOpenController, :show
        end
        pipeline = Amber::Pipe::Pipeline.new
        pipeline.build :compressed_format do
          plug Amber::Pipe::Compression.new
        end
        pipeline.prepare_pipelines
        headers = HTTP::Headers{"Accept" => "application/json"}
        response = create_request_and_return_io(pipeline, HTTP::Request.new("GET", "/compressed-data", headers))
        response.status_code.should eq 200
        response.headers["Vary"]?.should eq "#{Amber::Pipe::BreachGuard::VARY_FIELDS}, Accept"
        # Measured 7,716–7,737 bytes per call on the M4 Mini with a 1 KiB buffer.
        expect_allocation_under(10_240_u64, "negotiated JSON with compression") do
          # Keep the transport buffer fixed so the budget measures the handler.
          context = create_context(HTTP::Request.new("GET", "/compressed-data", headers))
          output = context.response.output
          output.buffer_size = 1_024 if output.is_a?(IO::Buffered)
          pipeline.call(context)
        end
      end

      {"0.001" => 200, "0" => 406}.each do |weight, status|
        it "preserves the app's Vary on #{status} for q=#{weight}" do
          headers = HTTP::Headers{"Accept" => "application/json;q=#{weight}"}
          context = create_context(HTTP::Request.new("GET", "/data", headers))
          context.response.headers["Vary"] = "Origin"
          controller = NegotiationJSONOnlyController.new(context)
          controller.run_before_filter(:show)
          controller.show
          context.response.status_code.should eq status
          context.response.headers["Vary"]?.should eq "Origin, Accept"
        end
      end
    end

    context "on an endpoint without a response schema" do
      it "answers JSON when the client refuses CBOR with q=0" do
        negotiated_content_type(NegotiationOpenController, "application/cbor;q=0, application/json")
          .should eq({200, "application/json"})
      end

      it "answers the format with the higher quality" do
        negotiated_content_type(NegotiationOpenController, "application/cbor;q=0.4, application/json;q=0.9")
          .should eq({200, "application/json"})
        negotiated_content_type(NegotiationOpenController, "application/json;q=0.4, application/cbor")
          .should eq({200, "application/cbor"})
      end

      it "keeps preferring CBOR over JSON when the client names both with equal quality" do
        negotiated_content_type(NegotiationOpenController, "application/json, application/cbor")
          .should eq({200, "application/cbor"})
      end

      it "answers JSON for a wildcard, a missing header, or an unrelated type" do
        negotiated_content_type(NegotiationOpenController, "*/*").should eq({200, "application/json"})
        negotiated_content_type(NegotiationOpenController, "application/*").should eq({200, "application/json"})
        negotiated_content_type(NegotiationOpenController, nil).should eq({200, "application/json"})
        negotiated_content_type(NegotiationOpenController, "text/html").should eq({200, "application/json"})
      end

      it "lets an exact q=0 override a wildcard" do
        negotiated_content_type(NegotiationOpenController, "application/cbor;q=0, */*")
          .should eq({200, "application/json"})
      end

      it "reads media ranges without regard to case or surrounding whitespace" do
        negotiated_content_type(NegotiationOpenController, "  Application/CBOR  ").should eq({200, "application/cbor"})
        negotiated_content_type(NegotiationOpenController, "application/json ;  Q = 0.2 , application/cbor ; q=0.9")
          .should eq({200, "application/cbor"})
      end

      it "skips empty ranges and reads the last q when a range names several" do
        negotiated_content_type(NegotiationOpenController, ", ,application/cbor;q=1;q=0, application/json")
          .should eq({200, "application/json"})
      end

      it "treats an unreadable or missing q value as 0 and clamps q above 1" do
        negotiated_content_type(NegotiationOpenController, "application/cbor;q=high, application/json;q=0.1")
          .should eq({200, "application/json"})
        negotiated_content_type(NegotiationOpenController, "application/cbor;q, application/json;q=0.1")
          .should eq({200, "application/json"})
        negotiated_content_type(NegotiationOpenController, "application/cbor;q=7, application/json")
          .should eq({200, "application/cbor"})
      end

      it "answers COSE to a client that names only COSE with any weight above 0" do
        ["0.001", "0.0010", "0.0009", "0.0006", "0.0004", "0.00000001", "5e-1", "1e0", "1e-9", "+0.5", "+1", "7", "inf"].each do |weight|
          negotiated_format("application/cose;q=#{weight}").should eq(:cose), "q=#{weight}"
          negotiated_format("application/cose;q=#{weight}, application/json;q=0").should eq(:cose), "q=#{weight}, JSON refused"
        end
      end

      it "refuses a type whose weight is 0, below 0 or not a number" do
        ["0", "0.", "0.000", "0.0000000", "+0", "0e5", "-0", "-0.5", "-inf", "nan", "high", "0.5x", "5e-1x", ""].each do |weight|
          negotiated_format("application/cose;q=#{weight}, application/json;q=0.001").should eq(:json), "q=#{weight}"
        end
      end

      it "ranks a weight written as another kind of number by its value" do
        negotiated_format("application/cose;q=5e-1, application/json;q=0.499").should eq(:cose)
        negotiated_format("application/cose;q=5e-1, application/json;q=0.501").should eq(:json)
        negotiated_format("application/cose;q=+0.5, application/json;q=0.501").should eq(:json)
        negotiated_format("application/cose;q=0.0004, application/json;q=0.002").should eq(:json)
        negotiated_format("application/json;q=inf, application/cose;q=0.999").should eq(:json)
      end

      it "matches a type wildcard only on the same main type" do
        negotiated_content_type(NegotiationOpenController, "text/*, application/cbor;q=0.5")
          .should eq({200, "application/cbor"})
        negotiated_content_type(NegotiationOpenController, "APPLICATION/*;q=0.9, application/json;q=0")
          .should eq({200, "application/cbor"})
      end

      it "lets the bare type govern a format over a range with a parameter the format lacks" do
        negotiated_content_type(NegotiationOpenController, "application/json;charset=utf-8, application/json;q=0, application/cbor;q=0.5")
          .should eq({200, "application/cbor"})
        negotiated_content_type(NegotiationOpenController, "application/cbor;level=1, application/cbor;q=0.1, application/json;q=0.5")
          .should eq({200, "application/json"})
      end

      it "lets a wildcard govern a format over a range with a parameter the format lacks" do
        negotiated_content_type(NegotiationOpenController, "application/cbor;level=1, */*;q=0.5")
          .should eq({200, "application/json"})
        negotiated_content_type(NegotiationOpenController, "application/cbor;level=1, application/*;q=0.5")
          .should eq({200, "application/json"})
      end

      it "answers COSE when the client names the COSE message Amber sends, ahead of a wildcard" do
        negotiated_format(%(application/cose; cose-type="cose-encrypt0", */*;q=0.1)).should eq(:cose)
        negotiated_format("application/cose; cose-type=cose-encrypt0, */*;q=0.1").should eq(:cose)
        negotiated_format(%(application/cose; cose-type="cose-encrypt0", application/*;q=0.1)).should eq(:cose)
        negotiated_format("application/cose, */*;q=0.1").should eq(:cose)
      end

      it "seals the response for a client that names the COSE message Amber sends" do
        provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "negotiation-key")
        output = IO::Memory.new
        headers = HTTP::Headers{"Accept" => %(application/cose; cose-type="cose-encrypt0", */*;q=0.1)}
        context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/notes/latest", headers), HTTP::Server::Response.new(output))
        controller = NegotiationOpenController.new(context)
        controller.run_before_filter(:show)
        controller.respond_with({title: "latest"}, key_provider: provider)

        output.rewind
        response = HTTP::Client::Response.from_io(output)
        response.headers["Content-Type"].should eq("application/cose")
        Amber::Schema::COSE.decrypt_object(IO::Memory.new(response.body), provider)["title"].as_s.should eq("latest")
      end

      it "lets a wildcard govern COSE when the client names another kind of COSE message" do
        negotiated_format(%(application/cose; cose-type="cose-sign1", */*;q=0.1)).should eq(:json)
        negotiated_format(%(application/cose; cose-type="cose-encrypt", */*;q=0.1)).should eq(:json)
        negotiated_format(%(application/cose; cose-type="cose-sign1")).should eq(:cose)
      end

      it "lets a q=0 for the COSE message Amber sends refuse COSE over the bare type" do
        negotiated_format(%(application/cose; cose-type="cose-encrypt0"; q=0, application/cose, application/json;q=0.1)).should eq(:json)
      end

      it "uses a range with a parameter the format lacks when nothing else names the format" do
        negotiated_content_type(NegotiationOpenController, "application/cbor;level=1, application/json;q=0.5")
          .should eq({200, "application/cbor"})
      end

      it "reads a range's parameters only up to its q weight" do
        negotiated_content_type(NegotiationOpenController, "application/cbor;q=0.9;level=1, application/cbor;q=0.2, application/json;q=0.5")
          .should eq({200, "application/cbor"})
      end

      it "strips Unicode whitespace around ranges and parameter names, as String#strip does" do
        negotiated_content_type(NegotiationOpenController, "application/cbor ").should eq({200, "application/cbor"})
        negotiated_content_type(NegotiationOpenController, "application/cbor; q=0, application/json")
          .should eq({200, "application/json"})
      end

      it "negotiates without allocating for an Accept header with no parameters" do
        headers = HTTP::Headers{"Content-Type" => "application/json", "Accept" => "application/cbor, application/json"}
        request = HTTP::Request.new("GET", "/notes/latest", headers)
        context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
        controller = NegotiationOpenController.new(context)
        controller.negotiation_probe # load the code path once before measuring

        allocated = bytes_allocated_by { 64.times { controller.negotiation_probe } }
        # Splitting, lowercasing and listing the ranges cost about 450 bytes
        # per response; the in-place scan costs none.
        allocated.should be < 4_096_u64
      end
    end

    context "on an endpoint whose response schema offers only JSON" do
      it "answers JSON when the client prefers CBOR but also accepts JSON" do
        negotiated_content_type(NegotiationJSONOnlyController, "application/cbor, application/json;q=0.5")
          .should eq({200, "application/json"})
      end

      it "answers 406 when the client accepts only CBOR" do
        negotiated_content_type(NegotiationJSONOnlyController, "application/cbor")
          .should eq({406, "application/json"})
      end

      it "answers 406 when the client refuses JSON with q=0" do
        negotiated_content_type(NegotiationJSONOnlyController, "application/json;q=0")
          .should eq({406, "application/json"})
        negotiated_content_type(NegotiationJSONOnlyController, "application/json;q=0, */*")
          .should eq({406, "application/json"})
        negotiated_content_type(NegotiationJSONOnlyController, "text/html")
          .should eq({406, "application/json"})
      end
    end

    context "on an endpoint whose response schema offers only CBOR" do
      it "defaults to application/cbor when Accept is omitted, empty, or contains only empty list elements" do
        negotiated_content_type(NegotiationCBOROnlyController, nil)
          .should eq({200, "application/cbor"})
        negotiated_content_type(NegotiationCBOROnlyController, "")
          .should eq({200, "application/cbor"})
        negotiated_content_type(NegotiationCBOROnlyController, ", ,")
          .should eq({200, "application/cbor"})
      end

      it "answers 406 when the client refuses CBOR with q=0 or asks only for JSON" do
        negotiated_content_type(NegotiationCBOROnlyController, "application/cbor;q=0")
          .should eq({406, "application/json"})
        negotiated_content_type(NegotiationCBOROnlyController, "application/json")
          .should eq({406, "application/json"})
      end
    end
  end

  describe "#respond_with" do
    it "writes the declared CBOR response type when Accept is omitted" do
      negotiated_content_type(NegotiationCBOROnlyController, nil).should eq({200, "application/cbor"})
    end

    context "at the boundary: wildcard Accept on CBOR-only response schema" do
      it "serves application/cbor for */*" do
        negotiated_content_type(NegotiationCBOROnlyController, "*/*").should eq({200, "application/cbor"})
      end
    end

    context "just past the boundary: client rejects the only offered media type with q=0" do
      it "returns 406 instead of falling back to 200 JSON" do
        status, _content_type = negotiated_content_type(NegotiationJSONOnlyController, "application/json;q=0")
        status.should eq(406)
        status.should_not eq(200)
      end
    end
  end
end
