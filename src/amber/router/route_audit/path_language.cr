module Amber::Router::RouteAudit
  # Questions about the sets of requests that route paths match, answered
  # exactly over the symbols of `SegmentSymbol`.
  #
  # A path is read as a small automaton. Its state `i * 2` means "the next
  # segment must match element *i*"; state `i * 2 + 1` means "inside the glob
  # at element *i*, which has taken at least one segment". The path accepts in
  # state `size * 2`.
  module PathLanguage
    extend self

    # A request path the search found, as symbols.
    alias ListOfSymbols = Array(SegmentSymbol)

    # Returns a request *candidate* provably matches and no path in
    # *list_of_rivals* can match: proof that *candidate* is reachable. `nil`
    # when there is none, or when the audit cannot compare the rules involved.
    def request_proving_reachable(candidate : ExpandedPath, list_of_rivals : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : ListOfSymbols?
      search(candidate, list_of_rivals, alphabet, candidate_reading: Reading::Witness, rivals_reading: Reading::WitnessRival, rivals_must_match: false)
    end

    # True when every request *candidate* can match is provably matched by
    # some path in *list_of_rivals*: proof that *candidate* is unreachable
    # when they were drawn before it.
    def proven_covered?(candidate : ExpandedPath, list_of_rivals : Array(ExpandedPath), alphabet : Array(SegmentSymbol)) : Bool
      search(candidate, list_of_rivals, alphabet, candidate_reading: Reading::Optimistic, rivals_reading: Reading::Pessimistic, rivals_must_match: false).nil?
    end

    # True when every request *inner* can match is provably matched by *outer*.
    def contained_in?(inner : ExpandedPath, outer : ExpandedPath, alphabet : Array(SegmentSymbol)) : Bool
      proven_covered?(inner, [outer], alphabet)
    end

    # Returns a request that provably matches both paths, or `nil`.
    def request_both_match(first : ExpandedPath, second : ExpandedPath, alphabet : Array(SegmentSymbol)) : ListOfSymbols?
      search(first, [second], alphabet, candidate_reading: Reading::Witness, rivals_reading: Reading::Witness, rivals_must_match: true)
    end

    # True when some request may match both paths, as far as the audit can
    # tell.
    def may_both_match?(first : ExpandedPath, second : ExpandedPath, alphabet : Array(SegmentSymbol)) : Bool
      !search(first, [second], alphabet, candidate_reading: Reading::Optimistic, rivals_reading: Reading::Optimistic, rivals_must_match: true).nil?
    end

    # A quick test that runs before the exact search: false when no request
    # can match both paths, judged from their lengths and from the elements
    # before the first glob and after the last, compared position by
    # position. True means they may overlap.
    def might_overlap?(first : ExpandedPath, second : ExpandedPath) : Bool
      first_elements = first.list_of_elements
      second_elements = second.list_of_elements
      first_glob = first_elements.index(&.kind.glob?)
      second_glob = second_elements.index(&.kind.glob?)

      longest_both_allow = Math.min(first_glob ? Int32::MAX : first_elements.size, second_glob ? Int32::MAX : second_elements.size)
      return false if Math.max(first_elements.size, second_elements.size) > longest_both_allow

      prefix_size = Math.min(first_glob || first_elements.size, second_glob || second_elements.size)
      prefix_size.times do |index|
        return false unless elements_may_share_a_segment?(first_elements[index], second_elements[index])
      end

      first_suffix = first_glob ? first_elements.size - (first_elements.rindex(&.kind.glob?) || 0) - 1 : first_elements.size
      second_suffix = second_glob ? second_elements.size - (second_elements.rindex(&.kind.glob?) || 0) - 1 : second_elements.size
      Math.min(first_suffix, second_suffix).times do |offset|
        return false unless elements_may_share_a_segment?(first_elements[-1 - offset], second_elements[-1 - offset])
      end
      true
    end

    private def elements_may_share_a_segment?(first : PathElement, second : PathElement) : Bool
      if first.kind.fixed? && second.kind.fixed?
        first.text == second.text
      elsif first.kind.fixed? && second.kind.variable?
        rule_accepts_word?(second, first.text)
      elsif second.kind.fixed? && first.kind.variable?
        rule_accepts_word?(first, second.text)
      else
        true
      end
    end

    private def rule_accepts_word?(element : PathElement, word : String) : Bool
      if rule = element.constraint
        rule.matches?(word)
      else
        true
      end
    end

    # Breadth-first search over the candidate's states paired with every
    # rival's states, one symbol at a time, so the request found is a
    # shortest one.
    #
    # *candidate_reading* and *rivals_reading* say how each side reads a
    # symbol (see `Reading`).
    private def search(candidate : ExpandedPath, list_of_rivals : Array(ExpandedPath), alphabet : Array(SegmentSymbol), candidate_reading : Reading, rivals_reading : Reading, rivals_must_match : Bool) : ListOfSymbols?
      candidate_states = closure(candidate, Set{0})
      rival_states = Set({Int32, Int32}).new
      list_of_rivals.each_with_index do |rival, rival_index|
        closure(rival, Set{0}).each { |state| rival_states << {rival_index, state} }
      end

      queue = Deque({Set(Int32), Set({Int32, Int32}), ListOfSymbols}).new
      visited = Set({Set(Int32), Set({Int32, Int32})}).new
      queue << {candidate_states, rival_states, ListOfSymbols.new}
      visited << {candidate_states, rival_states}

      while entry = queue.shift?
        states, rivals, request = entry
        if accepting?(candidate, states)
          rivals_accept = rivals.any? { |(rival_index, state)| state == list_of_rivals[rival_index].list_of_elements.size * 2 }
          return request if rivals_accept == rivals_must_match
        end
        next if rivals_must_match && rivals.empty?

        symbols_to_try(candidate, states, alphabet).each do |symbol|
          next_states = step(candidate, states, symbol, candidate_reading)
          next if next_states.empty?

          next_rivals = Set({Int32, Int32}).new
          rivals.each do |(rival_index, state)|
            rival = list_of_rivals[rival_index]
            step(rival, Set{state}, symbol, rivals_reading).each { |next_state| next_rivals << {rival_index, next_state} }
          end

          key = {next_states, next_rivals}
          next if visited.includes?(key)
          visited << key
          queue << {next_states, next_rivals, request + [symbol]}
        end
      end

      nil
    end

    # Only the symbol a fixed element spells can move a path past it, so a
    # state set waiting on fixed elements alone tries just those symbols.
    private def symbols_to_try(path : ExpandedPath, states : Set(Int32), alphabet : Array(SegmentSymbol)) : Array(SegmentSymbol)
      list_of_words = [] of SegmentSymbol
      states.each do |state|
        element_index = state // 2
        return alphabet if state.odd?
        next if element_index >= path.list_of_elements.size
        element = path.list_of_elements[element_index]
        return alphabet unless element.kind.fixed?
        list_of_words << SegmentSymbol.new(element.text)
      end
      list_of_words.uniq
    end

    private def accepting?(path : ExpandedPath, states : Set(Int32)) : Bool
      states.includes?(path.list_of_elements.size * 2)
    end

    private def step(path : ExpandedPath, states : Set(Int32), symbol : SegmentSymbol, reading : Reading) : Set(Int32)
      next_states = Set(Int32).new
      list_of_elements = path.list_of_elements
      states.each do |state|
        element_index = state // 2
        next if element_index >= list_of_elements.size
        element = list_of_elements[element_index]
        next unless element.accepts?(symbol, reading)

        if element.kind.glob?
          # Entering the glob or taking one more segment inside it.
          next_states << element_index * 2 + 1
        else
          next_states << (element_index + 1) * 2
        end
      end
      closure(path, next_states)
    end

    # A glob that has taken a segment may stop there.
    private def closure(path : ExpandedPath, states : Set(Int32)) : Set(Int32)
      closed = states.dup
      states.each do |state|
        closed << (state // 2 + 1) * 2 if state.odd?
      end
      closed
    end
  end
end
