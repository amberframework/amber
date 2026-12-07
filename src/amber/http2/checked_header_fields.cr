require "http/headers"

# What an HTTP/2 request adds to stdlib's headers: a way to add a field
# whose bytes the HTTP/2 core already checked, so building a request does
# not check each field a second time.
struct HTTP::Headers
  # :nodoc:
  # Adds *value* under *name* as `#add` does, without `#add`'s checks of
  # the name and value bytes, and finding the key once instead of twice.
  # Only for a regular field (never a pseudo-header such as `:path`) the
  # caller knows keeps every rule `#add` checks: `Amber::HTTP2::Stream`
  # calls it for regular fields the core marked
  # `Mica::HPACK::Header#fits_http1_field_syntax?`. A name that starts with
  # a colon goes to `#add`, which refuses it.
  def add_field_checked_by_http2_core(name : String, value : String) : self
    return add(name, value) if name.starts_with?(':')
    key = Key.new(name)
    earlier = @hash.put(key, value) { nil }
    # A repeated field: keep every value, in order, as `#add` does.
    if earlier
      list_of_values = earlier.is_a?(Array(String)) ? earlier : [earlier]
      list_of_values << value
      @hash[key] = list_of_values
    end
    self
  end
end
