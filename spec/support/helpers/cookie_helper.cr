module CookieHelper
  # The headers a browser sends next, carrying the cookies this response set.
  def browser_headers_after(response_headers : HTTP::Headers) : HTTP::Headers
    list_of_set_cookies = response_headers.get?("Set-Cookie") || [] of String
    HTTP::Headers{"Cookie" => list_of_set_cookies.map(&.partition(';').first).join("; ")}
  end

  def new_cookie_store(headers = HTTP::Headers.new)
    cookies = Amber::Router::Cookies::Store.new
    cookies.update(Amber::Router::Cookies::Store.from_headers(headers))
    cookies
  end

  def cookie_header(cookies)
    http_headers = HTTP::Headers.new
    cookies.write(http_headers)
    http_headers["Set-Cookie"]
  end

  # The cookie store of *kind*: `plain` is *jar* itself; `signed`,
  # `encrypted` and `permanent` are its wrappers.
  def cookie_store_of_kind(jar : Amber::Router::Cookies::Store, kind : String) : Amber::Router::Cookies::Store | Amber::Router::Cookies::AbstractStore
    case kind
    when "plain"     then jar
    when "signed"    then jar.signed
    when "encrypted" then jar.encrypted.as(Amber::Router::Cookies::EncryptedStore) # a spec's own Store may override it
    when "permanent" then jar.permanent
    else                  raise ArgumentError.new("No cookie store of kind #{kind.inspect}")
    end
  end

  # The `Set-Cookie` fields *jar* sends now.
  def set_cookie_fields_of(jar : Amber::Router::Cookies::Store) : Array(String)
    headers = HTTP::Headers.new
    jar.write(headers)
    headers.get?("Set-Cookie") || [] of String
  end

  # The attributes of a `Set-Cookie` *field* in order, without the
  # `expires` date that the permanent store adds.
  def set_cookie_attributes(field : String) : Array(String)
    field.split("; ").skip(1).reject(&.starts_with?("expires="))
  end
end
