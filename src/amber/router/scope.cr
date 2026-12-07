module Amber
  module Router
    class Scope
      @stack : Array(String)

      def initialize(@stack : Array(String) = [] of String)
      end

      def dup : Scope
        Scope.new(@stack.dup)
      end

      def push(scope : String) : Array(String)
        @stack << scope
      end

      def pop : String
        @stack.pop
      end

      def to_s(io)
        io << @stack.join
      end
    end
  end
end
