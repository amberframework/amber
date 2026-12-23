require "../../spec_helper"
require "file_utils"
require "socket"

private FIXTURE_CREDENTIALS_DIRECTORY = File.expand_path("./spec/support/credentials/app_service")

struct SpecAppCredentials
  include YAML::Serializable

  property secret_key_base : String = ""
  property database_url : String? = nil
  property smtp_password : String? = nil

  @[YAML::Field(key: "multiline_note")]
  property note : String = ""

  def initialize
  end
end

struct SpecPortCredentials
  include YAML::Serializable

  property port : Int32 = 0

  def initialize
  end
end

struct SpecRequiredCredentials
  include YAML::Serializable

  property signing_key : String

  def initialize(@signing_key : String)
  end
end

struct SpecTraversingCredentials
  include YAML::Serializable

  @[YAML::Field(key: "../escape")]
  property escape : String = ""

  def initialize
  end
end

# A converter that rejects some values with an error quoting them, as an
# application's own converter might.
module SpecQuotingConverter
  def self.from_yaml(ctx : YAML::ParseContext, node : YAML::Nodes::Node) : String
    value = String.new(ctx, node)
    raise ArgumentError.new("rejected #{value}") if value.starts_with?("agentc-placeholder:rejected")
    value
  end

  def self.to_yaml(value : String, yaml : YAML::Nodes::Builder) : Nil
    value.to_yaml(yaml)
  end
end

struct SpecConvertedCredentials
  include YAML::Serializable

  @[YAML::Field(converter: SpecQuotingConverter)]
  property api_token : String = ""

  def initialize
  end
end

# Builds a throwaway credentials directory and an "outside" directory
# beside it, yields both, and removes them afterwards.
private def with_scratch_directories(&)
  scratch = File.join(Dir.tempdir, "amber-credentials-spec-#{Random::Secure.hex(8)}")
  credentials = File.join(scratch, "credentials")
  outside = File.join(scratch, "outside")
  Dir.mkdir_p(credentials)
  Dir.mkdir_p(outside)
  begin
    yield credentials, outside
  ensure
    FileUtils.rm_rf(scratch)
  end
end

private def with_short_socket_directory(&)
  base_dir = Dir.tempdir.bytesize > 60 ? "/tmp" : Dir.tempdir
  scratch = File.join(base_dir, "ac-#{Random::Secure.hex(4)}")
  Dir.mkdir_p(scratch)
  begin
    yield scratch
  ensure
    FileUtils.rm_rf(scratch)
  end
end

# Reads the fixture directory into *key* the way `register_credentials`
# does, without its check that settings are not loaded yet.
private def store_fixture_credentials(key : String) : Nil
  values = Amber::Configuration::CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY).read_for(SpecAppCredentials)
  section = Amber::Configuration::CredentialsDirectory.section_from(SpecAppCredentials, values, FIXTURE_CREDENTIALS_DIRECTORY)
  Amber::Configuration.store_credentials_section(key, section, values)
end

module Amber::Configuration
  describe CredentialsDirectory do
    describe ".new" do
      it "keeps the default caps, 64 KiB per file and 1 MiB in all, as UInt32" do
        directory = CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY)
        directory.maximum_file_size.should eq 65_536_u32
        directory.maximum_total_size.should eq 1_048_576_u32
      end

      context "at the boundary: caps of 0 and 2147483647" do
        it "accepts both" do
          {0_u32, CredentialsDirectory::LARGEST_ALLOWED_SIZE}.each do |cap|
            directory = CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY, maximum_file_size: cap, maximum_total_size: cap)
            directory.maximum_file_size.should eq cap
            directory.maximum_total_size.should eq cap
          end
          CredentialsDirectory::LARGEST_ALLOWED_SIZE.should eq 2_147_483_647_u32
        end
      end

      context "just past the boundary: a cap of 2147483648" do
        it "raises ArgumentError naming the cap and its range" do
          expect_raises(ArgumentError, "maximum_file_size must be between 0 and 2147483647 bytes") do
            CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY, maximum_file_size: 2_147_483_648_u32)
          end
          expect_raises(ArgumentError, "maximum_total_size must be between 0 and 2147483647 bytes") do
            CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY, maximum_total_size: UInt32::MAX)
          end
        end
      end
    end

    describe "#read" do
      it "reads one entry per file, keyed by file name, contents byte for byte" do
        credentials = CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY).read

        credentials.keys.should eq ["database_url", "multiline_note", "secret_key_base", "smtp_password"]
        credentials["secret_key_base"].should eq "fixture-secret-key-base-0123456789abcdef0123456789"
        credentials["database_url"].should eq "postgres://fixture:fixture@localhost/fixture_app"
        credentials["multiline_note"].should eq "line one\nline two\n"
      end

      it "follows a symlink whose target stays inside the directory" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "real_key"), "inside")
          File.symlink(File.join(credentials, "real_key"), File.join(credentials, "linked_key"))

          CredentialsDirectory.new(credentials).read["linked_key"].should eq "inside"
        end
      end

      it "raises CredentialsDirectoryNotFound for a missing directory" do
        expect_raises(Amber::Exceptions::CredentialsDirectoryNotFound, /not found/) do
          CredentialsDirectory.new("./spec/support/credentials/no_such_service").read
        end
      end

      it "raises CredentialsDirectoryNotFound when the path is a file" do
        expect_raises(Amber::Exceptions::CredentialsDirectoryNotFound, "Credentials directory not found: #{File.join(FIXTURE_CREDENTIALS_DIRECTORY, "secret_key_base")}") do
          CredentialsDirectory.new(File.join(FIXTURE_CREDENTIALS_DIRECTORY, "secret_key_base")).read
        end
      end

      it "raises CredentialSymlinkOutsideDirectory for a link that leaves the directory" do
        with_scratch_directories do |credentials, outside|
          File.write(File.join(outside, "stolen"), "outside-value")
          File.symlink(File.join(outside, "stolen"), File.join(credentials, "api_key"))

          error = expect_raises(Amber::Exceptions::CredentialSymlinkOutsideDirectory) do
            CredentialsDirectory.new(credentials).read
          end
          error.message.should eq %(Credential "api_key" in #{credentials} is a symlink whose target is not directly inside the directory)
          error.message.to_s.should_not contain "outside-value"
        end
      end

      it "raises CredentialSymlinkOutsideDirectory for a relative link that climbs out" do
        with_scratch_directories do |credentials, outside|
          File.write(File.join(outside, "stolen"), "outside-value")
          File.symlink("../outside/stolen", File.join(credentials, "api_key"))

          expect_raises(Amber::Exceptions::CredentialSymlinkOutsideDirectory, %(Credential "api_key" in #{credentials} is a symlink whose target is not directly inside the directory)) do
            CredentialsDirectory.new(credentials).read
          end
        end
      end

      it "raises CredentialSymlinkOutsideDirectory for a link into a subdirectory" do
        with_scratch_directories do |credentials, _outside|
          Dir.mkdir(File.join(credentials, "nested"))
          File.write(File.join(credentials, "nested", "inner_key"), "nested-value")
          File.symlink(File.join(credentials, "nested", "inner_key"), File.join(credentials, "api_key"))

          expect_raises(Amber::Exceptions::CredentialSymlinkOutsideDirectory, /api_key/) do
            CredentialsDirectory.new(credentials).read_credential("api_key")
          end
        end
      end

      it "raises CredentialNotARegularFile for a FIFO without waiting for a writer" do
        with_scratch_directories do |credentials, _outside|
          fifo = File.join(credentials, "fifo_key")
          status = Process.run("mkfifo", [fifo])
          pending!("mkfifo is not available") unless status.success?

          expect_raises(Amber::Exceptions::CredentialNotARegularFile, /fifo_key/) do
            CredentialsDirectory.new(credentials).read_credential("fifo_key")
          end
        end
      end

      it "raises CredentialsDirectoryTooLarge when the files together exceed the total cap" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "first_key"), "a" * 10)
          File.write(File.join(credentials, "second_key"), "b" * 10)

          error = expect_raises(Amber::Exceptions::CredentialsDirectoryTooLarge) do
            CredentialsDirectory.new(credentials, maximum_total_size: 30_u32).read
          end
          error.message.should eq "Credentials in #{credentials} are larger than the 30-byte total cap"
          error.message.to_s.should_not contain "a" * 10
        end
      end

      it "stops reading a file at what the total cap leaves, below the per-file cap" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "large_key"), "c" * 5000)

          reader = CredentialsDirectory.new(credentials, maximum_file_size: 10_000_u32, maximum_total_size: 100_u32)
          expect_raises(Amber::Exceptions::CredentialsDirectoryTooLarge, "Credentials in #{credentials} are larger than the 100-byte total cap") { reader.read }
          expect_raises(Amber::Exceptions::CredentialsDirectoryTooLarge, "Credentials in #{credentials} are larger than the 100-byte total cap") { reader.read_credential("large_key") }
        end
      end

      it "charges a name against the total cap only when its file exists" do
        with_scratch_directories do |credentials, _outside|
          reader = CredentialsDirectory.new(credentials, maximum_total_size: 2_u32)
          reader.read_for(SpecAppCredentials).should be_empty
          reader.read_credential?("absent_key").should be_nil
        end
      end

      it "refuses a dangling link that points outside without checking the target" do
        with_scratch_directories do |credentials, outside|
          File.symlink(File.join(outside, "never_written"), File.join(credentials, "api_key"))

          expect_raises(Amber::Exceptions::CredentialSymlinkOutsideDirectory, %(Credential "api_key" in #{credentials} is a symlink whose target is not directly inside the directory)) do
            CredentialsDirectory.new(credentials).read_credential("api_key")
          end
        end
      end

      it "refuses a link to the parent directory before opening anything" do
        with_scratch_directories do |credentials, _outside|
          File.symlink("..", File.join(credentials, "api_key"))

          expect_raises(Amber::Exceptions::CredentialSymlinkOutsideDirectory, %(Credential "api_key" in #{credentials} is a symlink whose target is not directly inside the directory)) do
            CredentialsDirectory.new(credentials).read_credential("api_key")
          end
        end
      end

      it "refuses a path target that climbs out and back in with .." do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "real_key"), "inside-value")
          climbing_target = File.join("..", File.basename(credentials), "real_key")
          File.symlink(climbing_target, File.join(credentials, "api_key"))

          expect_raises(Amber::Exceptions::CredentialSymlinkOutsideDirectory, %(Credential "api_key" in #{credentials} is a symlink whose target is not directly inside the directory)) do
            CredentialsDirectory.new(credentials).read_credential("api_key")
          end
        end
      end

      it "raises CredentialNotARegularFile for a subdirectory" do
        with_scratch_directories do |credentials, _outside|
          Dir.mkdir(File.join(credentials, "nested"))

          expect_raises(Amber::Exceptions::CredentialNotARegularFile, /nested/) do
            CredentialsDirectory.new(credentials).read
          end
        end
      end

      it "raises CredentialUnreadable for a file the process may not read" do
        with_scratch_directories do |credentials, _outside|
          locked = File.join(credentials, "locked_key")
          File.write(locked, "locked-value")
          File.chmod(locked, 0o000)

          # Root reads any file, so the check only means something for other users.
          if File::Info.readable?(locked)
            pending!("running as a user that can read mode 000 files")
          end

          begin
            error = expect_raises(Amber::Exceptions::CredentialUnreadable) do
              CredentialsDirectory.new(credentials).read
            end
            error.message.should eq %(Credential "locked_key" in #{credentials} is not readable by this process)
            error.message.to_s.should_not contain "locked-value"
          ensure
            File.chmod(locked, 0o600)
          end
        end
      end

      it "raises CredentialTooLarge for a file over the size cap" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "big_key"), "x" * 17)

          error = expect_raises(Amber::Exceptions::CredentialTooLarge) do
            CredentialsDirectory.new(credentials, maximum_file_size: 16_u32).read
          end
          error.message.should eq %(Credential "big_key" in #{credentials} is larger than the 16-byte cap)
          error.message.to_s.should_not contain "x" * 17
        end
      end

      it "accepts a file exactly at the size cap" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "edge_key"), "y" * 16)

          CredentialsDirectory.new(credentials, maximum_file_size: 16_u32).read["edge_key"].should eq "y" * 16
        end
      end

      it "reads an empty directory as no credentials" do
        with_scratch_directories do |credentials, _outside|
          CredentialsDirectory.new(credentials).read.should be_empty
        end
      end

      context "at the boundary: single-hop symlink to a regular file" do
        it "reads the linked regular file cleanly" do
          with_scratch_directories do |credentials, _outside|
            File.write(File.join(credentials, "target_key"), "secret-value")
            File.symlink("target_key", File.join(credentials, "alias_key"))

            CredentialsDirectory.new(credentials).read["alias_key"].should eq "secret-value"
          end
        end
      end

      context "just past the boundary: UNIX domain socket as entry or directory path" do
        it "raises CredentialNotARegularFile for a UNIX socket entry and CredentialsDirectoryNotFound for a socket directory" do
          with_short_socket_directory do |credentials|
            sock_path = File.join(credentials, "sock_key")
            server = UNIXServer.new(sock_path)
            begin
              expect_raises(Amber::Exceptions::CredentialNotARegularFile, /sock_key/) do
                CredentialsDirectory.new(credentials).read
              end

              expect_raises(Amber::Exceptions::CredentialsDirectoryNotFound, "Credentials directory not found: #{sock_path}") do
                CredentialsDirectory.new(sock_path).read
              end
            ensure
              server.close
              File.delete?(sock_path)
            end
          end
        end
      end
    end

    describe "#read_credential" do
      it "reads one credential by name" do
        CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY)
          .read_credential("database_url")
          .should eq "postgres://fixture:fixture@localhost/fixture_app"
      end

      it "raises CredentialPathTraversal for names that leave the directory" do
        directory = CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY)
        ["../app_service/secret_key_base", "..", ".", "", "nested/key", "/etc/passwd", "key\0", "k" * 256].each do |name|
          expect_raises(Amber::Exceptions::CredentialPathTraversal, "Credential name #{name.inspect} is not a plain file name inside #{FIXTURE_CREDENTIALS_DIRECTORY}") do
            directory.read_credential(name)
          end
        end
      end

      it "raises CredentialNotFound for a name with no file" do
        expect_raises(Amber::Exceptions::CredentialNotFound, /missing_key/) do
          CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY).read_credential("missing_key")
        end
      end

      it "returns nil from read_credential? for a name with no file" do
        CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY).read_credential?("missing_key").should be_nil
      end

      it "raises CredentialNotFound for a dangling symlink" do
        with_scratch_directories do |credentials, _outside|
          File.symlink(File.join(credentials, "gone"), File.join(credentials, "dangling_key"))

          expect_raises(Amber::Exceptions::CredentialNotFound, %(Credential "dangling_key" not found in #{credentials})) do
            CredentialsDirectory.new(credentials).read_credential("dangling_key")
          end
        end
      end

      context "at the boundary: symlink inside the directory to a regular credential" do
        it "reads the credential value through the symlink" do
          with_scratch_directories do |credentials, _outside|
            File.write(File.join(credentials, "real_key"), "ok-value")
            File.symlink("real_key", File.join(credentials, "link_key"))

            CredentialsDirectory.new(credentials).read_credential("link_key").should eq "ok-value"
          end
        end
      end

      context "just past the boundary: UNIX domain socket entry, symlink to socket, or socket directory" do
        it "raises CredentialNotARegularFile for a socket entry or symlink to socket, and CredentialsDirectoryNotFound when directory is a socket" do
          with_short_socket_directory do |credentials|
            sock_path = File.join(credentials, "sock_key")
            server = UNIXServer.new(sock_path)
            begin
              File.symlink("sock_key", File.join(credentials, "sock_link"))
              expect_raises(Amber::Exceptions::CredentialNotARegularFile, /sock_key/) do
                CredentialsDirectory.new(credentials).read_credential("sock_key")
              end
              expect_raises(Amber::Exceptions::CredentialNotARegularFile, /sock_link/) do
                CredentialsDirectory.new(credentials).read_credential("sock_link")
              end
              expect_raises(Amber::Exceptions::CredentialsDirectoryNotFound, "Credentials directory not found: #{sock_path}") do
                CredentialsDirectory.new(sock_path).read_credential("any")
              end
            ensure
              server.close
              File.delete?(sock_path)
            end
          end
        end
      end

      it "counts the name and contents against the total cap" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "api_key"), "k" * 20)

          directory = CredentialsDirectory.new(credentials, maximum_file_size: 64_u32, maximum_total_size: 16_u32)
          error = expect_raises(Amber::Exceptions::CredentialsDirectoryTooLarge) do
            directory.read_credential("api_key")
          end
          error.message.should eq "Credentials in #{credentials} are larger than the 16-byte total cap"
          error.message.to_s.should_not contain "k" * 20
          expect_raises(Amber::Exceptions::CredentialsDirectoryTooLarge, "Credentials in #{credentials} are larger than the 16-byte total cap") do
            directory.read_credential?("api_key")
          end
        end
      end

      it "reads through a directory path that is itself a symlink" do
        with_scratch_directories do |credentials, outside|
          File.write(File.join(credentials, "api_key"), "through-the-link")
          linked_directory = File.join(outside, "linked_credentials")
          File.symlink(credentials, linked_directory)

          CredentialsDirectory.new(linked_directory).read_credential("api_key").should eq "through-the-link"
        end
      end

      it "refuses a link to a link, even inside the directory" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "real_key"), "inside")
          File.symlink("real_key", File.join(credentials, "first_link"))
          File.symlink("first_link", File.join(credentials, "second_link"))

          CredentialsDirectory.new(credentials).read_credential("first_link").should eq "inside"
          expect_raises(Amber::Exceptions::CredentialSymlinkOutsideDirectory, /second_link/) do
            CredentialsDirectory.new(credentials).read_credential("second_link")
          end
        end
      end
    end

    describe "#read_into" do
      it "builds the typed section, honoring YAML key renames" do
        credentials = CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY).read_into(SpecAppCredentials)

        credentials.secret_key_base.should eq "fixture-secret-key-base-0123456789abcdef0123456789"
        credentials.database_url.should eq "postgres://fixture:fixture@localhost/fixture_app"
        credentials.note.should eq "line one\nline two\n"
      end

      it "keeps a credential whose contents read as YAML null as that text" do
        credentials = CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY).read_into(SpecAppCredentials)

        credentials.smtp_password.should eq "null"
      end

      it "keeps the default for a field with no file" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "secret_key_base"), "only-this-one")

          section = CredentialsDirectory.new(credentials).read_into(SpecAppCredentials)
          section.secret_key_base.should eq "only-this-one"
          section.database_url.should be_nil
        end
      end

      it "neither reads nor checks files the section does not declare" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "secret_key_base"), "small")
          File.write(File.join(credentials, "unrelated_big_file"), "z" * 64)
          Dir.mkdir(File.join(credentials, "unrelated_directory"))

          section = CredentialsDirectory.new(credentials, maximum_file_size: 16_u32).read_into(SpecAppCredentials)
          section.secret_key_base.should eq "small"
        end
      end

      it "raises CredentialsDoNotFitSection without quoting the value" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "port"), "not-a-port-secret")

          error = expect_raises(Amber::Exceptions::CredentialsDoNotFitSection, /SpecPortCredentials/) do
            CredentialsDirectory.new(credentials).read_into(SpecPortCredentials)
          end
          error.message.should eq "Credentials in #{credentials} do not fit SpecPortCredentials: every field must be a String (or String?) and every field without a default needs a credential file"
          error.message.to_s.should_not contain "not-a-port-secret"
        end
      end

      it "raises CredentialsDoNotFitSection when a required field has no file" do
        with_scratch_directories do |credentials, _outside|
          expect_raises(Amber::Exceptions::CredentialsDoNotFitSection, "Credentials in #{credentials} do not fit SpecRequiredCredentials: every field must be a String (or String?) and every field without a default needs a credential file") do
            CredentialsDirectory.new(credentials).read_into(SpecRequiredCredentials)
          end
        end
      end

      it "raises CredentialsDoNotFitSection, not the converter's error that quotes the value" do
        with_scratch_directories do |credentials, _outside|
          File.write(File.join(credentials, "api_token"), "agentc-placeholder:rejected-token")

          error = expect_raises(Amber::Exceptions::CredentialsDoNotFitSection, /SpecConvertedCredentials/) do
            CredentialsDirectory.new(credentials).read_into(SpecConvertedCredentials)
          end
          error.message.should eq "Credentials in #{credentials} do not fit SpecConvertedCredentials: every field must be a String (or String?) and every field without a default needs a credential file"
          error.message.to_s.should_not contain "rejected-token"
          error.cause.should be_nil
        end
      end
    end

    describe "#read_credential?" do
      it "reads an existing credential or returns nil when absent" do
        directory = CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY)
        directory.read_credential?("database_url").should eq "postgres://fixture:fixture@localhost/fixture_app"
        directory.read_credential?("no_such_key").should be_nil
      end

      context "at the boundary: dangling symlink inside the directory" do
        it "returns nil without raising" do
          with_scratch_directories do |credentials, _outside|
            File.symlink("missing_target", File.join(credentials, "dangling_link"))
            CredentialsDirectory.new(credentials).read_credential?("dangling_link").should be_nil
          end
        end
      end

      context "just past the boundary: UNIX domain socket entry or socket directory" do
        it "raises CredentialNotARegularFile for a socket entry and CredentialsDirectoryNotFound for a socket directory" do
          with_short_socket_directory do |credentials|
            sock_path = File.join(credentials, "sock_key")
            server = UNIXServer.new(sock_path)
            begin
              expect_raises(Amber::Exceptions::CredentialNotARegularFile, /sock_key/) do
                CredentialsDirectory.new(credentials).read_credential?("sock_key")
              end
              expect_raises(Amber::Exceptions::CredentialsDirectoryNotFound, "Credentials directory not found: #{sock_path}") do
                CredentialsDirectory.new(sock_path).read_credential?("any")
              end
            ensure
              server.close
              File.delete?(sock_path)
            end
          end
        end
      end
    end

    describe "#read_for" do
      it "raises CredentialPathTraversal for a declared key that is not a plain file name" do
        expect_raises(Amber::Exceptions::CredentialPathTraversal, /escape/) do
          CredentialsDirectory.new(FIXTURE_CREDENTIALS_DIRECTORY).read_for(SpecTraversingCredentials)
        end
      end

      context "at the boundary: directory missing optional declared files" do
        it "returns only the declared credentials present in the directory" do
          with_scratch_directories do |credentials, _outside|
            File.write(File.join(credentials, "secret_key_base"), "agentc-placeholder:present-value")
            CredentialsDirectory.new(credentials).read_for(SpecAppCredentials).should eq({"secret_key_base" => "agentc-placeholder:present-value"})
          end
        end
      end

      context "just past the boundary: declared credential is a UNIX domain socket" do
        it "raises CredentialNotARegularFile" do
          with_short_socket_directory do |credentials|
            sock_path = File.join(credentials, "secret_key_base")
            server = UNIXServer.new(sock_path)
            begin
              expect_raises(Amber::Exceptions::CredentialNotARegularFile, /secret_key_base/) do
                CredentialsDirectory.new(credentials).read_for(SpecAppCredentials)
              end
            ensure
              server.close
              File.delete?(sock_path)
            end
          end
        end
      end
    end
  end

  describe ".register_custom" do
    it "drops a key's credentials marker when the key is registered again" do
      store_fixture_credentials("spec_reregistered_credentials")
      Amber::Configuration.credential_section?("spec_reregistered_credentials").should be_true

      Amber::Configuration.register_custom("spec_reregistered_credentials", SpecAppCredentials.new)
      Amber::Configuration.credential_section?("spec_reregistered_credentials").should be_false
      Amber::Configuration.credential_source("spec_reregistered_credentials").should be_nil
    end
  end

  describe ".register_credentials" do
    it "raises CredentialsRegisteredAfterSettingsLoad once Amber.settings is loaded" do
      # spec_helper loads Amber.settings before any spec runs.
      Amber.settings_loaded?.should be_true

      expect_raises(Amber::Exceptions::CredentialsRegisteredAfterSettingsLoad, /spec_late_credentials/) do
        Amber::Configuration.register_credentials(:spec_late_credentials, SpecAppCredentials, FIXTURE_CREDENTIALS_DIRECTORY)
      end
      Amber::Configuration.custom_config_defaults.has_key?("spec_late_credentials").should be_false
    end

    context "at the boundary: caps of 2147483647" do
      it "accepts the caps, and goes on to refuse the late registration" do
        expect_raises(Amber::Exceptions::CredentialsRegisteredAfterSettingsLoad, /spec_late_credentials/) do
          Amber::Configuration.register_credentials(:spec_late_credentials, SpecAppCredentials, FIXTURE_CREDENTIALS_DIRECTORY,
            maximum_file_size: Amber::Configuration::CredentialsDirectory::LARGEST_ALLOWED_SIZE,
            maximum_total_size: Amber::Configuration::CredentialsDirectory::LARGEST_ALLOWED_SIZE)
        end
      end
    end

    context "just past the boundary: a cap of 2147483648" do
      it "raises ArgumentError naming the cap before anything else" do
        expect_raises(ArgumentError, "maximum_total_size must be between 0 and 2147483647 bytes") do
          Amber::Configuration.register_credentials(:spec_late_credentials, SpecAppCredentials, FIXTURE_CREDENTIALS_DIRECTORY,
            maximum_total_size: 2_147_483_648_u32)
        end
        Amber::Configuration.custom_config_defaults.has_key?("spec_late_credentials").should be_false
      end
    end
  end

  describe "a registered credentials section" do
    it "reaches typed settings through the loader" do
      store_fixture_credentials("spec_loaded_credentials")

      settings = Amber::Environment::Loader.new(:v2_minimal, "./spec/support/config/").settings
      credentials = settings.custom(:spec_loaded_credentials, SpecAppCredentials)
      credentials.secret_key_base.should eq "fixture-secret-key-base-0123456789abcdef0123456789"
      credentials.database_url.should eq "postgres://fixture:fixture@localhost/fixture_app"
    end

    it "takes an AMBER_ override over the credential file" do
      store_fixture_credentials("spec_overridden_credentials")

      ENV["AMBER_SPEC_OVERRIDDEN_CREDENTIALS_DATABASE_URL"] = "postgres://override/db"
      begin
        settings = Amber::Environment::Loader.new(:v2_minimal, "./spec/support/config/").settings
        credentials = settings.custom(:spec_overridden_credentials, SpecAppCredentials)
        credentials.database_url.should eq "postgres://override/db"
        credentials.secret_key_base.should eq "fixture-secret-key-base-0123456789abcdef0123456789"
        credentials.smtp_password.should eq "null"
      ensure
        ENV.delete("AMBER_SPEC_OVERRIDDEN_CREDENTIALS_DATABASE_URL")
      end
    end

    it "is rejected when the YAML file defines the same section" do
      store_fixture_credentials("spec_yaml_conflict_credentials")

      error = expect_raises(Amber::Exceptions::ConfigurationError, /spec_yaml_conflict_credentials is loaded from the credentials directory/) do
        Amber::Environment::Loader.new(:v2_with_credentials_section, "./spec/support/config/").settings
      end
      settings_file = File.expand_path("./spec/support/config/v2_with_credentials_section.yml")
      error.message.should eq "spec_yaml_conflict_credentials is loaded from the credentials directory; remove the spec_yaml_conflict_credentials section from #{settings_file}"
      error.message.to_s.should_not contain "from-yaml"
    end
  end
end
