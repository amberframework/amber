# 0069. A supplied Message-ID that is not one msg-id is refused

Date: 2026-12-16. Pull request: #2240. Issue: #1965.

## What was chosen
A Message-ID an application supplies in `Email#headers` must be one RFC 5322 section 3.6.4 `msg-id`, written as `<id-left@id-right>`: id-left a dot-atom-text, id-right a dot-atom-text or a `[...]` no-fold-literal, with no comments or folding whitespace around it, and `Message-ID: <value>` at most 998 characters, so the value is at most 986. Any other nonblank value is refused before delivery with `InvalidEmailError`: `Message-ID "<value>" is not one <id-left@id-right> msg-id (RFC 5322 section 3.6.4)`, or, for a valid ID that is too long, `Message-ID exceeds the 986 characters that fit on one 998-character header line`. The check is `Amber::Mailer::HeaderField.require_message_id(name : String, value : String) : String`, called from `MimeBuilder.write_headers`, so `Email#validate!`, `Email#delivery_refusal` and `Email#to_mime` all refuse the same values.

Behavior change in this beta: a supplied Message-ID such as `abc` or `<abc>` was written as given and is now refused.

## Why
The mailer already refuses, rather than repairs, every other header it is given that it cannot write correctly: a second or blank Message-ID, a control character in a value, an invalid or builder-owned header name, an address line over 998 characters. A Message-ID is how replies and threads find their message (`In-Reply-To`, `References`), so replacing a malformed one with a generated ID would send mail whose ID the application does not know, and the application would thread later replies against an ID that was never sent. Refusing names the problem where it was made. A msg-id has no space to fold at, and a value too long for one line would otherwise be written as RFC 2047 encoded words, which `msg-id` does not allow.

## Evidence
- `spec/amber/mailer/header_field_spec.cr` ".require_message_id" and ".check_headers": `<a@b>`, a no-fold-literal, every atext character and a 986-character ID are written unchanged (the line is 998 characters); a 987-character ID and seventeen malformed shapes are refused with the exact messages. Each refusal example fails on the parent commit, which wrote any nonblank value.
- RFC 5322 sections 3.6.4 (`msg-id`), 3.2.3 (`atext`, `dot-atom-text`), 3.4.1 (`dtext`) and 2.1.1 (998-character lines).

## Rejected
- Replacing a malformed Message-ID with a generated one: the application would not know the ID its message was sent under, and the mailer refuses every other bad header instead.
- Accepting the RFC's optional comments and folding whitespace (`CFWS`) around the brackets, and the obsolete forms (`obs-id-left`, `obs-id-right`): RFC 5322 section 3.6.4 says they must not be generated, and an application has no need to send them.
- Folding or encoding a long ID: `msg-id` allows neither.

## What would change it
A mail system an Amber application must interoperate with that requires a Message-ID outside this syntax, named with the value it requires; or a decision to generate IDs for applications that pass malformed ones, recorded with how the application learns the ID that was sent.
