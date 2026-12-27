# Plain and permanent cookies

Write and read a value through the same store. A permanent cookie expires
400 days after the write.

```crystal
cookies.permanent["label"] = "café + tea"
cookies.permanent["label"] # => "café + tea"
cookies["filter"] = "x;y"
cookies.plain_value("filter") # => "x;y"
```

Both stores use URI form encoding so the value fits the cookie-octet
alphabet in RFC 6265 section 4.1.1. The wire value for the label above is
`caf%C3%A9+%2B+tea`. A space becomes `+`, a plus becomes `%2B` and a
percent sign becomes `%25`. The name and encoded value together may use
4096 bytes. A longer write raises `Amber::Exceptions::CookieOverflow` and
leaves any earlier write intact.

`cookies.plain_value`, `cookies.delete` and `cookies.deleted?` take the name
given to `cookies.set`, checking its URI-encoded wire name first and falling
back to the name as sent on the wire
(`spec/amber/router/cookies/store_encoded_names_spec.cr:313`,
`spec/amber/router/cookies/store_encoded_names_spec.cr:331`,
`spec/amber/router/cookies/store_encoded_names_spec.cr:342`,
`spec/amber/router/cookies/store_encoded_names_spec.cr:350`).
`cookies.permanent` (like `cookies.signed` and `cookies.encrypted`) uses the
cookie's own wire name for `set`, `get`, `[]`, `delete` and `deleted?`
(`spec/amber/router/cookies/store_encoded_names_spec.cr:449`,
`spec/amber/router/cookies/store_encoded_names_spec.cr:653`).
`plain_value` and permanent reads decode once, and missing cookies return
`nil`. Both `cookies["label"]` and `cookies.get("label")` take the literal
wire name and preserve the original wire bytes, including plus signs in signed
or encrypted values
(`spec/amber/router/cookies/store_encoded_names_spec.cr:331`). When upgrading,
reissue older raw permanent values containing literal plus signs or percent
escapes if the distinction matters to your app.
