require "../../spec_helper"

module Amber::Configuration
  # session.store, session.adapter and the memory adapter's size limit.
  describe SessionConfig do
    describe "defaults" do
      it "has sensible default values" do
        config = SessionConfig.new
        config.key.should eq "amber.session"
        config.store.should eq "signed_cookie"
        config.expires.should eq 0
        config.adapter.should eq "memory"
        config.max_memory_sessions.should eq 10_000
      end
    end

    describe "YAML deserialization" do
      it "deserializes from YAML" do
        yaml = <<-YAML
        key: "myapp.session"
        store: "encrypted_cookie"
        expires: 3600
        adapter: "redis"
        max_memory_sessions: 2500
        YAML

        config = SessionConfig.from_yaml(yaml)
        config.key.should eq "myapp.session"
        config.store.should eq "encrypted_cookie"
        config.expires.should eq 3600
        config.adapter.should eq "redis"
        config.max_memory_sessions.should eq 2500
      end
    end

    describe "#store_type" do
      it "returns :signed_cookie for signed_cookie" do
        config = SessionConfig.new
        config.store = "signed_cookie"
        config.store_type.should eq :signed_cookie
      end

      it "returns :encrypted_cookie for encrypted_cookie" do
        config = SessionConfig.new
        config.store = "encrypted_cookie"
        config.store_type.should eq :encrypted_cookie
      end

      it "returns :adapter for adapter" do
        config = SessionConfig.new
        config.store = "adapter"
        config.store_type.should eq :adapter
      end

      it "returns :redis for redis" do
        config = SessionConfig.new
        config.store = "redis"
        config.store_type.should eq :redis
      end

      it "returns :encrypted_cookie for unknown store type" do
        config = SessionConfig.new
        config.store = "unknown"
        config.store_type.should eq :encrypted_cookie
      end
    end

    describe "#validate!" do
      it "passes for valid store types" do
        config = SessionConfig.new
        config.store = "signed_cookie"
        config.validate! # should not raise
      end

      it "accepts store: adapter" do
        config = SessionConfig.new
        config.store = "adapter"
        config.validate! # should not raise
      end

      it "accepts store: encrypted_cookie and store: redis" do
        {"encrypted_cookie", "redis"}.each do |store|
          config = SessionConfig.new
          config.store = store
          config.validate!.should be_nil
        end
      end

      it "refuses a store name that differs by case or a trailing space" do
        {"Redis", "redis "}.each do |store|
          config = SessionConfig.new
          config.store = store
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "session.store must be one of signed_cookie, encrypted_cookie, adapter, redis, got '#{store}'"
        end
      end

      it "raises when max_memory_sessions is below 1" do
        config = SessionConfig.new
        config.max_memory_sessions = 0
        expect_raises(Amber::Exceptions::ConfigurationError, /session\.max_memory_sessions/) do
          config.validate!
        end
      end

      it "raises for invalid store type" do
        config = SessionConfig.new
        config.store = "invalid_store"
        expect_raises(Amber::Exceptions::ConfigurationError, /session\.store/) do
          config.validate!
        end
      end
    end
  end
end

# draft-ietf-httpbis-rfc6265bis-22 section 5.5
describe Amber::Configuration::SessionConfig do
  it "accepts zero and 400 days and reports each out-of-range expires value" do
    config = Amber::Configuration::SessionConfig.new
    {0, 34_560_000}.each do |seconds|
      config.expires = seconds
      config.validate!
      config.expires.should eq seconds
    end
    {-1, 34_560_001}.each do |seconds|
      config.expires = seconds
      error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
      error.message.should eq "session.expires must be between 0 and 34560000 seconds, got #{seconds}"
    end
  end
end
