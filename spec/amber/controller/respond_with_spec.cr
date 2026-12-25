require "../../spec_helper"

# Runs one action against a fresh context and returns the status code, the
# Content-Type and the body.
private def negotiate(action : String, accept : String)
  request = HTTP::Request.new("GET", "/response/1", HTTP::Headers{"Accept" => accept})
  context = create_context(request)
  controller = ResponsesController.new(context)
  body = case action
         when "show"     then controller.show
         when "markdown" then controller.markdown_response
         else                 controller.html_only
         end
  {context.response.status_code, context.response.headers["Content-Type"]?, body}
end

module Amber::Controller
  describe Helpers::Responders::Content do
    it "selects the single declaration when Accept is missing" do
      content = Helpers::Responders::Content.new(nil)
      content.html("x")
      content.type.should eq "text/html"
      content.body.should eq "x"
    end

    it "rejects a response with zero formats" do
      empty = Helpers::Responders::Content.new(nil)
      failure = expect_raises(Exception, "You must define at least one response_type.") { empty.body }
      failure.message.should eq "You must define at least one response_type."
    end

    it "preserves first declaration order when a response type is overwritten" do
      content = Helpers::Responders::Content.new("*/*")
      content.json("first")
      content.html("fallback")
      content.json("last")

      content.type.should eq "application/json; charset=utf-8"
      content.body.should eq "last"
    end

    # Each registered format takes one slot in the declaration order. The
    # 5th and 6th slots are the boundary: the 6th once overflowed.
    it "selects the 5th of five declared formats" do
      content = Helpers::Responders::Content.new("text/plain")
      content.html("<p>hi</p>")
      content.xml("<p>hi</p>")
      content.js("alert(1)")
      content.json(%({"ok":true}))
      content.text("hi")

      content.type.should eq "text/plain"
      content.body.should eq "hi"
    end

    it "selects the 6th of six declared formats" do
      content = Helpers::Responders::Content.new("text/markdown")
      content.html("<p>hi</p>")
      content.xml("<p>hi</p>")
      content.js("alert(1)")
      content.json(%({"ok":true}))
      content.text("hi")
      content.markdown("# hi")

      content.type.should eq "text/markdown; charset=utf-8"
      content.body.should eq "# hi"
    end

    it "keeps the declaration order of all six formats for */*" do
      content = Helpers::Responders::Content.new("*/*")
      content.markdown("# hi")
      content.text("hi")
      content.json(%({"ok":true}))
      content.js("alert(1)")
      content.xml("<p>hi</p>")
      content.html("<p>hi</p>")

      content.type.should eq "text/markdown; charset=utf-8"
    end

    it "sends each format as its media type and parameters" do
      {
        Helpers::Responders::Content::TYPE[:html],
        Helpers::Responders::Content::TYPE[:xml],
        Helpers::Responders::Content::TYPE[:js],
        Helpers::Responders::Content::TYPE[:json],
        Helpers::Responders::Content::TYPE[:text],
        Helpers::Responders::Content::TYPE[:markdown],
      }.each_with_index do |content_type, id|
        media_type = Helpers::Responders::Content::MEDIA_TYPES[id]
        parameters = Helpers::Responders::Content::MEDIA_TYPE_PARAMETERS[id]
        content_type.should eq(parameters.empty? ? media_type : "#{media_type}; #{parameters}")
      end
    end

    it "selects every one of six declared formats by its media type" do
      {
        "text/html"        => "<p>hi</p>",
        "application/xml"  => "<x/>",
        "text/javascript"  => "alert(1)",
        "application/json" => %({"ok":true}),
        "text/plain"       => "hi",
        "text/markdown"    => "# hi",
      }.each do |media_type, expected_body|
        content = Helpers::Responders::Content.new(media_type)
        content.html("<p>hi</p>")
        content.xml("<x/>")
        content.js("alert(1)")
        content.json(%({"ok":true}))
        content.text("hi")
        content.markdown("# hi")

        content.type.should start_with media_type
        content.body.should eq expected_body
      end
    end
  end

  describe "#respond_with" do
    it "preserves existing Vary names when selecting by Accept (RFC 9110 section 12.5.5)" do
      request = HTTP::Request.new("GET", "/response/1", HTTP::Headers{"Accept" => "application/json"})
      context = create_context(request)
      context.response.headers["Vary"] = "Origin"
      ResponsesController.new(context).show
      context.response.headers["Vary"]?.should eq "Origin, Accept"
    end

    it "preserves an existing Accept or wildcard Vary" do
      ["Origin, aCcEpT", "*"].each do |vary|
        request = HTTP::Request.new("GET", "/response/1", HTTP::Headers{"Accept" => "text/html"})
        context = create_context(request)
        context.response.headers["Vary"] = vary
        ResponsesController.new(context).show
        context.response.headers["Vary"].should eq vary
      end
    end

    context "at the boundary: the first representation choice" do
      it "returns the sole HTML representation through the controller without Accept" do
        context = create_context(HTTP::Request.new("GET", "/response/1"))
        body = ResponsesController.new(context).html_only
        context.response.status_code.should eq 200
        context.response.headers["Content-Type"]?.should eq "text/html"
        body.should eq "<h1>Amber</h1>"
      end

      it "adds Vary when Accept is absent" do
        context = create_context(HTTP::Request.new("GET", "/response/1"))
        ResponsesController.new(context).show
        context.response.headers["Vary"]?.should eq "Accept"
        context.response.status_code.should eq 200
      end
    end

    context "just past the boundary: no acceptable representation" do
      it "marks even the 406 as dependent on Accept" do
        request = HTTP::Request.new("GET", "/response/1", HTTP::Headers{"Accept" => "*/*;q=0"})
        context = create_context(request)
        body = ResponsesController.new(context).show
        context.response.status_code.should eq 406
        context.response.headers["Vary"]?.should eq "Accept"
        context.response.headers["Location"]?.should be_nil
        body.should eq "Response Not Acceptable."
      end
    end
  end

  describe "#respond_with Accept negotiation (RFC 9110)" do
    it "uses header order for a capped weight and respects the maximum (RFC 9110 section 12.4.2)" do
      ["application/json;q=1, text/html;q=0.999", "application/json;q=1.001, text/html"].each do |accept|
        status, content_type, _ = negotiate("show", accept)
        status.should eq 200
        content_type.should eq "application/json; charset=utf-8"
      end
    end

    it "keeps the first format when a later weight exceeds one" do
      status, content_type, _ = negotiate("show", "text/html, application/json;q=1.001")
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "keeps quoted separators and escaped quotes inside one media range" do
      [%q(text/html;profile="a,b"), %q(text/html;profile="a;b"), %q(text/html;profile="a\";q=0,b")].each do |entry|
        status, _, _ = negotiate("html_only", "#{entry};q=0")
        status.should eq 406
        status, content_type, body = negotiate("html_only", "#{entry};q=1")
        status.should eq 200
        content_type.should eq "text/html"
        body.should eq "<h1>Amber</h1>"
      end
    end

    it "answers 406 when the only listed type is not offered" do
      status, _, body = negotiate("html_only", "application/xml")
      status.should eq 406
      body.should eq "Response Not Acceptable."
    end

    it "answers 406 when none of several listed types is offered" do
      status, _, body = negotiate("html_only", "application/xml, text/plain")
      status.should eq 406
      body.should eq "Response Not Acceptable."
    end

    it "answers the offered type when one of several listed types is offered" do
      negotiate("show", "application/xml, application/json")
        .should eq({200, "application/json; charset=utf-8", %({"type":"json","name":"Amberator"})})
    end

    it "answers the first offered type for */* among unoffered types" do
      status, content_type, _ = negotiate("show", "application/xml, */*")
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "skips a type the client refuses with q=0" do
      status, content_type, _ = negotiate("show", "text/html;q=0, application/json;q=1")
      status.should eq 200
      content_type.should eq "application/json; charset=utf-8"
    end

    it "answers 406 when the only offered type is refused with q=0" do
      status, _, _ = negotiate("html_only", "text/html;q=0")
      status.should eq 406
    end

    it "refuses a type whose weight is below 0.001 or not a plain decimal" do
      ["0.0009", "0.0004", "5e-1", "1e0", "+0.5", "inf"].each do |weight|
        status, _, _ = negotiate("html_only", "text/html;q=#{weight}")
        status.should eq(406), "q=#{weight}"
      end
    end

    it "answers a type with the smallest quality above 0 (q=0.001)" do
      status, content_type, _ = negotiate("html_only", "text/html;q=0.001")
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "lets a refusal of a named type override */*" do
      status, content_type, _ = negotiate("show", "text/html;q=0, */*")
      status.should eq 200
      content_type.should eq "application/json; charset=utf-8"
    end

    it "answers 406 when */* is refused with q=0" do
      status, _, _ = negotiate("html_only", "*/*;q=0")
      status.should eq 406
    end

    it "prefers the type with the higher quality over Accept order" do
      status, content_type, _ = negotiate("show", "application/json;q=0.4, text/html")
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "compares qualities to the third decimal" do
      status, content_type, _ = negotiate("show", "application/json;q=0.949, text/html;q=0.95")
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "treats an unreadable quality as a refusal" do
      status, _, _ = negotiate("html_only", "text/html;q=high")
      status.should eq 406
    end

    it "matches a type/* range" do
      status, content_type, _ = negotiate("show", "application/*")
      status.should eq 200
      content_type.should eq "application/json; charset=utf-8"
    end

    it "compares media types without regard to case" do
      status, content_type, _ = negotiate("show", "Application/JSON")
      status.should eq 200
      content_type.should eq "application/json; charset=utf-8"
    end

    it "prefers the more specific range when qualities tie (type/* over */*)" do
      status, content_type, _ = negotiate("show", "*/*, text/*")
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "lets a bare range govern its type over the same type with parameters" do
      status, content_type, _ = negotiate("show", "text/html;level=1;q=0, text/html, application/json;q=0.5")
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "does not refuse a type because the same type with parameters has q=0" do
      status, content_type, _ = negotiate("html_only", "text/html;level=1;q=0, text/html")
      status.should eq 200
      content_type.should eq "text/html"
    end

    context "at the boundary: Dart requests JSON and refuses the wildcard (RFC 9110 section 12.5.1)" do
      it "returns the JSON body even when the action offers HTML first" do
        negotiate("show", "application/json; charset=utf-8, text/javascript, */*; q=0.0")
          .should eq({200, "application/json; charset=utf-8", %({"type":"json","name":"Amberator"})})
      end

      it "accepts the smallest positive JSON weight when the wildcard is refused" do
        negotiate("show", "application/json; charset=utf-8; q=0.001, text/javascript, */*; q=0.0")
          .should eq({200, "application/json; charset=utf-8", %({"type":"json","name":"Amberator"})})
      end
    end

    context "just past the boundary: the client accepts neither representation" do
      it "returns 406 when JSON has zero weight or is missing" do
        ["application/json; charset=utf-8; q=0, text/javascript, */*; q=0.0",
         "text/javascript, */*; q=0.0"].each do |accept|
          status, _, body = negotiate("show", accept)
          status.should eq 406
          body.should eq "Response Not Acceptable."
        end
      end
    end

    it "still matches a parameterized range when no bare range names the type" do
      status, content_type, _ = negotiate("show", "application/json; charset=utf-8")
      status.should eq 200
      content_type.should eq "application/json; charset=utf-8"
    end

    it "ignores parameters after the weight" do
      status, content_type, _ = negotiate("show", "text/html;q=0;charset=utf-8, application/json")
      status.should eq 200
      content_type.should eq "application/json; charset=utf-8"
    end

    it "lets a range with the parameters json is sent with refuse json over a bare range" do
      status, content_type, _ = negotiate("show", "application/json;charset=utf-8;q=0, application/json, text/html;q=0.5")
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "compares parameter names and values without regard to case or quotes" do
      status, content_type, _ = negotiate("show", %(application/json; Charset="UTF-8"; q=0, application/json, text/html;q=0.5))
      status.should eq 200
      content_type.should eq "text/html"
    end

    it "answers 406 when markdown's own charset range refuses it over a bare range" do
      status, _, _ = negotiate("markdown", "text/markdown;charset=utf-8;q=0, text/markdown")
      status.should eq 406
    end

    it "lets type/* govern a type over a range with a parameter the format lacks" do
      status, _, _ = negotiate("html_only", "text/html;level=1, text/*;q=0")
      status.should eq 406
    end

    it "answers 406 for a partial type name" do
      status, _, _ = negotiate("html_only", "html")
      status.should eq 406
    end
  end

  describe Base do
    describe "#respond_with" do
      request = HTTP::Request.new("GET", "/")
      request.headers["Accept"] = ""
      context = create_context(request)

      describe "#string input" do
        it "respond_with html as default option" do
          expected_result = "<html><body><h1>Elorest <3 Amber</h1></body></html>"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/html"
          context.response.status_code.should eq 200
        end

        it "respond_with html as default option with */* header" do
          expected_result = "<html><body><h1>Elorest <3 Amber</h1></body></html>"
          context.request.headers["Accept"] = "*/*"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/html"
          context.response.status_code.should eq 200
        end

        it "respond_with html" do
          expected_result = "<html><body><h1>Elorest <3 Amber</h1></body></html>"
          context.request.headers["Accept"] = "text/html"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/html"
          context.response.status_code.should eq 200
        end

        it "responds with json" do
          expected_result = %({"type":"json","name":"Amberator"})
          context.request.headers["Accept"] = "application/json"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/json; charset=utf-8"
          context.response.status_code.should eq 200
        end

        it "responds with json having */* at end" do
          expected_result = %({"type":"json","name":"Amberator"})
          context.request.headers["Accept"] = "application/json,*/*"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/json; charset=utf-8"
          context.response.status_code.should eq 200
        end

        it "responds with javascript" do
          expected_result = %(console.log('Everyone <3 Amber'))
          context.request.headers["Accept"] = "text/javascript"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/javascript"
          context.response.status_code.should eq 200
        end

        it "responds with javascript having */* at end" do
          expected_result = %(console.log('Everyone <3 Amber'))
          context.request.headers["Accept"] = "text/javascript,*/*"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/javascript"
          context.response.status_code.should eq 200
        end

        it "responds with xml" do
          expected_result = "<xml><body><h1>Sort of xml</h1></body></xml>"
          context.request.headers["Accept"] = "application/xml"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/xml"
          context.response.status_code.should eq 200
        end

        it "responds with text" do
          expected_result = "Hello I'm text!"
          context.request.headers["Accept"] = "text/plain"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/plain"
          context.response.status_code.should eq 200
        end

        it "responds with markdown from the Accept header" do
          context.response.status_code = 200
          context.request.headers["Accept"] = "text/markdown"
          expected_result = "# Amber\n"
          ResponsesController.new(context).markdown_response.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/markdown; charset=utf-8"
        end

        it "responds with markdown for a .md path" do
          context.response.status_code = 200
          context.request.headers["Accept"] = ""
          context.request.path = "/response/1.md"
          expected_result = "# Amber\n"
          ResponsesController.new(context).markdown_response.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/markdown; charset=utf-8"
        end

        it "responds with json for path.json" do
          expected_result = %({"type":"json","name":"Amberator"})
          context.request.path = "/response/1.json"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/json; charset=utf-8"
          context.response.status_code.should eq 200
        end

        it "reads the response type after the last dot of the path" do
          expected_result = %({"type":"json","name":"Amberator"})
          context.request.path = "/response/v1.2/1.json"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/json; charset=utf-8"
        end

        it "uses the Accept header when the text after the last dot is no response type" do
          context.request.headers["Accept"] = "application/xml, application/json"
          context.request.path = "/response/1.json.bak"
          ResponsesController.new(context).index.should eq "<xml><body><h1>Sort of xml</h1></body></xml>"
          context.response.headers["Content-Type"].should eq "application/xml"
        end

        it "responds with xml for path.xml" do
          expected_result = "<xml><body><h1>Sort of xml</h1></body></xml>"
          context.request.path = "/response/1.xml"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/xml"
          context.response.status_code.should eq 200
        end

        it "responds with text for path.txt" do
          expected_result = "Hello I'm text!"
          context.request.path = "/response/1.txt"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/plain"
          context.response.status_code.should eq 200
        end

        it "responds with text for path.text" do
          expected_result = "Hello I'm text!"
          context.request.path = "/response/1.text"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/plain"
          context.response.status_code.should eq 200
        end

        it "responds with 406 for path.text when text hasn't been defined" do
          expected_result = "Response Not Acceptable."
          context.request.path = "/response/1.text"
          ResponsesController.new(context).show.should eq expected_result
          context.response.status_code.should eq 406
        end

        it "respond with default if extension is invalid and accepts isn't defined" do
          context.response.status_code = 200
          expected_result = "<html><body><h1>Elorest <3 Amber</h1></body></html>"
          context.request.path = "/response/1.texas"
          context.request.headers["Accept"] = "text/html"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/html"
          context.response.status_code.should eq 200
        end

        it "responds with or accept header request if extension is invalid" do
          expected_result = %({"type":"json","name":"Amberator"})
          context.request.headers["Accept"] = "application/json"
          context.request.path = "/response/1.texas"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/json; charset=utf-8"
          context.response.status_code.should eq 200
        end

        it "responds html as default with invalid extension but having */* at end" do
          expected_result = "<html><body><h1>Elorest <3 Amber</h1></body></html>"
          context.request.headers["Accept"] = "unsupported/extension,*/*"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/html"
          context.response.status_code.should eq 200
        end

        it "responds with 403 custom status_code" do
          expected_result = %({"type":"json","error":"Unauthorized"})
          context.request.headers["Accept"] = "application/json"
          ResponsesController.new(context).custom_status_code.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/json; charset=utf-8"
          context.response.status_code.should eq 403
        end

        # Regression for RFC 9110 §12.5.1 Accept parsing: split on "," first, then strip ";<params>".
        # Before the fix, "application/json; charset=utf-8" was silently dropped because
        # the code split on ";" first, leaving only the text before the first param.
        it "responds with html when text/html is first in a complex Accept header" do
          context.response.status_code = 200
          expected_result = "<html><body><h1>Elorest <3 Amber</h1></body></html>"
          context.request.headers["Accept"] = "text/html,application/json; charset=utf-8; q=0.9,*/*;q=0.8"
          context.request.path = "/response/1"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/html"
          context.response.status_code.should eq 200
        end

        it "responds with json when Accept type carries charset parameter (application/json; charset=utf-8)" do
          context.response.status_code = 200
          expected_result = %({"type":"json","name":"Amberator"})
          context.request.headers["Accept"] = "application/json; charset=utf-8, text/javascript, */*; q=0.0"
          context.request.path = "/response/1"
          ResponsesController.new(context).index.should eq expected_result
          context.response.headers["Content-Type"].should eq "application/json; charset=utf-8"
          context.response.status_code.should eq 200
        end
      end

      describe "#proc input" do
        it "responds with html from a proc" do
          context.response.status_code = 200
          expected_result = "<html><body><h1>Elorest <3 Amber</h1></body></html>"
          context.request.headers["Accept"] = "text/html"
          ResponsesController.new(context).proc_html.should eq expected_result
          context.response.headers["Content-Type"].should eq "text/html"
          context.response.status_code.should eq 200
        end

        it "redirects from a proc" do
          context.response.status_code = 200
          expected_result = "302"
          context.request.headers["Accept"] = "text/html"
          ResponsesController.new(context).proc_redirect.should eq expected_result
          context.response.headers["Location"].should eq "/some_path"
          context.response.status_code.should eq 302
        end

        it "redirects with flash from a proc" do
          context.response.status_code = 200
          expected_result = "302"
          context.request.headers["Accept"] = "text/html"
          ResponsesController.new(context).proc_redirect_flash.should eq expected_result
          context.flash["success"].should eq "amber is the bizness"
          context.response.headers["Location"].should eq "/some_path"
          context.response.status_code.should eq 302
        end

        it "redirects with a status code from a proc" do
          context.response.status_code = 200
          expected_result = "301"
          context.request.headers["Accept"] = "text/html"
          ResponsesController.new(context).proc_perm_redirect.should eq expected_result
          context.response.headers["Location"].should eq "/some_path"
          context.response.status_code.should eq 301
        end
      end
    end
  end
end

private REFUSED = {406, "text/plain", "Response Not Acceptable."}

# Runs one action for *path* and returns the status code, the Content-Type and
# the body.
private def negotiate_path(action : String, path : String, accept : String) : {Int32, String?, String}
  context = create_context(HTTP::Request.new("GET", path, HTTP::Headers{"Accept" => accept}))
  controller = ResponsesController.new(context)
  body = case action
         when "index"    then controller.index
         when "markdown" then controller.markdown_response
         when "json"     then controller.custom_status_code
         when "html"     then controller.html_only
         else                 raise ArgumentError.new("negotiate_path has no action #{action}")
         end
  {context.response.status_code, context.response.headers["Content-Type"]?, body.to_s}
end

describe "Format selection at its edges (RFC 9110 sections 12.1, 12.4.2 and 15.5.7)" do
  context "with HTML as the one declared format" do
    {"text/html;q=0", "application/xml"}.each do |accept|
      it "answers Accept: #{accept} with a plain-text 406, and the next supported request with HTML" do
        negotiate("html_only", accept).should eq REFUSED
        negotiate("html_only", "text/html").should eq({200, "text/html", "<h1>Amber</h1>"})
      end
    end

    it "lets the last of two weights decide" do
      negotiate("html_only", "text/html;q=1;q=0").should eq REFUSED
      negotiate("html_only", "text/html;q=0;q=1").should eq({200, "text/html", "<h1>Amber</h1>"})
    end
  end

  context "at the boundary: a declared path extension against an Accept that names another declared format" do
    {
      {".json", "index", "text/html", "application/json; charset=utf-8", %({"type":"json","name":"Amberator"})},
      {".html", "index", "application/json", "text/html", "<html><body><h1>Elorest <3 Amber</h1></body></html>"},
      {".xml", "index", "text/html", "application/xml", "<xml><body><h1>Sort of xml</h1></body></xml>"},
      {".js", "index", "text/html", "text/javascript", "console.log('Everyone <3 Amber')"},
      {".txt", "index", "text/html", "text/plain", "Hello I'm text!"},
      {".text", "index", "text/html", "text/plain", "Hello I'm text!"},
      {".md", "markdown", "text/html", "text/markdown; charset=utf-8", "# Amber\n"},
      {".markdown", "markdown", "text/html", "text/markdown; charset=utf-8", "# Amber\n"},
    }.each do |extension, action, accept, content_type, body|
      it "answers #{extension} with #{content_type} for Accept: #{accept}" do
        negotiate_path(action, "/response/1#{extension}", accept).should eq({200, content_type, body})
      end
    end
  end

  context "just past the boundary: a known path extension the action does not declare" do
    {".json", ".xml", ".js", ".txt", ".text", ".md", ".markdown"}.each do |extension|
      it "answers #{extension} with 406, though Accept names the declared HTML" do
        negotiate_path("html", "/response/1#{extension}", "text/html").should eq REFUSED
      end
    end

    it "answers .html with 406, though Accept names the declared JSON" do
      negotiate_path("json", "/response/1.html", "application/json").should eq REFUSED
    end
  end

  context "without a known path extension" do
    {"/response/1", "/response/1.json.bak"}.each do |path|
      it "lets Accept choose XML for #{path}" do
        negotiate_path("index", path, "application/xml")
          .should eq({200, "application/xml", "<xml><body><h1>Sort of xml</h1></body></xml>"})
      end
    end
  end
end
