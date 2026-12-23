# Checks what a server configuration refuses in production.
module ProductionRefusalHelper
  # Returns the refusal `validate!` raises for *config* in production, and
  # fails the example when it raises none. `Env.new` writes `AMBER_ENV`, so the
  # value the variable had, or its absence, is put back.
  def refusal_in_production(config : Amber::Configuration::ServerConfig) : Amber::Exceptions::ConfigurationError
    earlier_environment = ENV["AMBER_ENV"]?
    begin
      expect_raises(Amber::Exceptions::ConfigurationError) do
        config.validate!(Amber::Environment::Env.new("production"))
      end
    ensure
      ENV["AMBER_ENV"] = earlier_environment
    end
  end
end
