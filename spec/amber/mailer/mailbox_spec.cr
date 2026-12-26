require "../../spec_helper"

# Strings that are something other than exactly one mailbox. Each would add a
# recipient, or change who the recipient is, if it were written into a header
# as given.
LIST_OF_STRINGS_THAT_ARE_NOT_ONE_MAILBOX = {
  "attacker@evil.example,victim@example.com",
  "attacker@evil.example, victim@example.com",
  "attacker@evil.example, <victim@example.com>",
  "attacker@evil.example;victim@example.com",
  "list:attacker@evil.example;",
  "list: attacker@evil.example, victim@example.com;",
  "<attacker@evil.example> <victim@example.com>",
  "<attacker@evil.example>, Victim <victim@example.com>",
  "Victim <victim@example.com>, attacker@evil.example",
  "attacker@evil.example <victim@example.com>",
  "Name \"quoted <attacker@evil.example> <victim@example.com>",
  "\"unterminated <victim@example.com>",
  "\"a\" \"b\" <victim@example.com>",
  "victim@example.com\r\nBcc: attacker@evil.example",
  "victim@example.com\nBcc: attacker@evil.example",
  "victim@example.com>\r\nRCPT TO:<attacker@evil.example",
  "victim@example.com (attacker@evil.example)",
  "\"victim, attacker\"@example.com",
  "victim@example.com@evil.example",
  "victim@",
  "@example.com",
  "victim",
  "victim @example.com",
  ".victim@example.com",
  "victim..x@example.com",
  "victim@example..com",
  "victim@-example.com",
  "jöhn@example.com",
  "john@exämple.com",
  "<>",
  "",
  "   ",
}

private def email_with(**fields) : Amber::Mailer::Email
  Amber::Mailer::Email.new(**{to: ["alice@example.com"], from: "app@example.com", subject: "Hello", text_body: "Body"}.merge(fields))
end

private def header_value(mime : String, name : String) : String?
  list_of_lines = mime.split("\r\n\r\n", 2).first.split("\r\n")
  start = list_of_lines.index(&.starts_with?("#{name}: "))
  return nil unless start
  value = list_of_lines[start].lchop("#{name}: ")
  list_of_lines[(start + 1)..].each do |line|
    break unless line.starts_with?(' ')
    value += line
  end
  value
end

describe Amber::Mailer::Mailbox do
  describe ".parse" do
    context "at the boundary: RFC 5321 sections 4.1.2 and 4.5.3.1 mailbox octets" do
      it "preserves special atoms and a 64-byte local part in a 254-byte mailbox" do
        label = "x" * 63
        longest = "#{"a" * 64}@#{label}.#{label}.#{"b" * 61}"
        longest.bytesize.should eq(254)
        {"a@b", "!#$%&'*+-/=?^_`{|}~09AZaz@example.com", "!@example.com", "~@example.com", "a.b@example.com", "a@#{label}.b", longest}.each do |address|
          Amber::Mailer::Mailbox.parse(address, "To").address.should eq(address)
        end
      end
    end

    context "just past the boundary: address syntax, local part, label and total size" do
      it "refuses each malformed component with the syntax message" do
        {"@b", "a@", "\"@example.com", "a\u007f@b", "a@-b.c", "a@b..c"}.each do |address|
          expect_raises(Amber::Mailer::InvalidEmailError, "To is not one address of the form name@domain") do
            Amber::Mailer::Mailbox.parse(address, "To")
          end
        end
      end

      it "refuses a 255-byte address with the address size message" do
        label = "x" * 63
        too_long = "#{"a" * 64}@#{label}.#{label}.#{"b" * 62}"
        too_long.bytesize.should eq(255)
        expect_raises(Amber::Mailer::InvalidEmailError, "To is 255 bytes; an address is at most 254 bytes (RFC 5321 section 4.5.3.1.3)") do
          Amber::Mailer::Mailbox.parse(too_long, "To")
        end
      end

      it "refuses a 65-byte local part with the local part message" do
        expect_raises(Amber::Mailer::InvalidEmailError, "To has a 65-byte local part; a local part is at most 64 bytes (RFC 5321 section 4.5.3.1.1)") do
          Amber::Mailer::Mailbox.parse("#{"a" * 65}@b", "To")
        end
      end

      it "refuses a 64-byte domain label with the label message" do
        expect_raises(Amber::Mailer::InvalidEmailError, "To has a 64-byte domain label; a label is at most 63 bytes (RFC 1035 section 2.3.4)") do
          Amber::Mailer::Mailbox.parse("a@#{"x" * 64}.b", "To")
        end
      end

      it "names the size before the syntax when an address is both too long and malformed" do
        expect_raises(Amber::Mailer::InvalidEmailError, "To has a 65-byte local part; a local part is at most 64 bytes (RFC 5321 section 4.5.3.1.1)") do
          Amber::Mailer::Mailbox.parse("#{"a" * 64}\u007f@b", "To")
        end
      end
    end

    it "reads an address alone" do
      mailbox = Amber::Mailer::Mailbox.parse("alice@example.com", "An address")

      mailbox.address.should eq("alice@example.com")
      mailbox.display_name.should be_nil
      mailbox.to_header.should eq("alice@example.com")
    end

    it "reads an address in angle brackets" do
      Amber::Mailer::Mailbox.parse(" <alice@example.com> ", "An address").to_header.should eq("alice@example.com")
    end

    it "reads a display name and an address" do
      mailbox = Amber::Mailer::Mailbox.parse("Alice Smith <alice.smith+tag@mail.example.com>", "An address")

      mailbox.display_name.should eq("Alice Smith")
      mailbox.address.should eq("alice.smith+tag@mail.example.com")
      mailbox.to_header.should eq("Alice Smith <alice.smith+tag@mail.example.com>")
      mailbox.to_envelope.should eq("alice.smith+tag@mail.example.com")
    end

    it "reads a quoted display name and writes it back quoted" do
      mailbox = Amber::Mailer::Mailbox.parse(%("Smith, Alice \\"Al\\"" <alice@example.com>), "An address")

      mailbox.display_name.should eq(%(Smith, Alice "Al"))
      mailbox.to_header.should eq(%("Smith, Alice \\"Al\\"" <alice@example.com>))
    end

    it "writes a display name outside ASCII as encoded words" do
      mailbox = Amber::Mailer::Mailbox.parse("René <rene@example.com>", "An address")

      mailbox.to_header.should eq("=?UTF-8?B?#{Base64.strict_encode("René")}?= <rene@example.com>")
    end

    it "reads an address literal as the domain" do
      Amber::Mailer::Mailbox.parse("postmaster@[192.0.2.1]", "An address").address.should eq("postmaster@[192.0.2.1]")
    end

    LIST_OF_STRINGS_THAT_ARE_NOT_ONE_MAILBOX.each do |value|
      it "refuses #{value.inspect}" do
        expect_raises(Amber::Mailer::InvalidEmailError, "An address") do
          Amber::Mailer::Mailbox.parse(value, "An address")
        end
      end
    end

    it "refuses an address longer than the limits of RFC 5321 with the limit it passed" do
      expect_raises(Amber::Mailer::InvalidEmailError, "An address has a 65-byte local part; a local part is at most 64 bytes (RFC 5321 section 4.5.3.1.1)") do
        Amber::Mailer::Mailbox.parse("#{"a" * 65}@example.com", "An address")
      end
      expect_raises(Amber::Mailer::InvalidEmailError, "An address is 256 bytes; an address is at most 254 bytes (RFC 5321 section 4.5.3.1.3)") do
        Amber::Mailer::Mailbox.parse("a@#{"b" * 250}.com", "An address")
      end
    end
  end
end

describe "Amber::Mailer::Email address fields" do
  LIST_OF_STRINGS_THAT_ARE_NOT_ONE_MAILBOX.each do |value|
    it "refuses #{value.inspect} as the From address" do
      expect_raises(Amber::Mailer::InvalidEmailError, "The From address") { email_with(from: value).to_mime }
    end

    it "refuses #{value.inspect} as a To address" do
      expect_raises(Amber::Mailer::InvalidEmailError, "A To address") { email_with(to: [value]).to_mime }
    end

    it "refuses #{value.inspect} as a Cc address" do
      expect_raises(Amber::Mailer::InvalidEmailError, "A Cc address") { email_with(cc: [value]).to_mime }
    end

    it "refuses #{value.inspect} as a Bcc address" do
      expect_raises(Amber::Mailer::InvalidEmailError, "A Bcc address") { email_with(bcc: [value]).validate! }
    end

    it "refuses #{value.inspect} as the Reply-To address" do
      expect_raises(Amber::Mailer::InvalidEmailError, "The Reply-To address") { email_with(reply_to: value).to_mime }
    end
  end

  it "accepts several recipients as several entries" do
    email = email_with(
      to: ["alice@example.com", "Bob Jones <bob@example.com>"],
      cc: [%("Smith, Carol" <carol@example.com>)],
      bcc: ["dave@example.com"],
      reply_to: "Support Desk <support@example.com>",
      from: "The App <app@example.com>",
    )

    mime = email.to_mime

    header_value(mime, "From").should eq("The App <app@example.com>")
    header_value(mime, "To").should eq("alice@example.com, Bob Jones <bob@example.com>")
    header_value(mime, "Cc").should eq(%("Smith, Carol" <carol@example.com>))
    header_value(mime, "Reply-To").should eq("Support Desk <support@example.com>")
    header_value(mime, "Bcc").should be_nil
  end

  it "builds the envelope from the same mailboxes as the headers" do
    email = email_with(
      to: ["alice@example.com", "Bob Jones <bob@example.com>"],
      cc: [%("Smith, Carol" <carol@example.com>)],
      bcc: ["<dave@example.com>"],
      from: "The App <app@example.com>",
    )

    envelope = email.envelope

    envelope.sender.should eq("app@example.com")
    envelope.list_of_recipients.should eq(["alice@example.com", "bob@example.com", "carol@example.com", "dave@example.com"])
    header_addresses = (email.list_of_to_mailboxes + email.list_of_cc_mailboxes).map(&.address)
    envelope.list_of_recipients.first(3).should eq(header_addresses)
  end

  it "refuses an email with no recipients" do
    expect_raises(Amber::Mailer::InvalidEmailError, "no recipients") { email_with(to: [] of String).validate! }
  end

  it "folds a long list of recipients between mailboxes" do
    list_of_recipients = (1..40).map { |number| "Recipient Number #{number} <recipient#{number}@example.com>" }

    mime = email_with(to: list_of_recipients).to_mime

    mime.split("\r\n\r\n", 2).first.split("\r\n").each { |line| line.size.should be <= 78 }
    header_value(mime, "To").should eq(list_of_recipients.join(", "))
  end
end

# Each address field of an email with the words its refusals start with.
private ADDRESS_FIELDS = {
  "From"     => "The From address",
  "To"       => "A To address",
  "Cc"       => "A Cc address",
  "Bcc"      => "A Bcc address",
  "Reply-To" => "The Reply-To address",
}

# An email whose *field* is *address* and whose other addresses are valid.
private def email_with_address(field : String, address : String) : Amber::Mailer::Email
  case field
  when "From"     then email_with(from: address)
  when "To"       then email_with(to: [address])
  when "Cc"       then email_with(cc: [address])
  when "Bcc"      then email_with(bcc: [address])
  when "Reply-To" then email_with(reply_to: address)
  else                 raise ArgumentError.new("no address field named #{field}")
  end
end

private def header_names(mime : String) : Array(String)
  mime.split("\r\n\r\n", 2).first.split("\r\n").reject(&.starts_with?(' ')).map(&.split(':', 2).first)
end

# Expects *email* to be refused with *message* by the check itself, by the
# memory adapter, which then stores nothing, and by the SMTP adapter, which
# then opens no connection: the first one the listener accepts is the
# example's own.
private def expect_refusal_before_delivery(email : Amber::Mailer::Email, message : String) : Nil
  error = expect_raises(Amber::Mailer::InvalidEmailError) { email.validate! }
  error.message.should eq message
  refusal = Amber::Mailer::DeliveryResult.new(is_successful: false, error: "Email was not sent: #{message}")

  Amber::Mailer::MemoryAdapter.clear
  Amber::Mailer::MemoryAdapter.new.deliver(email).should eq refusal
  Amber::Mailer::MemoryAdapter.count.should eq 0

  TCPServer.open("127.0.0.1", 0) do |listener|
    port = listener.local_address.port
    Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: port, use_tls: false, read_timeout: 1.second).deliver(email).should eq refusal
    TCPSocket.open("127.0.0.1", port) do |own_client|
      first_connection = listener.accept
      begin
        first_connection.remote_address.port.should eq own_client.local_address.port
      ensure
        first_connection.close
      end
    end
  end
end

describe "The size of an address in every field (RFC 5321 section 4.5.3.1)" do
  label = "d" * 63
  {
    {"a 64-byte local part", "#{"a" * 64}@#{label}.#{label}.#{"d" * 61}"},
    {"a 252-byte domain", "a@#{label}.#{label}.#{label}.#{"d" * 60}"},
  }.each do |description, longest_address|
    ADDRESS_FIELDS.each do |field, described_as|
      context "at the boundary: a 254-byte #{field} address with #{description}" do
        it "is written whole into its header, its envelope place, or both" do
          longest_address.bytesize.should eq 254
          email = email_with_address(field, longest_address)
          mime = email.to_mime

          header_value(mime, field).should eq(field == "Bcc" ? nil : longest_address)
          email.envelope.sender.should eq(field == "From" ? longest_address : "app@example.com")
          email.envelope.list_of_recipients.should eq(
            case field
            when "To"        then [longest_address]
            when "Cc", "Bcc" then ["alice@example.com", longest_address]
            else                  ["alice@example.com"]
            end)
          mime.should_not contain(longest_address) if field == "Bcc"
        end
      end

      context "just past the boundary: a #{field} address with #{description} and one byte more, 255 bytes" do
        it "is refused by name before delivery" do
          expect_refusal_before_delivery(email_with_address(field, "#{longest_address}d"),
            "#{described_as} is 255 bytes; an address is at most 254 bytes (RFC 5321 section 4.5.3.1.3)")
        end
      end
    end
  end

  ADDRESS_FIELDS.each do |field, described_as|
    context "just past the boundary: a #{field} address with one part missing" do
      it "is refused by name before delivery" do
        {
          "@example.com"     => "#{described_as} is not one address of the form name@domain",
          "alice@"           => "#{described_as} is not one address of the form name@domain",
          "aliceexample.com" => "#{described_as} is not one address of the form name@domain",
          ""                 => "#{described_as} holds no address",
        }.each do |address, message|
          expect_refusal_before_delivery(email_with_address(field, address), message)
        end
      end
    end
  end
end

describe "Line breaks and NUL in every address field (RFC 5322 section 2.2)" do
  ADDRESS_FIELDS.each do |field, described_as|
    it "refuses a #{field} address with CR, LF or NUL inside or after it, before delivery" do
      {'\r', '\n', '\0'}.each do |character|
        {"vic#{character}tim@example.com", "victim@example.com#{character}", "victim@example.com#{character}Bcc: other@example.com"}.each do |address|
          expect_refusal_before_delivery(email_with_address(field, address), "#{described_as} holds a line break or a NUL character")
        end
      end
    end

    it "accepts one valid mailbox in the #{field} field, in that field's header alone" do
      email = email_with_address(field, "victim@example.com")
      header_value(email.to_mime, field).should eq(field == "Bcc" ? nil : "victim@example.com")

      list_of_names = ["MIME-Version", "Date", "Message-ID", "From", "To", "Subject"]
      list_of_names << field if field == "Cc" || field == "Reply-To"
      header_names(email.to_mime).should eq(list_of_names + ["Content-Type", "Content-Transfer-Encoding"])
    end
  end

  it "names a missing From address and missing recipients, and allows Cc, Bcc and Reply-To to be absent" do
    expect_refusal_before_delivery(Amber::Mailer::Email.new(to: ["alice@example.com"], text_body: "Body"), "The From address holds no address")
    expect_refusal_before_delivery(Amber::Mailer::Email.new(from: "app@example.com", text_body: "Body"), "The email has no recipients")

    email = Amber::Mailer::Email.new(to: ["alice@example.com"], from: "app@example.com", text_body: "Body")
    email.envelope.should eq Amber::Mailer::Envelope.new("app@example.com", ["alice@example.com"])
    header_names(email.to_mime).should eq ["MIME-Version", "Date", "Message-ID", "From", "To", "Subject", "Content-Type", "Content-Transfer-Encoding"]
  end
end
