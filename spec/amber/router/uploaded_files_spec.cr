require "../../spec_helper"

private def with_uploads(& : Amber::Router::UploadedFiles ->) : Nil
  headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=X"}
  body = String.build do |io|
    {"a", "b", "c"}.each do |filename|
      io << "--X\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"" << filename << "\"\r\n\r\n" << filename << "\r\n"
    end
    io << "--X--\r\n"
  end
  request = HTTP::Request.new("POST", "/", headers, body)
  begin
    yield request.params.files
  ensure
    request.params.delete_uploaded_files
  end
end

describe Amber::Router::UploadedFiles do
  describe "#add_part" do
    it "promotes a field on its second part and preserves the original file" do
      with_uploads do |received|
        files = Amber::Router::UploadedFiles.new
        parts = received.get_all("doc")
        files.get_all("doc").should be_empty
        files.add_part("doc", parts.first)
        files.get_all("doc").size.should eq 1
        files.add_part("doc", parts[1])
        files["doc"].filename.should eq "b"
        files.get_all("doc").first.path.should eq parts.first.path
        files.add_part("doc", parts.last)
        files.get_all("doc").map(&.filename).should eq ["a", "b", "c"]
      end
    end

    context "at the boundary: one file" do
      it "uses the last file for single-file callers" do
        with_uploads { |files| files["doc"].filename.should eq "c" }
      end
    end

    context "just past the boundary: an absent field" do
      it "preserves a missing key error on direct access" do
        with_uploads { |files| expect_raises(KeyError) { files["missing"] } }
      end
    end
  end

  describe "#get_all" do
    it "returns every matching filename in order" do
      with_uploads { |files| files.get_all("doc").map(&.filename).should eq ["a", "b", "c"] }
    end

    context "at the boundary: the last part" do
      it "returns the file held by the hash view" do
        with_uploads { |files| files.get_all("doc").last.path.should eq files["doc"].path }
      end
    end

    context "just past the boundary: a different field" do
      it "returns an empty list" do
        with_uploads { |files| files.get_all("other").should be_empty }
      end
    end
  end

  describe "#each_part" do
    it "visits repeated field names in arrival order" do
      with_uploads do |files|
        names = [] of String
        files.each_part { |field, upload| names << "#{field}=#{upload.filename}" }
        names.should eq ["doc=a", "doc=b", "doc=c"]
      end
    end

    context "at the boundary: a manually supplied single file" do
      it "visits the single-file view" do
        with_uploads do |received|
          files = Amber::Router::UploadedFiles.new
          files["doc"] = received["doc"]
          paths = [] of String
          files.each_part { |_, part| paths << part.path }
          paths.should eq [received["doc"].path]
        end
      end
    end

    context "just past the boundary: the list was cleared" do
      it "drops all references after cleanup" do
        files = Amber::Router::UploadedFiles.new
        with_uploads { |received| files.add_part("doc", received["doc"]) }
        files.clear
        files.get_all("doc").should be_empty
        expect_raises(KeyError) { files["doc"] }
      end
    end
  end
end
