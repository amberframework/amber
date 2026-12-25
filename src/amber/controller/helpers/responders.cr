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
      # header, read in place without allocating through
      # `Amber::Support::AcceptHeader`. Each slot is a declared format, in
      # declaration order.
      private struct Negotiation
        @specificity_by_slot = StaticArray(Int32, FORMAT_COUNT).new(Amber::Support::AcceptHeader::NO_MATCH)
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
          Amber::Support::AcceptHeader.each_media_range(accept) do |media_range, range_parameters, quality|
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
          range_rank = Amber::Support::AcceptHeader.range_rank(@specificity_by_slot[slot])
          current_range_rank = Amber::Support::AcceptHeader.range_rank(@specificity_by_slot[current])
          return range_rank > current_range_rank unless range_rank == current_range_rank
          @position_by_slot[slot] < @position_by_slot[current]
        end

        private def score(media_range : Bytes, range_parameters : Bytes, quality : Int32, position : Int32) : Nil
          slot = 0_u8
          while slot < @response_count
            id = Content.format_id_at(@response_order, slot)
            specificity = Amber::Support::AcceptHeader.specificity(media_range, range_parameters, MEDIA_TYPES[id].to_slice, MEDIA_TYPE_PARAMETERS[id].to_slice)
            if specificity > @specificity_by_slot[slot]
              @specificity_by_slot[slot] = specificity
              @quality_by_slot[slot] = quality
              @position_by_slot[slot] = position
            end
            slot &+= 1
          end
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

    # Answers with the block's format the request accepts most and with
    # *status_code*, or with 406 when the request accepts none of them.
    #
    # After a `halt!` or `redirect_to`, inside the block or before it, the
    # halt's status stands and *status_code* does not apply. A halt inside the
    # accepted format's block is the whole answer: its body and its `text/plain`
    # are sent, whatever the block returns. After a halt before or beside the
    # formats, the body is the accepted format's own result; when no format is
    # acceptable, the halt's body stands.
    #
    # A `set_response` after a halt in the same block replaces the halt's body
    # and type. A halt's status of 200 gives way to the status of
    # `set_response`; any other stays and logs an error, because the status of
    # `set_response` cannot apply.
    #
    # Returns the body, or an empty text when a halt gave none.
    #
    # Any other status than 200 that is already set, by `response.status_code=`,
    # `set_response` or a nested `respond_with`, stays as well and logs an
    # error, because *status_code* cannot apply.
    #
    # ```
    # respond_with do
    #   html { redirect_to "/login" }
    #   json { %({"redirect_url": "/login"}) }
    # end
    # ```
    # collar: none, Protected helper called from controller actions. respond_with_spec.cr drives the HTML-first and 406 cases, respond_with_halt_spec.cr a halt inside the block.
    protected def respond_with(status_code : Int32 = 200, &) : String
      extension = extension_request_type
      Amber::Support::AcceptHeader.vary_by_accept(context.response.headers) unless extension
      content = with Content.new(extension || accepts_request_type) yield
      # Runs the accepted format's block. A halt inside it is the whole answer.
      body = nil
      return context.content.to_s if context.halts_inside? { body = content.body }

      if context.halted?
        return context.content.to_s unless body
        context.response.content_type = content.type
        context.content = body.to_s
      elsif body
        set_response(body: body.to_s, status_code: status_code, content_type: content.type)
      else
        set_response(body: "Response Not Acceptable.", status_code: 406, content_type: Content::TYPE[:text])
      end
    end
  end
end
