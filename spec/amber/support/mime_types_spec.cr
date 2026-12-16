require "../../spec_helper"

module Amber::Support
  describe MimeTypes do
    describe ".path_extension_format" do
      it "returns the MIME_TYPES key after the last dot" do
        MimeTypes.path_extension_format("/users.json").should eq "json"
        MimeTypes.path_extension_format("/v1.2/report.pdf").should eq "pdf"
        MimeTypes.path_extension_format("/a.b.txt").should eq "txt"
        MimeTypes.path_extension_format("/launch.fe_launch").should eq "fe_launch"
      end

      it "returns nil when the text after the last dot is no key" do
        MimeTypes.path_extension_format("/users").should be_nil
        MimeTypes.path_extension_format("/users.json.bak").should be_nil
        MimeTypes.path_extension_format("/v1.2/users").should be_nil
        MimeTypes.path_extension_format("/users.JSON").should be_nil
        MimeTypes.path_extension_format("/users.").should be_nil
      end
    end

    describe ".get_request_format" do
      it "prefers the path extension" do
        request = HTTP::Request.new("GET", "/users.json", HTTP::Headers{"Accept" => "text/html"})
        MimeTypes.get_request_format(request).should eq "json"
      end

      it "takes the known Accept media range with the highest weight, without its parameters" do
        request = HTTP::Request.new("GET", "/users", HTTP::Headers{"Accept" => "application/json;q=0.9, text/html"})
        MimeTypes.get_request_format(request).should eq "html"
        request = HTTP::Request.new("GET", "/users", HTTP::Headers{"Accept" => "text/html;level=1;q=0.5, application/json;q=0.6"})
        MimeTypes.get_request_format(request).should eq "json"
      end

      # RFC 9110 sections 5.6.1, 12.4.2 and 12.5.1.
      context "at the boundary: weights, ties, empty elements and letter case" do
        {
          {"application/json;q=0.001, application/x-amber-unknown", "json"},
          {"text/csv, application/json", "csv"},
          {"text/csv;q=0.5, application/json;q=0.5", "csv"},
          {", application/json", "json"},
          {" , ,application/json,", "json"},
          {"Application/JSON", "json"},
          {"application/x-amber-unknown, application/json", "json"},
          {"*/*, application/json;q=0.1", "json"},
          {"text/html;x=\"a,application/json\", text/csv;q=0.9", "html"},
        }.each do |accept, expected|
          it "answers #{expected} for #{accept.inspect}" do
            request = HTTP::Request.new("GET", "/users", HTTP::Headers{"Accept" => accept})
            MimeTypes.get_request_format(request).should eq expected
          end
        end
      end

      context "just past the boundary: a known range weighted 0, or no known range" do
        {
          {"application/json;q=0, text/csv", "csv"},
          {"application/json;q=0", "html"},
          {"application/json;q=0.0, text/csv;q=0", "html"},
          {",", "html"},
          {"application/x-amber-unknown", "html"},
        }.each do |accept, expected|
          it "answers #{expected} for #{accept.inspect}, never a range weighted 0" do
            request = HTTP::Request.new("GET", "/users", HTTP::Headers{"Accept" => accept})
            format = MimeTypes.get_request_format(request)
            format.should_not eq "json"
            format.should eq expected
          end
        end
      end

      it "answers html when the Accept header is missing or empty" do
        MimeTypes.get_request_format(HTTP::Request.new("GET", "/users")).should eq "html"
        request = HTTP::Request.new("GET", "/users", HTTP::Headers{"Accept" => ""})
        MimeTypes.get_request_format(request).should eq "html"
      end

      it "answers html when the first Accept media range is */*" do
        request = HTTP::Request.new("GET", "/users", HTTP::Headers{"Accept" => "*/*"})
        MimeTypes.get_request_format(request).should eq "html"
      end

      it "answers html when no Accept media range is a type it knows" do
        request = HTTP::Request.new("GET", "/users", HTTP::Headers{"Accept" => "application/x-amber-unknown, image/x-amber-unknown"})
        MimeTypes.get_request_format(request).should eq "html"
      end

      it "answers the format of a known first Accept media range" do
        request = HTTP::Request.new("GET", "/users", HTTP::Headers{"Accept" => "text/csv"})
        MimeTypes.get_request_format(request).should eq "csv"
      end
    end
  end
end
