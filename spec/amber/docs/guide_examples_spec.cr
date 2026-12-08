require "../../spec_helper"
require "ecr/processor"
require "compiler/crystal/syntax"

private DOCS_ROOT_1572 = File.expand_path("../../..", __DIR__)

private class FakeRedisPooledClient1572
  getter url : String
  @hashes = Hash(String, Hash(String, String)).new
  @expirations = Hash(String, Int32).new

  def initialize(*, @url : String)
  end

  def hget(key : String, field : String) : String?
    @hashes[key]?.try(&.[field]?)
  end

  def hset(key : String, field : String, value : String) : Int64
    bucket = (@hashes[key] ||= {} of String => String)
    is_new = !bucket.has_key?(field)
    bucket[field] = value
    is_new ? 1_i64 : 0_i64
  end

  def hdel(key : String, field : String) : Int64
    bucket = @hashes[key]?
    return 0_i64 unless bucket
    bucket.delete(field) ? 1_i64 : 0_i64
  end

  def del(key : String) : Int64
    @expirations.delete(key)
    @hashes.delete(key) ? 1_i64 : 0_i64
  end

  def hexists(key : String, field : String) : Int64
    @hashes[key]?.try(&.has_key?(field)) ? 1_i64 : 0_i64
  end

  def hkeys(key : String) : Array(String)
    @hashes[key]?.try(&.keys) || [] of String
  end

  def hvals(key : String) : Array(String)
    @hashes[key]?.try(&.values) || [] of String
  end

  def hgetall(key : String) : Hash(String, String)
    @hashes[key]?.try(&.dup) || {} of String => String
  end

  def hlen(key : String) : Int64
    (@hashes[key]?.try(&.size) || 0).to_i64
  end

  def expire(key : String, seconds : Int32) : Int64
    return 0_i64 unless @hashes.has_key?(key)
    @expirations[key] = seconds
    1_i64
  end

  def persist(key : String) : Int64
    @expirations.delete(key) ? 1_i64 : 0_i64
  end

  def expiration_for(key : String) : Int32?
    @expirations[key]?
  end
end

# Mirrors the RedisSessionAdapter example in docs/migration-guide.md for
# stefanwille/crystal-redis so any drift against Amber::Adapters::SessionAdapter
# fails compilation here.
private class DocRedisSessionAdapter1572 < Amber::Adapters::SessionAdapter
  def initialize(@redis : FakeRedisPooledClient1572)
  end

  def get(session_id : String, key : String) : String?
    @redis.hget(redis_key(session_id), key)
  end

  def set(session_id : String, key : String, value : String) : Nil
    @redis.hset(redis_key(session_id), key, value)
  end

  def delete(session_id : String, key : String) : Nil
    @redis.hdel(redis_key(session_id), key)
  end

  def destroy(session_id : String) : Nil
    @redis.del(redis_key(session_id))
  end

  def exists?(session_id : String, key : String) : Bool
    @redis.hexists(redis_key(session_id), key) == 1
  end

  def keys(session_id : String) : Array(String)
    @redis.hkeys(redis_key(session_id)).map(&.to_s)
  end

  def values(session_id : String) : Array(String)
    @redis.hvals(redis_key(session_id)).map(&.to_s)
  end

  def to_hash(session_id : String) : Hash(String, String)
    @redis.hgetall(redis_key(session_id))
  end

  def empty?(session_id : String) : Bool
    @redis.hlen(redis_key(session_id)) == 0
  end

  def expire(session_id : String, seconds : Int32) : Nil
    if seconds > 0
      @redis.expire(redis_key(session_id), seconds)
    else
      @redis.persist(redis_key(session_id))
    end
  end

  def batch_set(session_id : String, hash : Hash(String, String)) : Nil
    hash.each { |key, value| set(session_id, key, value) }
  end

  def batch(session_id : String, &block : Amber::Adapters::SessionBatchOperations ->) : Nil
    yield BatchOperations.new(session_id, self)
  end

  private def redis_key(session_id : String) : String
    "session:#{session_id}"
  end

  private class BatchOperations < Amber::Adapters::SessionBatchOperations
    def initialize(@session_id : String, @adapter : DocRedisSessionAdapter1572)
    end

    def set(key : String, value : String) : Nil
      @adapter.set(@session_id, key, value)
    end

    def delete(key : String) : Nil
      @adapter.delete(@session_id, key)
    end

    def expire(seconds : Int32) : Nil
      @adapter.expire(@session_id, seconds)
    end
  end
end

private class BodyUnwrapProbeHandler1572
  include HTTP::Handler

  getter? unwrapped_fixed_length = false
  getter? saw_deadline_wrapper = false

  def call(context : HTTP::Server::Context) : Nil
    body = context.request.body
    @saw_deadline_wrapper = body.is_a?(Amber::Server::RequestBodyWithDeadline)
    body = body.body if body.is_a?(Amber::Server::RequestBodyWithDeadline)
    body = body.wrapped_body if body.is_a?(Amber::Server::RetirableRequestBody)
    @unwrapped_fixed_length = body.is_a?(HTTP::FixedLengthContent)
    context.request.body.try(&.skip_to_end)
    context.response.print("ok")
  end
end

private class HelperViewStub1572
  include Amber::Controller::Helpers::FormHelpers

  def csrf_tag : String
    %(<input type="hidden" name="_csrf" value="token123" />)
  end
end

private def extract_ecr_blocks(markdown : String) : Array(String)
  list_of_blocks = [] of String
  current = nil
  markdown.each_line do |line|
    if current
      if line.strip == "```"
        list_of_blocks << current.join("\n")
        current = nil
      else
        current << line
      end
    elsif line.strip == "```ecr"
      current = [] of String
    end
  end
  list_of_blocks
end

describe "Documentation and migration guide examples (#1572)" do
  it "documents Amber::Server.configure with a block parameter for settings mutations" do
    guide = File.read(File.join(DOCS_ROOT_1572, "docs/migration-guide.md"))
    guide.should_not contain("Amber::Server.configure do\n  name = \"My App\"")
    guide.should contain("Amber::Server.configure do |settings|")

    original_name = Amber.settings.name
    original_port = Amber.settings.port
    begin
      Amber::Server.configure do |settings|
        settings.name = "Doc Test App"
        settings.port = 4567
      end
      Amber.settings.name.should eq "Doc Test App"
      Amber.settings.port.should eq 4567
    ensure
      Amber.settings.name = original_name
      Amber.settings.port = original_port
    end
  end

  it "documents a complete pooled RedisSessionAdapter with store: adapter and compiles cleanly" do
    guide = File.read(File.join(DOCS_ROOT_1572, "docs/migration-guide.md"))
    guide.should contain("Redis::PooledClient")
    guide.should contain("def get(session_id : String, key : String) : String?")
    guide.should contain("def destroy(session_id : String) : Nil")
    guide.should contain("def batch(session_id : String, &block : Amber::Adapters::SessionBatchOperations ->) : Nil")
    guide.should contain("redis_adapter = RedisSessionAdapter.new(Redis::PooledClient.new(url: ENV[\"REDIS_URL\"]))")
    guide.should contain("session:\n  store: \"adapter\"\n  adapter: \"redis\"")
    guide.should contain("AMBER_SESSION_STORE=adapter\nAMBER_SESSION_ADAPTER=redis")

    redis = FakeRedisPooledClient1572.new(url: "redis://localhost:6379")
    shared_adapter = DocRedisSessionAdapter1572.new(redis)
    Amber::Adapters::AdapterFactory.register_session_adapter("redis_doc_example_1572") do
      shared_adapter
    end

    adapter = Amber::Adapters::AdapterFactory.create_session_adapter("redis_doc_example_1572")
    adapter.should be(shared_adapter)
    adapter.set("s1", "user_id", "42")
    adapter.get("s1", "user_id").should eq "42"
    adapter.exists?("s1", "user_id").should be_true
    adapter.keys("s1").should eq ["user_id"]
    adapter.values("s1").should eq ["42"]
    adapter.to_hash("s1").should eq({"user_id" => "42"})
    adapter.empty?("s1").should be_false
    adapter.batch_set("s1", {"theme" => "dark", "locale" => "es"})
    adapter.get("s1", "theme").should eq "dark"
    adapter.batch("s1") do |ops|
      ops.set("role", "admin")
      ops.delete("locale")
      ops.expire(3600)
    end
    adapter.get("s1", "role").should eq "admin"
    adapter.get("s1", "locale").should be_nil
    redis.expiration_for("session:s1").should eq 3600
    adapter.expire("s1", 0)
    redis.expiration_for("session:s1").should be_nil
    adapter.delete("s1", "role")
    adapter.get("s1", "role").should be_nil
    adapter.destroy("s1")
    adapter.empty?("s1").should be_true

    request = HTTP::Request.new("GET", "/")
    cookies = Amber::Router::Cookies::Store.build(request, "0" * 64)
    store = Amber::Router::Session::Store.new(cookies, {
      :key     => "amber.session",
      :store   => :adapter,
      :expires => 3600,
      :adapter => "redis_doc_example_1572",
    }).build
    store.should be_a(Amber::Router::Session::AdapterSessionStore)
  end

  it "documents unwrapping RequestBodyWithDeadline and RetirableRequestBody and matches default BuildHTTPServer" do
    config_guide = File.read(File.join(DOCS_ROOT_1572, "docs/guides/configuration.md"))
    config_guide.should contain("body = body.body if body.is_a?(Amber::Server::RequestBodyWithDeadline)")
    config_guide.should contain("body = body.wrapped_body if body.is_a?(Amber::Server::RetirableRequestBody)")

    retirable_source = File.read(File.join(DOCS_ROOT_1572, "src/amber/server/retirable_request_body.cr"))
    retirable_source.should contain("body = body.body if body.is_a?(Amber::Server::RequestBodyWithDeadline)")

    probe = BodyUnwrapProbeHandler1572.new
    server = Amber::Server::BuildHTTPServer.new(probe, Amber::Configuration::ServerConfig.new).perform
    address = server.bind_tcp("127.0.0.1", 0)
    spawn { server.listen }
    Fiber.yield
    begin
      HTTP::Client.post("http://127.0.0.1:#{address.port}/", body: "hello")
    ensure
      server.close
    end

    probe.saw_deadline_wrapper?.should be_true
    probe.unwrapped_fixed_length?.should be_true
  end

  it "uses valid ECR syntax in action-helpers and migration guides that parses via ECR.process_string" do
    action_helpers = File.read(File.join(DOCS_ROOT_1572, "docs/guides/action-helpers.md"))
    migration_guide = File.read(File.join(DOCS_ROOT_1572, "docs/migration-guide.md"))

    list_of_ecr_blocks = extract_ecr_blocks(action_helpers) + extract_ecr_blocks(migration_guide)
    list_of_ecr_blocks.should_not be_empty
    list_of_ecr_blocks.each do |template|
      generated_crystal = ECR.process_string(template, "__str__")
      Crystal::Parser.parse(generated_crystal).should_not be_nil
    end

    view = HelperViewStub1572.new
    html = view.form_for("/users", method: "POST") do
      String.build do |buffer|
        buffer << %(<div class="form-group">)
        buffer << view.label("name")
        buffer << view.text_field("name", class: "form-control")
        buffer << "</div>"
        buffer << %(<div class="form-group">)
        buffer << view.label("email")
        buffer << view.email_field("email", class: "form-control")
        buffer << "</div>"
        buffer << view.submit_button("Create User", class: "btn btn-primary")
      end
    end
    html.should contain(%(<form action="/users" method="POST">))
    html.should contain(%(name="_csrf"))
    html.should contain(%(<label for="name">Name</label>))
    html.should contain(%(type="email"))
    html.should contain(%(Create User))
  end

  it "pins the same mica version in guides as shard.yml" do
    shard_yaml = YAML.parse(File.read(File.join(DOCS_ROOT_1572, "shard.yml")))
    mica_version = shard_yaml["dependencies"]["mica"]["version"].as_s

    performance_guide = File.read(File.join(DOCS_ROOT_1572, "docs/guides/performance.md"))
    performance_guide.should contain("at exactly #{mica_version}")
    performance_guide.should contain(%(version: "#{mica_version}"))
    performance_guide.should_not contain(%(version: "0.5.0"))

    schema_guide = File.read(File.join(DOCS_ROOT_1572, "docs/guides/schema-api.md"))
    schema_guide.should contain("at exactly #{mica_version}")
    schema_guide.should contain(%(version: "#{mica_version}"))
    schema_guide.should_not contain(%(version: "0.5.0"))
  end
end
