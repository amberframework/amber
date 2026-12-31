require "json"

# Every pair of values the two `server.ssl` files can have: left out, empty,
# only spaces, or a path. The suite walks the pairs without "amber/tls", and
# spec/fixtures/tls/tls_files_app.cr walks the same pairs with it.
module TLSFilePairs
  LIST_OF_VALUE_NAMES = ["left out", "empty", "spaces", "a path"]

  HOW_TO_REPAIR = "HTTPS needs both server.ssl.key_file and server.ssl.cert_file. Set both, or leave both out to serve plain HTTP"

  def self.each(key_path : String, cert_path : String, & : String, String?, String? ->) : Nil
    LIST_OF_VALUE_NAMES.each do |key_name|
      LIST_OF_VALUE_NAMES.each do |cert_name|
        yield "key #{key_name}, certificate #{cert_name}", value_named(key_name, key_path), value_named(cert_name, cert_path)
      end
    end
  end

  # What *server* does with the settings as they are now: "http" or "https"
  # when it may start, otherwise the class and message of its refusal.
  def self.outcome_of(server : Amber::Server) : String
    server.check_listener_settings!
    server.scheme
  rescue error
    "#{error.class}: #{error.message}"
  end

  # The refusals each pair must get, written out from the rule: neither file
  # and two paths get none, and every other pair names each file that has no
  # path.
  def self.expected_refusals(name : String) : Array(String)
    key_name, cert_name = name.lchop("key ").split(", certificate ")
    list_of_refusals = [] of String
    return list_of_refusals if key_name == "left out" && cert_name == "left out"

    list_of_refusals << "server.ssl.key_file is #{state_of(key_name)}; #{HOW_TO_REPAIR}" unless key_name == "a path"
    list_of_refusals << "server.ssl.cert_file is #{state_of(cert_name)}; #{HOW_TO_REPAIR}" unless cert_name == "a path"
    list_of_refusals
  end

  # What the server must do at startup with each pair: plain HTTP with
  # neither file, *two_paths* with two paths, and otherwise the refusals.
  def self.expected_outcome(name : String, two_paths : String) : String
    list_of_refusals = expected_refusals(name)
    case list_of_refusals.size
    when 0 then name == "key left out, certificate left out" ? "http" : two_paths
    when 1 then "Amber::Exceptions::ConfigurationError: #{list_of_refusals.first}"
    else        "Amber::Exceptions::ConfigurationError: Configuration errors:\n  - #{list_of_refusals.join("\n  - ")}"
    end
  end

  private def self.state_of(value_name : String) : String
    value_name == "left out" ? "not set" : "empty"
  end

  private def self.value_named(value_name : String, path : String) : String?
    case value_name
    when "left out" then nil
    when "empty"    then ""
    when "spaces"   then "  "
    else                 path
    end
  end
end
