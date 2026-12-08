module Contributing
  # The maintainers MAINTAINERS.md names: the `@login` that starts each row
  # of its table. MAINTAINERS.md is the source of truth for who may approve a
  # change to an always-reviewed path.
  class ListedMaintainers
    getter list_of_logins : Array(String) = [] of String

    def initialize(maintainers_file : String)
      maintainers_file.each_line(chomp: true) do |line|
        first_cell = line.strip.lchop('|').split('|').first?.try(&.strip) || ""
        next unless first_cell.starts_with?('@')
        login = first_cell.lchop('@')
        @list_of_logins << login unless login.empty? || @list_of_logins.includes?(login)
      end
    end

    # Returns true when *login* is a listed maintainer.
    def includes?(login : String) : Bool
      list_of_logins.includes?(login)
    end
  end
end
