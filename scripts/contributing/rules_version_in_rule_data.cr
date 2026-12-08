module Contributing
  # The top-level `rules_version` of `docs/contributing/review_rules.yml`:
  # the first unindented line `rules_version: <n>`. Each rule repeats the key
  # indented, and those lines are not read.
  class RulesVersionInRuleData
    getter rules_version : Int32? = nil

    def initialize(rule_data : String)
      rule_data.each_line(chomp: true) do |line|
        next unless line.starts_with?("rules_version:")
        @rules_version = line.lchop("rules_version:").split('#').first.strip.to_i?
        break
      end
    end
  end
end
