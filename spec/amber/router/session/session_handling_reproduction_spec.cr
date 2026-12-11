require "../../../spec_helper"
include SessionHelper

# Reproductions for session handling: each example fails on the commit
# before this change and passes after it. They use only methods that
# existed before, so they compile on both.
private SECRET  = "l" * 64
private MAX_AGE = 3_600

# Runs the block with *store* as `session.store`, a one-hour
# `session.max_age_seconds` and the given `expires`, then restores the
# previous session settings.
private def with_sessions_in(store : String, expires : Int32 = 1_209_600, adapter : String = "memory", &)
  previous_session_config = Amber.settings.session_config
  previous_secret = Amber.settings.secret_key_base
  Amber.settings.secret_key_base = SECRET
  Amber.settings.session = {
    "key"             => "spec.session",
    "store"           => store,
    "expires"         => expires,
    "adapter"         => adapter,
    "max_age_seconds" => MAX_AGE,
  }
  yield
ensure
  Amber.settings.session = previous_session_config if previous_session_config
  Amber.settings.secret_key_base = previous_secret if previous_secret
end

# Sends one request carrying *headers* through the Session pipe, with
# *action* as the controller, and returns its context.
private def serve(headers : HTTP::Headers = HTTP::Headers.new, &action : HTTP::Server::Context -> Nil) : HTTP::Server::Context
  context = create_context(HTTP::Request.new("GET", "/", headers))
  serve_through_session_and_flash(context, &action)
  context
end

private def cookie_header(name : String, value : String) : HTTP::Headers
  HTTP::Headers{"Cookie" => "#{name}=#{value}"}
end

# A session cookie value as Amber writes it for the cookie *name*.
private def bound_signed_session(name : String, session : Hash(String, String)) : String
  Amber::Support::MessageVerifier.new(SECRET).generate(session.to_json, purpose: name)
end

private def jar_holding(name : String, value : String) : Amber::Router::Cookies::Store
  jar = Amber::Router::Cookies::Store.new(nil, SECRET)
  jar.update({name => HTTP::Cookie.new(name, value)})
  jar
end

# Records every `expire` call, so a spec can see the time to live a session
# is given on the server.
class ReproductionExpiryRecordingAdapter < Amber::Adapters::MemorySessionAdapter
  getter list_of_expiries = [] of Int32

  def expire(session_id : String, seconds : Int32) : Nil
    @list_of_expiries << seconds
    super
  end
end

# Runs the block with *previous_secrets* and *secret_key_base* in
# `Amber.settings`, then restores both.
private def with_secrets(previous_secrets : Array(String), secret_key_base : String = "k" * 64, &)
  earlier_previous_secrets = Amber.settings.previous_secrets
  earlier_secret = Amber.settings.secret_key_base
  Amber.settings.previous_secrets = previous_secrets
  Amber.settings.secret_key_base = secret_key_base
  yield
ensure
  Amber.settings.previous_secrets = earlier_previous_secrets if earlier_previous_secrets
  Amber.settings.secret_key_base = earlier_secret if earlier_secret
end

private def jar_headers(jar : Amber::Router::Cookies::Store) : HTTP::Headers
  headers = HTTP::Headers.new
  jar.write(headers)
  headers
end

describe "session handling reproductions" do
  ["signed_cookie", "encrypted_cookie"].each do |store|
    it "refuses a copy of the sign-in cookie after sign-out (#{store})" do
      with_sessions_in(store) do
        signed_in = serve do |context|
          context.regenerate_session!
          context.session["user_id"] = "42"
        end
        copied_cookie = browser_headers_after(signed_in.response.headers)

        serve(copied_cookie, &.session.destroy)
        replayed = serve(copied_cookie) { }

        replayed.session["user_id"]?.should be_nil
      end
    end
  end

  it "refuses a value signed under another cookie name as the session" do
    with_sessions_in("signed_cookie") do
      jar = Amber::Router::Cookies::Store.new(nil, SECRET)
      jar.signed.set("pref", %({"user_id":"1","id":"x"}))
      headers = HTTP::Headers.new
      jar.write(headers)
      pref_value = headers.get("Set-Cookie").first.partition(';').first.partition('=').last

      replayed = serve(cookie_header("spec.session", pref_value)) { }

      replayed.session["user_id"]?.should be_nil
    end
  end

  it "refuses a cookie session issued longer ago than session.max_age_seconds" do
    with_sessions_in("signed_cookie") do
      jar = Amber::Router::Cookies::Store.new(nil, SECRET)
      issued_at = (Time.utc.to_unix - MAX_AGE - 60).to_s
      jar.signed.set("spec.session", {"user_id" => "42", "id" => "old", "_issued_at" => issued_at}.to_json)

      replayed = serve(browser_headers_after(jar_headers(jar))) { }

      replayed.session["user_id"]?.should be_nil
    end
  end

  it "gives an adapter session a time to live on the server when session.expires is 0" do
    recording_adapter = ReproductionExpiryRecordingAdapter.new
    Amber::Adapters::AdapterFactory.register_session_adapter("expiry_recording") { recording_adapter.as(Amber::Adapters::SessionAdapter) }
    with_sessions_in("adapter", expires: 0, adapter: "expiry_recording") do
      serve { |context| context.session["user_id"] = "42" }

      recording_adapter.list_of_expiries.should_not be_empty
      recording_adapter.list_of_expiries.max.should be_close(MAX_AGE, 1)
    end
  end

  it "refuses a short previous secret when the server starts" do
    with_secrets(["abc"]) do
      expect_raises(Amber::Exceptions::ConfigurationError, "previous_secrets[0] must be at least 32 bytes, got 3") do
        Amber::Server.instance.check_listener_settings!
      end
    end
  end

  it "refuses a short encryption key passed to FileEncryptor, naming it as passed" do
    path = File.tempname("amber-short-key", ".enc")
    begin
      expect_raises(Amber::Exceptions::ConfigurationError, "the encryption key passed to FileEncryptor must hold an encryption key of at least 32 bytes, got 1") do
        Amber::Support::FileEncryptor.write(path, "db_password: hunter2", "k")
      end
      File.exists?(path).should be_false
    ensure
      File.delete?(path)
    end
  end

  it "refuses a negative session.expires" do
    config = Amber::Configuration::SessionConfig.new
    config.expires = -1

    expect_raises(Amber::Exceptions::ConfigurationError, "session.expires must be between 0 and 34560000 seconds, got -1") do
      config.validate!
    end
  end

  it "counts server.secret_key_base in bytes" do
    config = Amber::Configuration::ServerConfig.new
    config.secret_key_base = "é" * 16

    config.validate!
  end
end
