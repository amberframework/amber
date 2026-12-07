module Amber
  module Extensions
    module Number
      # the number divisibility (n) validation
      def div?(n)
        self % n === 0
      end

      # the number above n value validation
      def above?(n)
        self > n
      end

      # the number below n value validation
      def below?(n)
        self < n
      end

      def lt?(num)
        self < num
      end

      def gt?(num) : Bool
        self > num
      end

      def lteq?(num) : Bool
        self <= num
      end

      def between?(range)
        range.includes? self
      end

      def gteq?(num) : Bool
        self >= num
      end
    end
  end
end
