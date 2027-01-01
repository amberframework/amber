require "../../spec_helper"

struct Amber::Router::File
  # Runs the real selector with names isolated from other workers.
  def self.select_for_upload_spec(preferred : String, & : -> String) : String
    select_upload_directory(preferred) { yield }
  end
end

# Ask the OS independently of Amber, then add one grant to the same directory.
private def share_private_directory(path : String) : Nil
  {% if flag?(:win32) %}
    script = <<-'POWERSHELL'
      $ErrorActionPreference = 'Stop'
      $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
      $acl = Get-Acl -LiteralPath $env:UPLOAD_SPEC_PATH
      $sid = [Security.Principal.SecurityIdentifier]
      if ($acl.GetOwner($sid) -ne $user) { throw 'Expected the current user as owner' }
      $rules = $acl.GetAccessRules($true, $true, $sid)
      if ($rules.Count -ne 1 -or $rules[0].IdentityReference -ne $user -or $rules[0].AccessControlType -ne 'Allow') {
        throw 'Expected only the current user to have access'
      }
      $everyone = [Security.Principal.SecurityIdentifier]::new('S-1-1-0')
      $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($everyone, 'ListDirectory', 'Allow'))
      Set-Acl -LiteralPath $env:UPLOAD_SPEC_PATH -AclObject $acl
      POWERSHELL
    Process.run("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script],
      env: {"UPLOAD_SPEC_PATH" => path}, error: STDERR).success?.should be_true
  {% else %}
    (File.info(path).permissions.value & 0o077).should eq 0
    File.chmod(path, 0o701)
  {% end %}
end

describe Amber::Router::File do
  describe ".upload_directory" do
    context "at the boundary: only the current user has access" do
      it "creates a private directory and checks it again when its access changes" do
        path = File.tempname("amber-private-", nil)
        fallback = File.tempname("amber-fallback-", nil)
        begin
          Dir.exists?(path).should be_false
          2_u8.times do
            Amber::Router::File.select_for_upload_spec(path) { fail "Unexpected fallback" }.should eq path
          end
          share_private_directory(path)
          Dir.exists?(fallback).should be_false
          Amber::Router::File.select_for_upload_spec(path) { fallback }.should eq fallback
          Dir.empty?(path).should be_true
          Amber::Router::File.select_for_upload_spec(path) { fallback }.should eq fallback
          Amber::Router::File.select_for_upload_spec(fallback) { fail "Expected reuse" }.should eq fallback
        ensure
          Dir.delete(path) if Dir.exists?(path)
          Dir.delete(fallback) if Dir.exists?(fallback)
        end
      end
    end

    context "just past the boundary: the preferred path and ten alternatives are occupied" do
      it "leaves the file alone, stops after ten attempts, and can still select the tenth directory" do
        occupied = File.tempname("amber-file-", nil)
        last = File.tempname("amber-tenth-", nil)
        File.write(occupied, "occupied")
        begin
          attempts = 0_u8
          message = "Could not create a private upload directory in #{Dir.tempdir}"
          failure = expect_raises(IO::Error, message) do
            Amber::Router::File.select_for_upload_spec(occupied) do
              attempts += 1_u8
              occupied
            end
          end
          failure.message.should eq message
          attempts.should eq 10_u8
          attempts = 0_u8
          selected = Amber::Router::File.select_for_upload_spec(occupied) do
            Dir.exists?(last).should be_false
            attempts += 1_u8
            attempts == 10_u8 ? last : occupied
          end
          selected.should eq last
          attempts.should eq 10_u8
          Dir.exists?(last).should be_true
          File.read(occupied).should eq "occupied"
        ensure
          File.delete?(occupied)
          Dir.delete(last) if Dir.exists?(last)
        end
      end
    end

    it "refuses a link to a private directory and leaves its target alone" do
      target = File.tempname("amber-target-", nil)
      link = File.tempname("amber-link-", nil)
      fallback = File.tempname("amber-fallback-", nil)
      begin
        Amber::Router::File.select_for_upload_spec(target) { fail "Expected a private target" }.should eq target
        {% if flag?(:win32) %}
          script = "$ErrorActionPreference = 'Stop'; New-Item -ItemType Junction -Path $env:LINK -Target $env:TARGET"
          Process.run("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script],
            env: {"LINK" => link, "TARGET" => target}, error: STDERR).success?.should be_true
        {% else %}
          File.symlink(target, link)
        {% end %}
        Dir.exists?(link).should be_true
        Amber::Router::File.select_for_upload_spec(link) { fallback }.should eq fallback
        Dir.empty?(target).should be_true
        Dir.exists?(link).should be_true
      ensure
        File.delete?(link)
        Dir.delete(target) if Dir.exists?(target)
        Dir.delete(fallback) if Dir.exists?(fallback)
      end
    end

    it "bounds the allocation for each repeated directory check" do
      expected = Amber::Router::File.upload_directory
      expect_allocation_under(4_096_u64, "upload directory check", calls: 64) do
        Amber::Router::File.upload_directory.should eq expected
      end
    end
  end
end

private def upload_request(body : String, limit : UInt64) : HTTP::Request
  headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=Pet", "Content-Length" => body.bytesize.to_s}
  request = HTTP::Request.new("POST", "/pets", headers, body)
  limits = Amber::Configuration::ParamsConfig.new
  limits.max_multipart_restore_bytes = limit
  request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
  request
end

describe Amber::Router::Parsers::Multipart do
  field = "--Pet\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\nSpot\r\n"
  fields_only = "#{field}--Pet--\r\n"
  length = fields_only.bytesize.to_u64

  it "reads a file with the body copy disabled and removes it at teardown" do
    body = "#{field}--Pet\r\nContent-Disposition: form-data; name=\"note\"; filename=\"note.txt\"\r\n\r\nA note\r\n--Pet--\r\n"
    request = upload_request(body, 0_u64)
    begin
      upload = request.params.files["note"]
      request.params.multipart_form_params["name"].should eq "Spot"
      upload.filename.should eq "note.txt"
      upload.file.gets_to_end.should eq "A note"
      File.dirname(upload.path).should eq Amber::Router::File.upload_directory
      File.exists?(upload.path).should be_true
    ensure
      request.delete_uploaded_files
    end
    File.exists?(upload.path).should be_false
  end

  describe ".copy_body_for_restore" do
    it "starts using the private directory at one declared byte" do
      one = upload_request("x", 1_u64)
      copy = Amber::Router::Parsers::Multipart.copy_body_for_restore(one, one.param_budget.limits).should be_a(File)
      begin
        one.body.should be copy
        File.dirname(copy.path).should eq Amber::Router::File.upload_directory
        copy.gets_to_end.should eq "x"
      ensure
        Amber::Router::File.discard(copy)
      end
      File.exists?(copy.path).should be_false
    end

    context "just past the boundary: zero declared bytes" do
      it "returns nil and leaves the original stream in place" do
        empty = upload_request("", 1_u64)
        original = empty.body || fail "Expected a body"
        Amber::Router::Parsers::Multipart.copy_body_for_restore(empty, empty.param_budget.limits).should be_nil
        empty.body.should be original
      end
    end

    context "at the boundary: a form with only fields fits the restore limit exactly" do
      it "rewinds the copy in the private directory and removes it at teardown" do
        request = upload_request(fields_only, length)
        begin
          request.params.multipart_form_params["name"].should eq "Spot"
          request.params.files.empty?.should be_true
          copy = request.body.should be_a(File)
          File.dirname(copy.path).should eq Amber::Router::File.upload_directory
          copy.gets_to_end.should eq fields_only
        ensure
          request.delete_uploaded_files
        end
        copy.closed?.should be_true
        File.exists?(copy.path).should be_false
      end
    end

    context "just past the boundary: one byte over the restore limit or missing length" do
      it "reads the fields directly and leaves the original stream drained" do
        unknown = upload_request(fields_only, length)
        unknown.headers.delete("Content-Length")
        {upload_request(fields_only, length - 1_u64), unknown}.each do |request|
          original = request.body || fail "Expected a body"
          begin
            request.params.multipart_form_params["name"].should eq "Spot"
            request.params.files.empty?.should be_true
            request.body.should be original
            original.gets_to_end.should eq ""
          ensure
            request.delete_uploaded_files
          end
        end
      end
    end
  end
end
