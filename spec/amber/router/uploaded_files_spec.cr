require "../../spec_helper"

private def with_uploads(single : Bool = false, & : Amber::Router::UploadedFiles ->) : Nil
  headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=X"}
  body = String.build do |io|
    (single ? ["a"] : ["a", "b", "c"]).each do |filename|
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
        with_uploads(single: true) do |files|
          files["doc"].filename.should eq "a"
          files.get_all("doc").should eq [files["doc"]]
        end
      end
    end

    context "just past the boundary: an absent field" do
      it "preserves a missing key error on direct access" do
        with_uploads { |files| expect_raises(KeyError, %(Missing hash key: "missing")) { files["missing"] } }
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
        expect_raises(KeyError, %(Missing hash key: "doc")) { files["doc"] }
      end
    end
  end

  describe "#[]=" do
    it "synchronizes assignment, append, replacement and deletion in both views" do
      with_uploads do |received|
        parts = received.get_all("doc")
        files = Amber::Router::UploadedFiles.new
        files["doc"] = parts.first
        files["doc"].should eq parts.first
        files.get_all("doc").should eq [parts.first]
        files.add_part("doc", parts[1])
        files["doc"].should eq parts[1]
        files.get_all("doc").should eq [parts.first, parts[1]]
        files["other"] = parts.last
        files.get_all("other").should eq [parts.last]
        files["doc"] = parts.last
        files["doc"].should eq parts.last
        files.get_all("doc").should eq [parts.last]
        files.delete("doc").should eq parts.last
        files["doc"]?.should be_nil
        files.get_all("doc").should be_empty
        files.delete("doc").should be_nil
        names = [] of String
        files.each_part { |field, part| names << "#{field}=#{part.filename}" }
        names.should eq ["other=c"]
      end
    end
  end

  describe "#clear" do
    it "retains request cleanup ownership after replacement, deletion and clear" do
      paths = [] of String
      with_uploads do |files|
        paths = files.get_all("doc").map(&.path)
        files["doc"] = files["doc"]
        files.delete("doc")
        files.clear
        paths.each { |path| ::File.exists?(path).should be_true }
      end
      paths.size.should eq 3
      paths.each { |path| ::File.exists?(path).should be_false }
    end
  end

  describe "#delete" do
    it "returns the last part and removes the complete visible field" do
      with_uploads do |files|
        files.delete("doc").try(&.filename).should eq "c"
        files.get_all("doc").should be_empty
        files["doc"]?.should be_nil
      end
    end

    context "at the boundary: one part" do
      it "removes the last visible key" do
        with_uploads(single: true) do |files|
          files.delete("doc").try(&.filename).should eq "a"
          files.should be_empty
        end
      end
    end

    context "just past the boundary: a missing field" do
      it "leaves other fields intact" do
        with_uploads do |files|
          files.delete("other").should be_nil
          files.get_all("doc").size.should eq 3
        end
      end
    end
  end

  describe "#release_files" do
    it "visits every original path once even when fields have been replaced" do
      with_uploads do |files|
        expected = files.get_all("doc").map(&.path)
        files["copy"] = files["doc"]
        files.delete("doc")
        released = [] of String
        files.release_files do |part|
          released << part.path
          part.delete_tempfile
        end
        released.should eq expected
        files.should be_empty
        released.each { |path| ::File.exists?(path).should be_false }
      end
    end

    context "at the boundary: one cleared file" do
      it "retains the path until release" do
        with_uploads(single: true) do |files|
          path = files["doc"].path
          files.clear
          ::File.exists?(path).should be_true
          files.release_files { |part| part.delete_tempfile }
          ::File.exists?(path).should be_false
        end
      end
    end

    context "just past the boundary: an already released collection" do
      it "calls the block zero times" do
        with_uploads do |files|
          files.release_files { |part| part.delete_tempfile }
          files.release_files { |_| fail "unexpected second release" }
          files.should be_empty
        end
      end
    end
  end
end

# Yields a multipart request holding one text part, then each file in order.
# A file's content is its filename.
private def with_file_parts(list_of_parts : Array(Tuple(String, String)), & : HTTP::Request ->) : Nil
  body = String.build do |io|
    io << "--X\r\nContent-Disposition: form-data; name=\"note\"\r\n\r\ntext\r\n"
    list_of_parts.each do |field, filename|
      io << "--X\r\nContent-Disposition: form-data; name=\"" << field << "\"; filename=\"" << filename << "\"\r\n\r\n" << filename << "\r\n"
    end
    io << "--X--\r\n"
  end
  request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=X"}, body)
  begin
    yield request
  ensure
    request.params.delete_uploaded_files
  end
end

private def visited_parts(files : Amber::Router::UploadedFiles) : Array(Tuple(String, String?))
  visited = [] of Tuple(String, String?)
  files.each_part { |field, upload| visited << {field, upload.filename} }
  visited
end

describe Amber::Router::UploadedFiles do
  # RFC 7578 section 5.2: the order of the parts is kept, here with another
  # field between two parts that share a name.
  describe "file fields interleaved in one request" do
    list_of_interleaved_parts = [{"doc", "a"}, {"photo", "b"}, {"doc", "c"}]

    it "visits both fields in arrival order and keeps each field's own view" do
      with_file_parts(list_of_interleaved_parts) do |request|
        files = request.params.files
        visited_parts(files).should eq list_of_interleaved_parts
        files.get_all("doc").map(&.filename).should eq ["a", "c"]
        files["doc"].filename.should eq "c"
        files.get_all("photo").map(&.filename).should eq ["b"]
        files["photo"].filename.should eq "b"
      end
    end

    it "empties every view and deletes all three tempfiles on cleanup" do
      with_file_parts(list_of_interleaved_parts) do |request|
        files = request.params.files
        paths = [] of String
        files.each_part { |_, upload| paths << upload.path }
        paths.uniq.size.should eq 3
        paths.each { |path| ::File.exists?(path).should be_true }

        request.params.delete_uploaded_files

        files.should be_empty
        visited_parts(files).should be_empty
        files.get_all("doc").should be_empty
        files.get_all("photo").should be_empty
        paths.each { |path| ::File.exists?(path).should be_false }
      end
    end

    context "at the boundary: a request with no file part" do
      it "visits nothing and holds no field" do
        with_file_parts([] of Tuple(String, String)) do |request|
          files = request.params.files
          request.params["note"].should eq "text"
          files.should be_empty
          visited_parts(files).should be_empty
          files.get_all("doc").should be_empty
        end
      end
    end

    context "at the boundary: a request with one file part" do
      it "visits that file once" do
        with_file_parts([{"doc", "a"}]) do |request|
          files = request.params.files
          visited_parts(files).should eq [{"doc", "a"}]
          files.get_all("doc").map(&.filename).should eq ["a"]
          files["doc"].filename.should eq "a"
        end
      end
    end

    context "just past the boundary: a name that no part carries" do
      it "returns an empty list and raises a missing key error on direct access" do
        with_file_parts(list_of_interleaved_parts) do |request|
          files = request.params.files
          files.get_all("missing").should be_empty
          expect_raises(KeyError, %(Missing hash key: "missing")) { files["missing"] }
        end
      end
    end
  end
end
