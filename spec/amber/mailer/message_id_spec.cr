require "../../spec_helper"

# RFC 5322 section 3.6.4 msg-id checks for a supplied Message-ID (#1965).
describe Amber::Mailer::HeaderField do
  describe ".require_message_id" do
    it "returns a valid msg-id unchanged" do
      Amber::Mailer::HeaderField.require_message_id("Message-ID", "<one@example.com>").should eq("<one@example.com>")
    end

    context "at the boundary: <a@b> and the 986-character ID under a 10-character name" do
      it "returns each" do
        Amber::Mailer::HeaderField.require_message_id("Message-ID", "<a@b>").should eq("<a@b>")
        longest = "<#{"a" * 982}@b>"
        Amber::Mailer::HeaderField.require_message_id("message-id", longest).should eq(longest)
      end
    end

    context "just past the boundary: 987 characters, or no brackets or @" do
      it "raises InvalidEmailError with the exact message" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          Amber::Mailer::HeaderField.require_message_id("Message-ID", "<#{"a" * 983}@b>")
        end
        error.message.should eq("Message-ID exceeds the 986 characters that fit on one 998-character header line")
        {"a@b", "<ab>", "", String.new(Bytes[0x3C, 0x61, 0xFF, 0x40, 0x62, 0x3E])}.each do |message_id|
          error = expect_raises(Amber::Mailer::InvalidEmailError) do
            Amber::Mailer::HeaderField.require_message_id("Message-ID", message_id)
          end
          error.message.should eq("Message-ID #{message_id.inspect} is not one <id-left@id-right> msg-id (RFC 5322 section 3.6.4)")
        end
      end
    end
  end
end
