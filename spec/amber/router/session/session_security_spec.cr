require "../../../spec_helper"

# Mock encrypted store for security testing
class SecurityMockEncryptedStore
  def initialize
    @data = Hash(String, String).new
  end

  def [](key)
    @data[key]?
  end

  def set(key : String, value : String, **options)
    @data[key] = value
  end
end

# Mock cookies store for security testing
class SecurityMockCookiesStore < Amber::Router::Cookies::Store
  getter mock_encrypted

  def initialize
    super(host: "localhost", secret: "test_secret_for_session_security_specs")
    @mock_encrypted = SecurityMockEncryptedStore.new
  end

  def encrypted
    @mock_encrypted
  end
end

describe "Session Security Improvements" do
  describe "Session Fixation Prevention" do
    it "regenerates session ID and migrates data" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      # Set some session data
      store["user_id"] = "123"
      store["username"] = "testuser"

      old_session_id = store.session_id

      # Regenerate the session ID
      new_session_id = store.regenerate_id

      # Session ID should be different
      new_session_id.should_not eq(old_session_id)
      store.session_id.should eq(new_session_id)

      # Data should be migrated to the new session
      store["user_id"].should eq("123")
      store["username"].should eq("testuser")
    end

    it "destroys the old session after regeneration" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store["key"] = "value"
      old_session_id = store.session_id

      store.regenerate_id

      # Old session should be destroyed in the adapter
      adapter.get(old_session_id, "key").should be_nil
      adapter.empty?(old_session_id).should be_true
    end

    it "marks the session as changed after regeneration" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store.changed?.should be_false

      store.regenerate_id

      store.changed?.should be_true
    end

    it "generates a new UUID format session ID" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      new_session_id = store.regenerate_id

      new_session_id.should start_with("test.session:")
      # The UUID part should be 36 characters (8-4-4-4-12)
      uuid_part = new_session_id.sub("test.session:", "")
      uuid_part.size.should eq(36)
    end

    it "handles regeneration with empty session" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      old_session_id = store.session_id
      new_session_id = store.regenerate_id

      new_session_id.should_not eq(old_session_id)
      store.empty?.should be_true
    end
  end

  describe "AdapterSessionStore#changed? tracks actual changes" do
    it "returns false when no modifications are made" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store.changed?.should be_false
    end

    it "returns true after setting a value" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store["key"] = "value"
      store.changed?.should be_true
    end

    it "returns true after deleting a key that exists" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store["key"] = "value"
      store.delete("key")
      store.changed?.should be_true
    end

    it "does not report changed after deleting a key that does not exist" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      # changed? is false because the key did not exist so nothing happened
      store.delete("nonexistent")
      store.changed?.should be_false
    end

    it "returns true after destroying session" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store.destroy
      store.changed?.should be_true
    end

    it "returns true after bulk update" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store.update({"k" => "v"})
      store.changed?.should be_true
    end

    it "returns true after regenerate_id" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store.regenerate_id
      store.changed?.should be_true
    end
  end

  describe "Sliding Expiration" do
    it "touch method resets TTL on the session" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 3600)

      store["key"] = "value"

      # Touch should not raise and should reset TTL
      store.touch
      store["key"].should eq("value")
    end

    it "touch does nothing when expires is 0" do
      adapter = Amber::Adapters::MemorySessionAdapter.new
      cookies = SecurityMockCookiesStore.new
      store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "test.session", 0)

      store["key"] = "value"

      # Should not raise
      store.touch
      store["key"].should eq("value")
    end
  end
end

private SESSION_SECRET = "agentc-placeholder:spec-session-key"

# A jar holding the cookies of a request with the *cookie* header.
private def jar_of_request(cookie : String? = nil) : Amber::Router::Cookies::Store
  headers = HTTP::Headers.new
  headers["Cookie"] = cookie if cookie
  Amber::Router::Cookies::Store.build(HTTP::Request.new("GET", "/", headers), SESSION_SECRET)
end

private def expect_random_uuid(text : String) : Nil
  uuid = UUID.new(text)
  uuid.to_s.should eq text
  uuid.version.should eq UUID::Version::V4
  uuid.variant.should eq UUID::Variant::RFC4122
end

# RFC 9562 section 5.4: version 4 is random, with 122 random bits.
describe "a session identifier" do
  it "is a version 4 UUID after the key in the adapter store, new for each visitor and each regeneration" do
    adapter = Amber::Adapters::MemorySessionAdapter.new
    first = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_of_request, "spec.session", 0, max_age_seconds: 3600)
    second = Amber::Router::Session::AdapterSessionStore.new(adapter, jar_of_request, "spec.session", 0, max_age_seconds: 3600)
    first.id_from_request.should be_nil
    list_of_session_ids = [first.session_id, second.session_id, first.regenerate_id]

    first.session_id.should eq list_of_session_ids.last
    list_of_session_ids.uniq.size.should eq 3
    list_of_session_ids.each do |session_id|
      session_id.should start_with "spec.session:"
      expect_random_uuid(session_id.lchop("spec.session:"))
    end
  end

  it "travels after the issue time in the adapter store's cookie" do
    issued_at = Time.utc - 60.seconds
    jar = jar_of_request
    store = Amber::Router::Session::AdapterSessionStore.new(Amber::Adapters::MemorySessionAdapter.new, jar, "spec.session", 0, max_age_seconds: 3600, now: issued_at)
    store.set_session
    cookie_store_of_kind(jar, "encrypted").get("spec.session").should eq "#{issued_at.to_unix}|#{store.session_id}"

    earliest = Time.utc.to_unix
    store.regenerate_id
    latest = Time.utc.to_unix
    store.set_session
    cookie_store_of_kind(jar, "encrypted").get("spec.session").should eq "#{store.issued_at}|#{store.session_id}"
    (earliest..latest).should contain store.issued_at
  end

  %w[signed encrypted].each do |kind|
    it "is a version 4 UUID in the id field of the #{kind} cookie store, new for each visitor and each regeneration" do
      first_jar, second_jar = jar_of_request, jar_of_request
      first, second = {first_jar, second_jar}.map do |jar|
        cookie_store = kind == "signed" ? jar.signed : jar.encrypted.as(Amber::Router::Cookies::EncryptedStore)
        Amber::Router::Session::CookieStore.new(cookie_store, "spec.session", 0, max_age_seconds: 3600)
      end
      first.id_from_request.should be_nil
      first["id"].should be_nil
      list_of_session_ids = [first.id, second.id, first.regenerate_id].compact

      first.id.should eq list_of_session_ids.last
      list_of_session_ids.uniq.size.should eq 3
      list_of_session_ids.each { |session_id| expect_random_uuid(session_id) }

      first.set_session
      sent_session = Hash(String, String).from_json(cookie_store_of_kind(first_jar, kind).get("spec.session") || "{}")
      sent_session["id"].should eq list_of_session_ids.last
    end
  end
end
