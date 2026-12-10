require "http/headers"

# Field names are tokens compared case-insensitively (RFC 9110 section 5.1),
# and `_` and `-` are different token characters. Crystal's `HTTP::Headers`
# folds `_` into `-` when it compares names, so `X_Forwarded_For` and
# `X-Forwarded-For`, or `Content_Length` and `Content-Length`, would be read
# as one field. This keeps each name its own field: only ASCII letter case
# is folded.
#
# The comparison is in `HTTP::Headers::Key`, whose `#hash` and `#==` both
# call `normalize_byte`, so this one method decides both. It applies to every
# `HTTP::Headers` in the program: request headers the server parses,
# response headers, and the clients' headers.
struct HTTP::Headers
  # :nodoc:
  struct Key
    {% unless @type.methods.any? { |method| method.name == "normalize_byte" } %}
      {% raise "Amber's header-name comparison (src/amber/extensions/http_header_names.cr) replaces HTTP::Headers::Key#normalize_byte, which Crystal #{Crystal::VERSION} no longer has" %}
    {% end %}

    # The byte *byte* compares as: an ASCII uppercase letter as its
    # lowercase letter, every other byte (`_` and `-` included) as itself.
    # collar: none, private to HTTP::Headers::Key, called by its #hash and #==; driven through HTTP::Headers by http_header_names_spec.cr
    private def normalize_byte(byte)
      char = byte.unsafe_chr
      return byte + 32 if char.ascii_uppercase?
      byte
    end
  end
end
