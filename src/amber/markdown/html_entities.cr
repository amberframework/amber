require "./mappings/*"

module Amber::Markdown::HTMLEntities
  module ExtendToHTML
    def decode_entities(source : String)
      Decoder.decode(source)
    end

    def decode_entity(source : String)
      Decoder.decode_entity(source)
    end
  end

  module Decoder
    # A numeric character reference is `&#` plus 1 to 7 decimal digits, or
    # `&#x` plus 1 to 6 hexadecimal digits, and always ends with `;`
    # (CommonMark 0.31, section 2.5). The digit limits keep every match
    # inside `Int32`, and the required `;` keeps `&#5` literal text.
    REGEX = /&(?:([a-zA-Z0-9]{2,32};)|(#[xX][\da-fA-F]{1,6};|#\d{1,7};))/

    MAX_CODEPOINT         = 0x10FFFF
    REPLACEMENT_CHARACTER = "�"

    def self.decode(source)
      source.gsub(REGEX) do |chars|
        decode_entity(chars[1..-2])
      end
    end

    def self.decode_entity(chars)
      if chars[0] == '#'
        if chars.size > 1
          if chars[1].downcase == 'x'
            if codepoint = chars[2..-1].to_i?(16)
              return decode_codepoint(codepoint)
            end
          elsif codepoint = chars[1..-1].to_i?(10)
            return decode_codepoint(codepoint)
          end
        end
      else
        entities_key = chars[0..-1]
        if resolved_entity = Amber::Markdown::HTMLEntities::ENTITIES_MAPPINGS[entities_key]?
          return resolved_entity
        end
      end

      "&#{chars};"
    end

    def self.decode_codepoint(codepoint)
      return REPLACEMENT_CHARACTER if codepoint <= 0 || codepoint > MAX_CODEPOINT
      return REPLACEMENT_CHARACTER if codepoint >= 0xD800 && codepoint <= 0xDFFF

      if decoded = Amber::Markdown::HTMLEntities::DECODE_MAPPINGS[codepoint]?
        codepoint = decoded
      end

      codepoint.unsafe_chr
    end
  end
end

module HTML
  extend Amber::Markdown::HTMLEntities::ExtendToHTML
end
