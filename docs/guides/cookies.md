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

`plain_value` takes the name as sent on the wire. It and permanent reads
decode once. Missing cookies return `nil`. Both `cookies["label"]` and
`cookies.get("label")` preserve the original wire bytes, including plus
signs in signed or encrypted values. When upgrading, reissue
older raw permanent values containing literal plus signs or percent escapes
if the distinction matters to your app.
