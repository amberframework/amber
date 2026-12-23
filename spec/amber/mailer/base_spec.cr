require "../../spec_helper"

# Test mailer with both HTML and text bodies.
class TestWelcomeMailer < Amber::Mailer::Base
  def initialize(@user_name : String)
  end

  def html_body : String?
    "<h1>Welcome, #{@user_name}!</h1><p>Thanks for signing up.</p>"
  end

  def text_body : String?
    "Welcome, #{@user_name}! Thanks for signing up."
  end
end

# Test mailer with only a text body.
class TextOnlyMailer < Amber::Mailer::Base
  def html_body : String?
    nil
  end

  def text_body : String?
    "Plain text only"
  end
end

# Test mailer with only an HTML body.
class HtmlOnlyMailer < Amber::Mailer::Base
  def html_body : String?
    "<p>HTML only</p>"
  end

  def text_body : String?
    nil
  end
end

# Test mailer with no body content.
class EmptyMailer < Amber::Mailer::Base
  def html_body : String?
    nil
  end

  def text_body : String?
    nil
  end
end

describe Amber::Mailer::Base do
  before_each do
    Amber::Mailer::MemoryAdapter.clear
    Amber::Mailer::Configuration.reset
  end

  describe "fluent API" do
    it "sets recipients with #to" do
      mailer = TestWelcomeMailer.new("Alice")
      result = mailer.to("alice@example.com")
      result.should be(mailer)
      mailer.list_of_recipients.should eq(["alice@example.com"])
    end

    it "sets multiple recipients with #to" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer.to("a@example.com", "b@example.com")
      mailer.list_of_recipients.should eq(["a@example.com", "b@example.com"])
    end

    it "sets sender with #from" do
      mailer = TestWelcomeMailer.new("Alice")
      result = mailer.from("sender@example.com")
      result.should be(mailer)
      mailer.sender.should eq("sender@example.com")
    end

    it "sets subject with #subject" do
      mailer = TestWelcomeMailer.new("Alice")
      result = mailer.subject("Welcome!")
      result.should be(mailer)
      mailer.email_subject.should eq("Welcome!")
    end

    it "sets cc recipients with #cc" do
      mailer = TestWelcomeMailer.new("Alice")
      result = mailer.cc("cc1@example.com", "cc2@example.com")
      result.should be(mailer)
      mailer.list_of_cc_recipients.should eq(["cc1@example.com", "cc2@example.com"])
    end

    it "sets bcc recipients with #bcc" do
      mailer = TestWelcomeMailer.new("Alice")
      result = mailer.bcc("bcc@example.com")
      result.should be(mailer)
      mailer.list_of_bcc_recipients.should eq(["bcc@example.com"])
    end

    it "sets reply_to with #reply_to" do
      mailer = TestWelcomeMailer.new("Alice")
      result = mailer.reply_to("reply@example.com")
      result.should be(mailer)
      mailer.reply_to_address.should eq("reply@example.com")
    end

    it "adds custom headers with #header" do
      mailer = TestWelcomeMailer.new("Alice")
      result = mailer.header("X-Custom", "value")
      result.should be(mailer)
      mailer.custom_headers["X-Custom"].should eq("value")
    end

    it "supports method chaining" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer
        .to("alice@example.com")
        .from("sender@example.com")
        .subject("Welcome!")
        .cc("cc@example.com")
        .bcc("bcc@example.com")
        .reply_to("reply@example.com")
        .header("X-Test", "true")

      mailer.list_of_recipients.should eq(["alice@example.com"])
      mailer.sender.should eq("sender@example.com")
      mailer.email_subject.should eq("Welcome!")
      mailer.list_of_cc_recipients.should eq(["cc@example.com"])
      mailer.list_of_bcc_recipients.should eq(["bcc@example.com"])
      mailer.reply_to_address.should eq("reply@example.com")
      mailer.custom_headers["X-Test"].should eq("true")
    end
  end

  describe "#attach" do
    it "adds an attachment" do
      mailer = TestWelcomeMailer.new("Alice")
      content = "file data".to_slice
      result = mailer.attach("test.txt", content, "text/plain")

      result.should be(mailer)
      mailer.list_of_attachments.size.should eq(1)
      mailer.list_of_attachments[0].filename.should eq("test.txt")
      mailer.list_of_attachments[0].content.should eq(content)
      mailer.list_of_attachments[0].mime_type.should eq("text/plain")
    end

    it "defaults mime_type to application/octet-stream" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer.attach("data.bin", Bytes.new(4))
      mailer.list_of_attachments[0].mime_type.should eq("application/octet-stream")
    end

    it "supports multiple attachments" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer.attach("a.txt", "aaa".to_slice)
      mailer.attach("b.txt", "bbb".to_slice)
      mailer.list_of_attachments.size.should eq(2)
    end
  end

  describe "#build" do
    it "builds an Email struct from the mailer state" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer
        .to("alice@example.com")
        .from("sender@example.com")
        .subject("Welcome!")
        .cc("cc@example.com")
        .bcc("bcc@example.com")
        .reply_to("reply@example.com")

      email = mailer.build
      email.to.should eq(["alice@example.com"])
      email.from.should eq("sender@example.com")
      email.subject.should eq("Welcome!")
      email.cc.should eq(["cc@example.com"])
      email.bcc.should eq(["bcc@example.com"])
      email.reply_to.should eq("reply@example.com")
      email.html_body.not_nil!.should contain("Welcome, Alice!")
      email.text_body.should eq("Welcome, Alice! Thanks for signing up.")
    end

    it "uses default_from when from is not set" do
      Amber::Mailer::Configuration.configure do |config|
        config.default_from = "default@myapp.com"
      end

      mailer = TestWelcomeMailer.new("Alice")
      mailer.to("alice@example.com").subject("Test")

      email = mailer.build
      email.from.should eq("default@myapp.com")
    end

    it "prefers explicitly set from over default_from" do
      Amber::Mailer::Configuration.configure do |config|
        config.default_from = "default@myapp.com"
      end

      mailer = TestWelcomeMailer.new("Alice")
      mailer.to("alice@example.com").from("explicit@myapp.com").subject("Test")

      email = mailer.build
      email.from.should eq("explicit@myapp.com")
    end

    it "includes attachments in the built email" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer
        .to("alice@example.com")
        .from("sender@example.com")
        .attach("test.txt", "data".to_slice, "text/plain")

      email = mailer.build
      email.attachments.size.should eq(1)
      email.attachments[0].filename.should eq("test.txt")
    end
  end

  describe "#deliver" do
    it "delivers an email using the configured adapter" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer
        .to("alice@example.com")
        .from("sender@example.com")
        .subject("Welcome!")

      result = mailer.deliver
      result.is_successful.should be_true

      Amber::Mailer::MemoryAdapter.count.should eq(1)
      delivered = Amber::Mailer::MemoryAdapter.last.not_nil!
      delivered.to.should eq(["alice@example.com"])
      delivered.from.should eq("sender@example.com")
      delivered.subject.should eq("Welcome!")
    end

    it "delivers text-only emails" do
      mailer = TextOnlyMailer.new
      mailer.to("user@example.com").from("sender@example.com").subject("Text")

      result = mailer.deliver
      result.is_successful.should be_true

      delivered = Amber::Mailer::MemoryAdapter.last.not_nil!
      delivered.text_body.should eq("Plain text only")
      delivered.html_body.should be_nil
    end

    it "delivers HTML-only emails" do
      mailer = HtmlOnlyMailer.new
      mailer.to("user@example.com").from("sender@example.com").subject("HTML")

      result = mailer.deliver
      result.is_successful.should be_true

      delivered = Amber::Mailer::MemoryAdapter.last.not_nil!
      delivered.html_body.should eq("<p>HTML only</p>")
      delivered.text_body.should be_nil
    end

    it "delivers emails with no body" do
      mailer = EmptyMailer.new
      mailer.to("user@example.com").from("sender@example.com").subject("Empty")

      result = mailer.deliver
      result.is_successful.should be_true

      delivered = Amber::Mailer::MemoryAdapter.last.not_nil!
      delivered.html_body.should be_nil
      delivered.text_body.should be_nil
    end

    it "delivers emails with attachments" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer
        .to("alice@example.com")
        .from("sender@example.com")
        .subject("With attachment")
        .attach("report.pdf", "pdf content".to_slice, "application/pdf")

      result = mailer.deliver
      result.is_successful.should be_true

      delivered = Amber::Mailer::MemoryAdapter.last.not_nil!
      delivered.attachments.size.should eq(1)
      delivered.attachments[0].filename.should eq("report.pdf")
    end
  end

  describe "an email owns its parts (#2014)" do
    it "sends the attachment's bytes as they were when attached" do
      buffer = "original".to_slice.dup
      mailer = TextOnlyMailer.new
      mailer.to("user@example.com").from("sender@example.com").subject("Report")
      mailer.attach("a.txt", buffer)
      "reused!!".to_slice.copy_to(buffer)

      mailer.deliver.is_successful.should be_true
      delivered = Amber::Mailer::MemoryAdapter.last.not_nil!
      String.new(delivered.attachments[0].content).should eq "original"
      delivered.to_mime.should contain(Base64.strict_encode("original"))
    end

    it "leaves a recorded email unchanged when the mailer changes after delivery" do
      mailer = TextOnlyMailer.new
      mailer.to("user@example.com").from("sender@example.com").subject("Report")
      mailer.header("X-Before", "1")
      mailer.attach("a.txt", "a".to_slice)
      mailer.deliver.is_successful.should be_true

      mailer.header("X-A", "1")
      mailer.header("X-Before", "2")
      mailer.attach("b.txt", "b".to_slice)
      mailer.list_of_recipients << "late@example.com"
      mailer.list_of_cc_recipients << "late-cc@example.com"
      mailer.list_of_bcc_recipients << "late-bcc@example.com"

      delivered = Amber::Mailer::MemoryAdapter.last.not_nil!
      delivered.headers.should eq({"X-Before" => "1"})
      delivered.attachments.map(&.filename).should eq ["a.txt"]
      delivered.to.should eq ["user@example.com"]
      delivered.cc.should be_empty
      delivered.bcc.should be_empty
    end
  end

  describe "#attach_file" do
    it "attaches the file's bytes under its base name" do
      path = File.tempname("attach-file-spec", ".txt")
      File.write(path, "file bytes")
      begin
        mailer = TestWelcomeMailer.new("Alice")
        mailer.attach_file(path, mime_type: "text/plain").should be(mailer)
        attachment = mailer.list_of_attachments[0]
        attachment.filename.should eq File.basename(path)
        String.new(attachment.content).should eq "file bytes"
        attachment.mime_type.should eq "text/plain"
      ensure
        File.delete(path)
      end
    end

    context "at the boundary: an empty file, and a 1 MiB file copied once" do
      it "attaches an empty file as zero bytes" do
        path = File.tempname("attach-file-spec", ".txt")
        File.write(path, "")
        begin
          mailer = TestWelcomeMailer.new("Alice").attach_file(path)
          mailer.list_of_attachments[0].content.should be_empty
        ensure
          File.delete(path)
        end
      end

      it "allocates under 1.5 MiB per call for a 1 MiB file, where reading then copying took over 2 MiB" do
        path = File.tempname("attach-file-spec", ".bin")
        File.write(path, Bytes.new(1_048_576, 7_u8))
        begin
          allocated = bytes_allocated_per_call(4) { TestWelcomeMailer.new("Alice").attach_file(path) }
          allocated.should be >= 1_048_576_u64
          allocated.should be < 1_572_864_u64
        ensure
          File.delete(path)
        end
      end
    end

    context "just past the boundary: no file at the path" do
      it "raises File::NotFoundError and attaches nothing" do
        mailer = TestWelcomeMailer.new("Alice")
        path = File.tempname("attach-file-spec-missing", ".txt")
        expect_raises(File::NotFoundError, "Error opening file with mode 'r': '#{path}': No such file or directory") do
          mailer.attach_file(path)
        end
        mailer.list_of_attachments.should be_empty
      end
    end
  end

  describe Amber::Mailer::Attachment do
    # Slice#[]= raises a plain Exception for a read-only slice (Crystal's
    # Slice#check_writable); the message names the cause.
    it "refuses a write into its bytes, so a built email keeps what it was given" do
      mailer = TestWelcomeMailer.new("Alice")
      mailer.attach("a.txt", "abc".to_slice.dup, "text/plain")
      built = mailer.build
      expect_raises(Exception, "Can't write to read-only Slice") do
        mailer.list_of_attachments[0].content[0] = 'x'.ord.to_u8
      end
      String.new(built.attachments[0].content).should eq "abc"
      String.new(mailer.list_of_attachments[0].content).should eq "abc"
    end

    it "refuses a write into the bytes of an attachment read by attach_file" do
      path = File.tempname("attach-file-spec", ".txt")
      File.write(path, "abc")
      begin
        mailer = TestWelcomeMailer.new("Alice").attach_file(path)
        expect_raises(Exception, "Can't write to read-only Slice") do
          mailer.list_of_attachments[0].content[0] = 'x'.ord.to_u8
        end
      ensure
        File.delete(path)
      end
    end

    it "takes a String's bytes for .new and refuses a write into them" do
      attachment = Amber::Mailer::Attachment.new("a.txt", "abc", "text/plain")
      String.new(attachment.content).should eq "abc"
      attachment.mime_type.should eq "text/plain"
      expect_raises(Exception, "Can't write to read-only Slice") do
        attachment.content[0] = 'x'.ord.to_u8
      end
    end

    it "keeps its own copy of the bytes given to .new" do
      buffer = "abc".to_slice.dup
      attachment = Amber::Mailer::Attachment.new(filename: "a.txt", content: buffer)
      buffer[0] = 'x'.ord.to_u8
      String.new(attachment.content).should eq "abc"
    end
  end
end
