require "../../spec_helper"
require "file_utils"
require "log/spec"

private def build_upload(content : String, filename : String = "a.txt") : Amber::Router::File
  boundary = "FileSpecBoundary"
  body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"#{filename}\"\r\n\r\n#{content}\r\n--#{boundary}--\r\n"
  parser = HTTP::FormData::Parser.new(IO::Memory.new(body), boundary)
  attachment = nil
  parser.next { |part| attachment = Amber::Router::File.new(upload: part) }
  attachment || raise "the multipart body had no part"
end

module Amber::Router
  struct File
    # Exercises the production selection logic with predictable candidates.
    def self.upload_directory_for_spec(preferred : String, & : -> String) : String
      select_upload_directory(preferred) { yield }
    end

    # Runs the production cache path with deterministic candidate names.
    def self.cached_upload_directory_for_spec(preferred : String, & : String? -> String) : String
      # The candidate callback runs while UPLOAD_DIRECTORY_LOCK is held.
      cached_upload_directory(preferred) { yield @@fallback_upload_directory }
    end

    # Reads the cached path between selections.
    def self.upload_cache_for_spec : String?
      UPLOAD_DIRECTORY_LOCK.synchronize { @@fallback_upload_directory }
    end

    # Restores the process cache even when an example raises.
    def self.with_fresh_upload_cache_for_spec(& : ->) : Nil
      previous = UPLOAD_DIRECTORY_LOCK.synchronize do
        saved = @@fallback_upload_directory
        @@fallback_upload_directory = nil
        saved
      end
      begin
        yield
      ensure
        UPLOAD_DIRECTORY_LOCK.synchronize { @@fallback_upload_directory = previous }
      end
    end

    # Gives a capacity example its own queue and restores the previous flag
    # and entries even if an assertion interrupts the example.
    def self.with_fresh_retry_queue_for_spec(& : ->) : Nil
      entries, pending = LEFTOVER_LOCK.synchronize do
        saved = {@@list_of_leftovers, LEFTOVERS_PENDING.get}
        @@list_of_leftovers = [] of Tuple(String, ::File::Info)
        LEFTOVERS_PENDING.set(false)
        saved
      end
      begin
        yield
      ensure
        LEFTOVER_LOCK.synchronize do
          @@list_of_leftovers = entries
          LEFTOVERS_PENDING.set(pending)
        end
      end
    end

    # Captures every path and file identity while the retry list is locked.
    def self.pending_uploads_for_spec : Array(Tuple(String, ::File::Info))
      LEFTOVER_LOCK.synchronize { @@list_of_leftovers.dup }
    end

    # Exposes the synchronized retry count to the capacity examples.
    def self.pending_upload_count_for_spec : UInt16
      LEFTOVER_LOCK.synchronize { @@list_of_leftovers.size.to_u16 }
    end
  end

  describe File do
    describe ".upload_directory" do
      it "uses the preferred private directory without requesting a fallback" do
        path = ::File.tempname("amber-preferred")
        begin
          selected = File.upload_directory_for_spec(path) { fail "Unexpected fallback" }
          selected.should eq path
          (::File.info(path).permissions.value & 0o077).should eq 0
        ensure
          Dir.delete(path) if Dir.exists?(path)
        end
      end

      context "at the boundary: only the tenth fallback is private" do
        it "checks every candidate and reuses the selected directory" do
          blocked = ::File.tempname("amber-unavailable")
          tenth = ::File.tempname("amber-available")
          replacement = ::File.tempname("amber-replacement")
          ::File.write(blocked, "occupied")
          begin
            File.with_fresh_upload_cache_for_spec do
              attempts = 0_u8
              File.upload_cache_for_spec.should be_nil
              selected = File.cached_upload_directory_for_spec(blocked) do |cached|
                cached.should be_nil
                attempts += 1_u8
                Dir.exists?(tenth).should be_false
                attempts == 10_u8 ? tenth : blocked
              end
              attempts.should eq 10_u8
              selected.should eq tenth
              File.upload_cache_for_spec.should eq tenth
              (::File.info(selected).permissions.value & 0o077).should eq 0
              File.cached_upload_directory_for_spec(blocked) { fail "Expected reuse" }.should eq tenth
              File.upload_cache_for_spec.should eq tenth

              ::File.chmod(tenth, 0o755)
              next_path = File.cached_upload_directory_for_spec(blocked) do |cached|
                cached.should eq tenth
                Dir.exists?(replacement).should be_false
                replacement
              end
              next_path.should eq replacement
              File.upload_cache_for_spec.should eq replacement
              File.cached_upload_directory_for_spec(blocked) { fail "Expected replacement reuse" }.should eq replacement
              File.upload_cache_for_spec.should eq replacement
            end
          ensure
            Dir.delete(replacement) if Dir.exists?(replacement)
            ::File.delete?(blocked)
            Dir.delete(tenth) if Dir.exists?(tenth)
          end
        end
      end

      context "just past the boundary: no candidate is private" do
        it "fails after exactly ten attempts" do
          blocked = ::File.tempname("amber-unavailable")
          recovered = ::File.tempname("amber-recovered")
          ::File.write(blocked, "occupied")
          begin
            File.with_fresh_upload_cache_for_spec do
              attempts = 0_u8
              File.upload_cache_for_spec.should be_nil
              failure = expect_raises(IO::Error) do
                File.cached_upload_directory_for_spec(blocked) do |cached|
                  cached.should be_nil
                  attempts += 1_u8
                  blocked
                end
              end
              failure.message.should eq "Could not create a private upload directory in #{Dir.tempdir}"
              attempts.should eq 10_u8
              File.upload_cache_for_spec.should be_nil
              File.cached_upload_directory_for_spec(blocked) { recovered }.should eq recovered
              File.upload_cache_for_spec.should eq recovered
              File.cached_upload_directory_for_spec(blocked) { fail "Expected recovery" }.should eq recovered
            end
          ensure
            Dir.delete(recovered) if Dir.exists?(recovered)
            ::File.delete?(blocked)
          end
        end
      end
    end

    describe ".remember_leftover" do
      around_each do |example|
        File.with_fresh_retry_queue_for_spec { example.run }
      end

      it "deletes one remembered file and resets the queue on retry" do
        path = ::File.tempname("amber-retry")
        ::File.write(path, "one")
        begin
          File.pending_upload_count_for_spec.should eq 0
          File.remember_leftover(path, ::File.info(path))
          File.pending_upload_count_for_spec.should eq 1
          File.retry_leftover_deletions
          ::File.exists?(path).should be_false
          File.pending_upload_count_for_spec.should eq 0
          File.retry_leftover_deletions
          File.pending_upload_count_for_spec.should eq 0
        ensure
          ::File.delete?(path)
        end
      end

      context "at the boundary: the last available retry slot" do
        it "retains the first and ten-thousandth identities through the drain" do
          first = ::File.tempname("amber-retry-first")
          last = ::File.tempname("amber-retry-last")
          ::File.write(first, "first")
          ::File.write(last, "last")
          begin
            identity = ::File.info(first)
            last_identity = ::File.info(last)
            list_of_expected = [{first, identity}]
            File.remember_leftover(first, identity)
            9_998_u16.times do |index|
              path = "#{first}.#{index}"
              expected = index.even? ? identity : last_identity
              list_of_expected << {path, expected}
              File.remember_leftover(path, expected)
            end
            File.pending_upload_count_for_spec.should eq 9_999
            File.pending_uploads_for_spec.should eq list_of_expected
            list_of_expected << {last, last_identity}
            File.remember_leftover(last, last_identity)
            File.pending_upload_count_for_spec.should eq 10_000
            File.pending_uploads_for_spec.should eq list_of_expected
            File.retry_leftover_deletions
            File.pending_upload_count_for_spec.should eq 0
            ::File.exists?(first).should be_false
            ::File.exists?(last).should be_false
          ensure
            ::File.delete?(first)
            ::File.delete?(last)
          end
        end
      end

      context "just past the boundary: a full queue" do
        it "reports only the refused path and leaves it out of the drain" do
          tracked = ::File.tempname("amber-retry-tracked")
          refused = ::File.tempname("amber-retry-refused")
          ::File.write(tracked, "tracked")
          ::File.write(refused, "refused")
          begin
            identity = ::File.info(tracked)
            list_of_expected = [{tracked, identity}]
            File.remember_leftover(tracked, identity)
            9_999_u16.times do |index|
              path = "#{tracked}.#{index}"
              list_of_expected << {path, identity}
              File.remember_leftover(path, identity)
            end
            File.pending_upload_count_for_spec.should eq 10_000
            File.pending_uploads_for_spec.should eq list_of_expected
            ::Log.capture("*", :error) do |logs|
              File.remember_leftover(refused, ::File.info(refused))
              logs.check(:error, "Too many undeletable upload tempfiles; #{refused} is not tracked for retry")
              logs.empty
            end
            File.pending_upload_count_for_spec.should eq 10_000
            File.pending_uploads_for_spec.should eq list_of_expected
            File.retry_leftover_deletions
            File.pending_upload_count_for_spec.should eq 0
            ::File.exists?(tracked).should be_false
            ::File.exists?(refused).should be_true
          ensure
            ::File.delete?(tracked)
            ::File.delete?(refused)
          end
        end
      end
    end

    it "supports the upload of a file with a path as the filename" do
      formdata = <<-FORMDATA
        -----------------------------735323031399963166993862150
        Content-Disposition: form-data; name="yourfile.txt"; filename="/home/somewhere/yourfile.txt"

        text
        -----------------------------735323031399963166993862150--
        FORMDATA

      parser = HTTP::FormData::Parser.new IO::Memory.new(formdata.gsub('\n', "\r\n")), "---------------------------735323031399963166993862150"
      parser.next do |part|
        attachment = Amber::Router::File.new(upload: part)
        attachment.filename.should eq "/home/somewhere/yourfile.txt"
        ::File.basename(attachment.path).should start_with "amber-upload"
        ::File.basename(attachment.path).should end_with ".txt"
        attachment.delete_tempfile
      end
    end

    it "keeps the tempfile name independent of an untrusted filename" do
      long_name = "#{"a" * 300}.txt"
      formdata = "--AmberBoundary\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"#{long_name}\"\r\n\r\ntext\r\n--AmberBoundary--\r\n"

      parser = HTTP::FormData::Parser.new IO::Memory.new(formdata), "AmberBoundary"
      parser.next do |part|
        attachment = Amber::Router::File.new(upload: part)
        attachment.filename.should eq long_name
        ::File.basename(attachment.path).bytesize.should be < 64
        attachment.delete_tempfile
        ::File.exists?(attachment.path).should be_false
      end
    end

    it "keeps the upload readable through file until Amber's cleanup closes and deletes it" do
      attachment = build_upload("file body")
      attachment.file.gets_to_end.should eq "file body"
      handle = attachment.file

      attachment.delete_tempfile

      handle.closed?.should be_true
      ::File.exists?(attachment.path).should be_false
    end

    it "shares ownership across copies, as params.files hands out copies" do
      files = {"doc" => build_upload("file body")}
      kept_path = files["doc"].retain!

      files["doc"].owned_by_amber?.should be_false
      files["doc"].delete_tempfile
      ::File.read(kept_path).should eq "file body"
      ::File.delete(kept_path)
    end

    it "moves an upload out of Amber's cleanup with move_to" do
      attachment = build_upload("file body")
      attachment.file.gets_to_end
      destination = ::File.tempname("amber-kept-upload", ".txt")

      attachment.move_to(destination).should eq destination
      attachment.delete_tempfile

      ::File.read(destination).should eq "file body"
      ::File.exists?(attachment.path).should be_false
      expect_raises(IO::Error, /moved/) { attachment.file }
      expect_raises(IO::Error, /already moved or retained/) { attachment.retain! }
      ::File.delete(destination)
    end

    it "leaves both files intact when a cross-file-system copy fails" do
      attachment = build_upload("upload body")
      directory = ::File.tempname("amber-move-spec")
      Dir.mkdir(directory)
      destination = ::File.join(directory, "kept.txt")
      ::File.write(destination, "existing content")
      failing_copy = ->(from : IO, to : IO) do
        to.write(from.read_string(3).to_slice)
        raise IO::Error.new("No space left on device")
      end

      expect_raises(IO::Error, /No space left/) do
        attachment.open_tempfile { |source| File.copy_into_place(source, destination, failing_copy) }
      end

      ::File.read(destination).should eq "existing content"
      ::File.read(attachment.path).should eq "upload body"
      attachment.owned_by_amber?.should be_true
      Dir.children(directory).should eq ["kept.txt"]
      attachment.delete_tempfile
      FileUtils.rm_rf(directory)
    end

    it "renames a completed cross-file-system copy into place" do
      attachment = build_upload("upload body")
      directory = ::File.tempname("amber-move-spec")
      Dir.mkdir(directory)
      destination = ::File.join(directory, "kept.txt")
      ::File.write(destination, "existing content")

      attachment.open_tempfile { |source| File.copy_into_place(source, destination) }

      ::File.read(destination).should eq "upload body"
      Dir.children(directory).should eq ["kept.txt"]
      attachment.delete_tempfile
      FileUtils.rm_rf(directory)
    end

    it "deletes a discarded file even when closing it fails" do
      file = ::File.tempfile("amber-discard-spec")
      file.print "unflushed"
      # Closing the descriptor underneath makes the File's own close fail.
      LibC.close(file.fd)

      File.discard(file)

      ::File.exists?(file.path).should be_false
    end

    it "uses a new private directory when the shared one is not private" do
      shared = File::UPLOAD_DIRECTORY
      File.upload_directory
      ::File.chmod(shared, 0o755)
      begin
        fallback = File.upload_directory
        fallback.should_not eq shared
        info = ::File.info(fallback, follow_symlinks: false)
        (info.permissions.value & 0o077).should eq 0
        File.upload_directory.should eq fallback
      ensure
        ::File.chmod(shared, 0o700)
      end
    end

    it "keeps ownership after a failed delete, so cleanup can retry it" do
      pending!("root ignores directory permissions") unless directory_permissions_enforced?
      attachment = build_upload("retry me")
      directory = File.upload_directory
      ::File.chmod(directory, 0o500)
      begin
        expect_raises(::File::Error, "Error deleting file: '#{attachment.path}': Permission denied") { attachment.delete_tempfile }
        attachment.owned_by_amber?.should be_true
        ::File.exists?(attachment.path).should be_true
      ensure
        ::File.chmod(directory, 0o700)
      end

      attachment.delete_tempfile
      ::File.exists?(attachment.path).should be_false
      attachment.owned_by_amber?.should be_false
    end

    it "keeps a retained upload at its path for later use" do
      attachment = build_upload("for a job")
      path = attachment.retain!

      attachment.delete_tempfile

      path.should eq attachment.path
      ::File.read(path).should eq "for a job"
      expect_raises(IO::Error, /already moved or retained/) { attachment.move_to(::File.tempname) }
      ::File.delete(path)
    end

    it "leaves a file that replaced the tempfile at its path" do
      attachment = build_upload("original")
      # Written while the tempfile still exists, so it has its own inode.
      replacement = ::File.join(File.upload_directory, "replacement-#{Random::Secure.hex(8)}")
      ::File.write(replacement, "replacement")
      ::File.rename(replacement, attachment.path)

      attachment.delete_tempfile

      ::File.read(attachment.path).should eq "replacement"
      ::File.delete(attachment.path)
    end

    it "reuses one private upload directory owned by this user" do
      directory = File.upload_directory
      File.upload_directory.should eq directory
      ::File.basename(directory).should start_with "amber-uploads"

      info = ::File.info(directory, follow_symlinks: false)
      info.directory?.should be_true
      (info.permissions.value & 0o077).should eq 0
      {% if flag?(:unix) %}
        info.owner_id.should eq LibC.getuid.to_s
      {% end %}
    end

    it "keeps only a plain extension" do
      File.safe_extension("photo.JPG").should eq ".JPG"
      File.safe_extension("archive.tar.gz").should eq ".gz"
      File.safe_extension("weird.ex/t").should eq ""
      File.safe_extension("noextension").should eq ""
      File.safe_extension(nil).should eq ""
    end
  end
end

describe Amber::Router::File do
  # RFC 7578 section 4.2. Amber keeps a bounded ASCII filename suffix.
  describe ".safe_extension" do
    it "keeps an ordinary upload extension" do
      Amber::Router::File.safe_extension("report.pdf").should eq ".pdf"
    end

    context "at the boundary: one through sixteen letters or digits" do
      it "keeps the leading dot and the complete extension" do
        Amber::Router::File.safe_extension("a.b").should eq ".b"
        Amber::Router::File.safe_extension("a.1234567890abcdef").should eq ".1234567890abcdef"
      end
    end

    context "just past the boundary: missing, empty, long or malformed" do
      it "drops the entire suffix" do
        {nil, "a", "a.", "a.1234567890abcdefg", "a.é", "a.-"}.each do |input|
          Amber::Router::File.safe_extension(input).should be_empty
        end
      end
    end
  end
end

describe Amber::Router::File do
  # RFC 7578 section 4.2: a supplied filename is information about the upload,
  # and its directory components never choose where the upload is stored.
  describe "a relative filename with parent directory components" do
    it "keeps the name as metadata and stores the payload inside the upload directory" do
      attachment = build_upload("synthetic notes", filename: "../notes/example.txt")
      neighbor = build_upload("another upload")
      begin
        attachment.filename.should eq "../notes/example.txt"
        attachment.open_tempfile(&.gets_to_end).should eq "synthetic notes"
        ::File.dirname(attachment.path).should eq Amber::Router::File.upload_directory
        ::File.basename(attachment.path).should start_with "amber-upload"
        ::File.basename(attachment.path).should end_with ".txt"
        ::File.exists?(attachment.path).should be_true

        attachment.delete_tempfile

        ::File.exists?(attachment.path).should be_false
        neighbor.open_tempfile(&.gets_to_end).should eq "another upload"
      ensure
        attachment.delete_tempfile
        neighbor.delete_tempfile
      end
    end

    context "at the boundary: a filename that is only the parent directory" do
      it "keeps the name as metadata and adds no suffix to the tempfile" do
        attachment = build_upload("synthetic notes", filename: "..")
        begin
          attachment.filename.should eq ".."
          attachment.open_tempfile(&.gets_to_end).should eq "synthetic notes"
          ::File.dirname(attachment.path).should eq Amber::Router::File.upload_directory
          ::File.basename(attachment.path).should start_with "amber-upload"
          ::File.extname(attachment.path).should be_empty
        ensure
          attachment.delete_tempfile
        end
      end
    end
  end
end
