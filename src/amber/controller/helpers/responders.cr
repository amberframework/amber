module Amber::Controller::Helpers
  module Responders
    Log = ::Log.for(self)

    alias ProcType = Proc(String) | Proc(Int32)

    struct Content
      TYPE = {
        html:     "text/html",
        json:     "application/json; charset=utf-8",
        txt:      "text/plain",
        text:     "text/plain",
        xml:      "application/xml",
        js:       "text/javascript",
        md:       "text/markdown; charset=utf-8",
        markdown: "text/markdown; charset=utf-8",
      }

      # :nodoc:
      # The media type of each response format without its parameters,
      # indexed by format id (the order of the `html xml js json text
      # markdown` methods below). Accept media ranges are matched against
      # these.
      MEDIA_TYPES = {"text/html", "application/xml", "text/javascript", "application/json", "text/plain", "text/markdown"}

      # :nodoc:
      # The media type parameters each response format is sent with,
      # indexed like `MEDIA_TYPES`: `MEDIA_TYPES[id]`, then `; ` and these
      # when present, is the format's value in `TYPE`. A media range's
      # parameters are compared with these.
      MEDIA_TYPE_PARAMETERS = {"", "", "", "charset=utf-8", "", "charset=utf-8"}

      # Expanded in a macro block so the count is a literal that
      # `StaticArray(Int32, FORMAT_COUNT)` accepts.
      {% begin %}
        # :nodoc:
        # How many response formats there are.
        FORMAT_COUNT = {{ @type.constant("MEDIA_TYPES").size }}
      {% end %}

      # :nodoc:
      # Bits that store one format id in `@response_order`.
      FORMAT_ID_BITS = 3

      # :nodoc:
      # Selects one format id once `@response_order` is shifted to it.
      FORMAT_ID_MASK = (1_u32 << FORMAT_ID_BITS) - 1

      @requested_responses : String | Array(String) | Nil
      @html_response : String | ProcType | Nil
      @xml_response : String | ProcType | Nil
      @js_response : String | ProcType | Nil
      @json_response : String | ProcType | Nil
      @text_response : String | ProcType | Nil
      @markdown_response : String | ProcType | Nil
      # The declared formats in declaration order, `FORMAT_ID_BITS` per
      # format: six formats need 18 bits.
      @response_order : UInt32
      @response_mask : UInt8
      @response_count : UInt8
      @type : String? = nil
      @body : String | Int32 | Nil = nil

      def initialize(@requested_responses)
        @response_order = 0_u32
        @response_mask = 0_u8
        @response_count = 0_u8
      end

      {% for type, index in %w(html xml js json text markdown) %}
        def {{type.id}}(value : String | ProcType)
          register_response({{index}}_u8)
          @{{type.id}}_response = value
          self
        end

        def {{type.id}}(&block : -> _)
          {{type.id}}(block)
        end
      {% end %}

      # Short alias for Markdown response blocks.
      def md(value : String | ProcType)
        markdown(value)
      end

      def md(&block : -> _)
        markdown(block)
      end

      def json(value : Hash(Symbol | String, String))
        json(value.to_json)
      end

      def json(**args : Object)
        json(args.to_h)
      end

      def type
        (@type ||= select_type).to_s
      end

      def body
        @body ||= begin
          case _body = response_for(type)
          when Proc
            _body.call
          else
            _body
          end
        end
      end

      # Chooses the declared format the request accepts most, as RFC 9110,
      # section 12.5.1 describes, or nil when it accepts none (a 406).
      #
      # Each declared format takes its quality from the most specific media
      # range that matches it. From most to least specific: the type with
      # parameters the format is sent with (`application/json;charset=utf-8`
      # for `json`), the bare type, `type/*`, `*/*`, and last the type with a
      # parameter the format lacks (`text/html;level=1` for `html`), which
      # counts only when nothing else matches. A format with quality 0 is
      # never chosen. Among the rest the highest quality wins, then the
      # format whose range names its type over `type/*` over `*/*`, then the
      # format whose range comes first in the request, then the format
      # declared first. Without any media range (no Accept header, or an
      # empty one) the first declared format answers.
      private def select_type : String?
        raise "You must define at least one response_type." if @response_count == 0
        requested = @requested_responses
        return first_available_type if requested.nil? || requested == "*/*"

        negotiation = Negotiation.new(@response_order, @response_count)
        if requested.is_a?(String)
          negotiation.read(requested)
        else
          requested.each { |media_range| negotiation.read(media_range) }
        end
        return first_available_type unless negotiation.has_read_a_media_range?

        if chosen_slot = negotiation.chosen_slot
          type_for(response_id_at(chosen_slot))
        end
      end

      private def first_available_type : String
        type_for(response_id_at(0_u8))
      end

      private def register_response(id : UInt8) : Nil
        bit = 1_u8 << id
        return unless @response_mask & bit == 0

        @response_order |= id.to_u32 << (@response_count * FORMAT_ID_BITS)
        @response_mask |= bit
        @response_count &+= 1
      end

      private def response_for(type : String) : String | ProcType | Nil
        case type
        when TYPE[:html]     then @html_response
        when TYPE[:xml]      then @xml_response
        when TYPE[:js]       then @js_response
        when TYPE[:json]     then @json_response
        when TYPE[:text]     then @text_response
        when TYPE[:markdown] then @markdown_response
        end
      end

      private def response_id_at(index : UInt8) : UInt8
        Content.format_id_at(@response_order, index)
      end

      # The format id stored at *index* of a declaration order.
      protected def self.format_id_at(response_order : UInt32, index : UInt8) : UInt8
        ((response_order >> (index * FORMAT_ID_BITS)) & FORMAT_ID_MASK).to_u8
      end

      private def type_for(id : UInt8) : String
        case id
        when 0 then TYPE[:html]
        when 1 then TYPE[:xml]
        when 2 then TYPE[:js]
        when 3 then TYPE[:json]
        when 4 then TYPE[:text]
        when 5 then TYPE[:markdown]
        else        raise "Unknown response type"
        end
      end

      # Scores the declared formats against the media ranges of one Accept
      # header, read in place without allocating. Each slot is a declared
      # format, in declaration order.
      private struct Negotiation
        WILDCARD_MEDIA_RANGE = "*/*".to_slice

        # How specifically a media range names a format (see `specificity`).
        NO_MATCH                     = -1
        TYPE_WITH_FOREIGN_PARAMETERS =  0
        ANY_TYPE                     =  1
        ANY_SUBTYPE                  =  2
        BARE_TYPE                    =  3
        TYPE_WITH_FORMAT_PARAMETERS  =  4

        @specificity_by_slot = StaticArray(Int32, FORMAT_COUNT).new(NO_MATCH)
        @quality_by_slot = StaticArray(Int32, FORMAT_COUNT).new(0)
        @position_by_slot = StaticArray(Int32, FORMAT_COUNT).new(0)
        @media_range_count = 0

        def initialize(@response_order : UInt32, @response_count : UInt8)
        end

        def has_read_a_media_range? : Bool
          @media_range_count > 0
        end

        # Reads the comma-separated media ranges of *accept*, each with
        # optional media type parameters and an optional `;q=` weight.
        def read(accept : String) : Nil
          header = accept.to_slice
          segment_start = 0
          while segment_start <= header.size
            segment_end = header.index(','.ord.to_u8, segment_start) || header.size
            segment = header[segment_start, segment_end - segment_start]
            segment_start = segment_end + 1

            parameters_index = segment.index(';'.ord.to_u8)
            media_range = Negotiation.trim(parameters_index ? segment[0, parameters_index] : segment)
            next if media_range.empty?

            if parameters_index
              quality, range_parameters = Negotiation.read_parameters(segment[parameters_index + 1..])
            else
              quality, range_parameters = 1000, Bytes.empty
            end
            score(media_range, range_parameters, quality, @media_range_count)
            @media_range_count += 1
          end
        end

        # The slot of the format to answer with, or nil when every declared
        # format has quality 0.
        def chosen_slot : UInt8?
          chosen = nil
          slot = 0_u8
          while slot < @response_count
            if @quality_by_slot[slot] > 0
              current = chosen
              chosen = slot if current.nil? || preferred?(slot, current)
            end
            slot &+= 1
          end
          chosen
        end

        private def preferred?(slot : UInt8, current : UInt8) : Bool
          return @quality_by_slot[slot] > @quality_by_slot[current] unless @quality_by_slot[slot] == @quality_by_slot[current]
          range_rank = Negotiation.range_rank(@specificity_by_slot[slot])
          current_range_rank = Negotiation.range_rank(@specificity_by_slot[current])
          return range_rank > current_range_rank unless range_rank == current_range_rank
          @position_by_slot[slot] < @position_by_slot[current]
        end

        # How a matching range ranks when qualities tie between formats: a
        # range that names the type (with any parameters) over `type/*` over
        # `*/*`.
        def self.range_rank(specificity : Int32) : Int32
          names_the_type = specificity == TYPE_WITH_FOREIGN_PARAMETERS || specificity == TYPE_WITH_FORMAT_PARAMETERS
          names_the_type ? BARE_TYPE : specificity
        end

        private def score(media_range : Bytes, range_parameters : Bytes, quality : Int32, position : Int32) : Nil
          slot = 0_u8
          while slot < @response_count
            id = Content.format_id_at(@response_order, slot)
            specificity = Negotiation.specificity(media_range, range_parameters, MEDIA_TYPES[id].to_slice, MEDIA_TYPE_PARAMETERS[id].to_slice)
            if specificity > @specificity_by_slot[slot]
              @specificity_by_slot[slot] = specificity
              @quality_by_slot[slot] = quality
              @position_by_slot[slot] = position
            end
            slot &+= 1
          end
        end

        # How specifically a media range (*media_range* with
        # *range_parameters*) names a format sent as *media_type* with
        # *format_parameters*: one of the constants below, highest first.
        # Media types and parameters compare without regard to case.
        #
        # RFC 9110 section 12.5.1 lets `text/html;level=1` take precedence
        # only for a representation with `level=1`, so the bare `text/html`
        # range governs Amber's plain `text/html`, and `text/*` or `*/*` do
        # too. A range whose parameters all appear on the format, such as
        # `application/json;charset=utf-8` for `json`, is the most specific
        # match. A range with a parameter the format lacks still applies
        # when nothing else matches, so `text/html;level=1` alone selects
        # `html`.
        def self.specificity(media_range : Bytes, range_parameters : Bytes, media_type : Bytes, format_parameters : Bytes) : Int32
          if same_ascii_text?(media_range, media_type)
            return BARE_TYPE if range_parameters.empty?
            return TYPE_WITH_FORMAT_PARAMETERS if all_parameters_present?(range_parameters, format_parameters)
            return TYPE_WITH_FOREIGN_PARAMETERS
          end
          return ANY_TYPE if media_range == WILDCARD_MEDIA_RANGE

          slash_index = media_type.index('/'.ord.to_u8) || media_type.size
          is_type_wildcard = media_range.size == slash_index + 2 && media_range[slash_index] === '/' && media_range[slash_index + 1] === '*'
          return ANY_SUBTYPE if is_type_wildcard && same_ascii_text?(media_range[0, slash_index], media_type[0, slash_index])
          NO_MATCH
        end

        # Whether every `;`-separated `name=value` in *range_parameters*
        # appears in *format_parameters*. A quoted value equals its
        # unquoted form.
        def self.all_parameters_present?(range_parameters : Bytes, format_parameters : Bytes) : Bool
          parameter_start = 0
          while parameter_start <= range_parameters.size
            parameter_end = range_parameters.index(';'.ord.to_u8, parameter_start) || range_parameters.size
            parameter = range_parameters[parameter_start, parameter_end - parameter_start]
            parameter_start = parameter_end + 1
            next if trim(parameter).empty?
            return false unless parameter_present?(parameter, format_parameters)
          end
          true
        end

        private def self.parameter_present?(parameter : Bytes, format_parameters : Bytes) : Bool
          name, value = name_and_value(parameter)
          parameter_start = 0
          while parameter_start <= format_parameters.size
            parameter_end = format_parameters.index(';'.ord.to_u8, parameter_start) || format_parameters.size
            format_parameter = format_parameters[parameter_start, parameter_end - parameter_start]
            parameter_start = parameter_end + 1
            format_name, format_value = name_and_value(format_parameter)
            return true if same_ascii_text?(name, format_name) && same_ascii_text?(value, format_value)
          end
          false
        end

        # Splits `name=value` into its trimmed name and its trimmed,
        # unquoted value.
        private def self.name_and_value(parameter : Bytes) : {Bytes, Bytes}
          equals_index = parameter.index('='.ord.to_u8)
          return {trim(parameter), Bytes.empty} unless equals_index
          value = trim(parameter[equals_index + 1..])
          is_quoted = value.size >= 2 && value[0] === '"' && value[-1] === '"'
          {trim(parameter[0, equals_index]), is_quoted ? value[1, value.size - 2] : value}
        end

        # Reads *parameters* (the text after a media range's first `;`).
        # Returns the `q` weight in thousandths, 0 to 1000 (1000 when
        # absent, 0 when it is not a number; the last `q` counts), and the
        # media type parameters, which are those before the first `q`.
        # RFC 9110 ends a media range at its weight, so parameters after
        # the weight are ignored.
        def self.read_parameters(parameters : Bytes) : {Int32, Bytes}
          quality = 1000
          media_type_parameters_end = parameters.size
          has_read_quality = false
          parameter_start = 0
          while parameter_start <= parameters.size
            parameter_end = parameters.index(';'.ord.to_u8, parameter_start) || parameters.size
            parameter = parameters[parameter_start, parameter_end - parameter_start]

            equals_index = parameter.index('='.ord.to_u8)
            name = trim(equals_index ? parameter[0, equals_index] : parameter)
            if name.size == 1 && (name[0] === 'q' || name[0] === 'Q')
              quality = equals_index ? quality_thousandths(trim(parameter[equals_index + 1..])) : 0
              media_type_parameters_end = Math.max(parameter_start - 1, 0) unless has_read_quality
              has_read_quality = true
            end
            parameter_start = parameter_end + 1
          end
          {quality, trim(parameters[0, media_type_parameters_end])}
        end

        # Reads a qvalue such as `0.5`, `.25` or `1` as thousandths, clamped
        # to 0 through 1000. Digits past the third decimal are ignored; any
        # other text makes the value 0.
        def self.quality_thousandths(value : Bytes) : Int32
          index = 0
          whole = 0
          digit_count = 0
          while index < value.size && (digit = value[index].unsafe_chr.to_i?)
            whole = Math.min(whole * 10 + digit, 1000)
            digit_count += 1
            index += 1
          end
          thousandths = 0
          if index < value.size && value[index] === '.'
            index += 1
            place = 100
            while index < value.size && (digit = value[index].unsafe_chr.to_i?)
              thousandths += digit * place
              place //= 10
              digit_count += 1
              index += 1
            end
          end
          return 0 unless index == value.size && digit_count > 0
          Math.min(whole * 1000 + thousandths, 1000)
        end

        # Strips spaces and tabs (HTTP's optional whitespace) from both ends.
        def self.trim(bytes : Bytes) : Bytes
          first = 0
          last = bytes.size
          while first < last && (bytes[first] === ' ' || bytes[first] === '\t')
            first += 1
          end
          while last > first && (bytes[last - 1] === ' ' || bytes[last - 1] === '\t')
            last -= 1
          end
          bytes[first, last - first]
        end

        private def self.same_ascii_text?(left : Bytes, right : Bytes) : Bool
          return false unless left.size == right.size
          left.size.times do |index|
            return false unless left[index].unsafe_chr.downcase == right[index].unsafe_chr.downcase
          end
          true
        end
      end
    end

    def set_response(body, status_code = 200, content_type = Content::TYPE[:html])
      if context.response.status_code == 200
        context.response.status_code = status_code
      else
        Log.error { "Setting response status_code would overwrite previous value" }
      end
      context.response.content_type = content_type
      context.content = body
    end

    private def extension_request_type
      path = request.path
      return unless path.includes?('.')

      # No `TYPE` key holds a dot, so only the text after the last dot can be one.
      path_ext = path.rpartition('.').last
      Content::TYPE[path_ext]?
    end

    private def accepts_request_type : String?
      accept = context.request.headers["Accept"]?
      accept unless accept.nil? || accept.empty?
    end

    private def requested_responses
      extension_request_type || accepts_request_type
    end

    protected def respond_with(status_code = 200, &block)
      content = with Content.new(requested_responses) yield
      if content.body
        set_response(body: content.body.to_s, status_code: status_code, content_type: content.type)
      else
        set_response(body: "Response Not Acceptable.", status_code: 406, content_type: Content::TYPE[:text])
      end
    end
  end
end
