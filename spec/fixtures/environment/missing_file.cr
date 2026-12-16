require "../../../src/amber"

if directory = ENV["PROBE_DIRECTORY"]?
  Amber.path = directory
end

was_loaded = Amber.settings_loaded?
first = Amber.settings
Log.info { "loaded=#{was_loaded}->#{Amber.settings_loaded?} host=#{first.host} port=#{first.port} configured=#{first.has_a_configured_secret_key_base?}" }
if expected = ENV["AMBER_SERVER_SECRET_KEY_BASE"]?
  Log.info { "override=#{first.secret_key_base == expected}" }
end
first.port = 4212
second = Amber.settings
Log.info { "cached=#{first.same?(second)} port=#{second.port}" }
