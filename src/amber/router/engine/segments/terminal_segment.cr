module Amber::Router
  struct TerminalSegment(T)
    getter route : T
    getter full_path : String
    getter priority : Int32
    # Every terminal at this tree node, this one included, in the order they
    # were drawn. `RouteSet` shares its own list, so a route drawn later on
    # the same path shows up here too.
    @list_of_terminals_at_node : Array(TerminalSegment(T))?

    def initialize(@route, @full_path, @priority = 0, @list_of_terminals_at_node = nil)
    end

    # Yields each terminal drawn after this one at the same tree node, in
    # drawn order. Each matches exactly the requests this one matches.
    def each_later_terminal_at_node(& : TerminalSegment(T) ->) : Nil
      list_of_terminals = @list_of_terminals_at_node
      return unless list_of_terminals

      list_of_terminals.each do |terminal|
        yield terminal if terminal.priority > @priority
      end
    end

    # Whether a terminal was drawn after this one at the same tree node.
    def has_a_later_terminal_at_node? : Bool
      list_of_terminals = @list_of_terminals_at_node
      return false unless list_of_terminals

      # The list is in drawn order, so its last terminal is the latest one.
      last_terminal = list_of_terminals.last?
      return false unless last_terminal

      last_terminal.priority > @priority
    end

    def formatted_s(*, ts = 0)
      "#{"  " * ts}|--(#{full_path} P#{priority})\n"
    end
  end
end
