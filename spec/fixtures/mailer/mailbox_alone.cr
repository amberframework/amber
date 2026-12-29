# Parses addresses with nothing of Amber but the mailbox file, so the file has
# to require everything that parsing needs.
require "../../../src/amber/mailer/mailbox"

puts Amber::Mailer::Mailbox.parse("Ada <ada@example.com>", "To").to_header
puts Amber::Mailer::Mailbox.parse("\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} <ada@example.com>", "To").display_name
begin
  Amber::Mailer::Mailbox.parse("a\u{202E}b <ada@example.com>", "To")
rescue error : Amber::Mailer::InvalidEmailError
  puts error.message
end
