# Checks what a server configuration refuses in production.
module ProductionRefusalHelper
  # Expects `validate!` to refuse *config* in production with exactly
  # *message*. `Env.new` writes `AMBER_ENV`, so the value the variable had, or
  # its absence, is put back. A failure names the caller's line.
  def expect_refusal_in_production(config : Amber::Configuration::ServerConfig, message : String,
                                   file : String = __FILE__, line : Int32 = __LINE__) : Nil
    earlier_environment = ENV["AMBER_ENV"]?
    begin
      error = expect_raises(Amber::Exceptions::ConfigurationError, message, file: file, line: line) do
        config.validate!(Amber::Environment::Env.new("production"))
      end
      error.message.should eq(message), file: file, line: line
    ensure
      ENV["AMBER_ENV"] = earlier_environment
    end
  end
end
