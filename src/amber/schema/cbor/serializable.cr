module Amber::Schema::CBOR
  # Names a field's CBOR key (`key:`), leaves it out both ways
  # (`ignore: true`) or one way (`ignore_serialize: true`,
  # `ignore_deserialize: true`), or writes it as null when it is nil
  # (`emit_null: true`). A field's `JSON::Field` options apply too, so a
  # type that includes both serializable modules hides, renames and writes
  # the same fields in both formats: a field is left out when either
  # annotation leaves it out, and its key is the CBOR key, else the JSON key.
  annotation Field
  end

  # Decodes a type from CBOR and encodes it to CBOR field by field, the way
  # `JSON::Serializable` does for JSON, with no `JSON::Any` tree between.
  #
  # ```
  # struct GameUpdate
  #   include JSON::Serializable
  #   include Amber::Schema::CBOR::Serializable
  #
  #   getter room_code : String
  #   getter tick_number : Int64
  # end
  #
  # update = GameUpdate.from_cbor(cbor_bytes) # or from_cbor(io)
  # update.to_cbor                            # => Bytes
  # ```
  #
  # Decoding keeps every bound of `CBOR.decode_object`: the body, depth,
  # collection and text limits, the request's `max_document_body_bytes`,
  # UTF-8, finite floats, and duplicate keys (known or unknown) rejected.
  # Unknown keys are read, checked and skipped. A missing field that is
  # neither nilable nor defaulted raises `CBOR::DecodeError`.
  #
  # Encoding writes the fields in the same deterministic order as
  # `CBOR.encode` (shorter keys first, then bytewise), skips nil fields
  # as `JSON::Serializable` does (unless `emit_null` or the type's
  # `JSON::Serializable::Options(emit_nulls: true)` says to write them), and sizes its output exactly, so
  # `to_cbor` allocates the encoded bytes once.
  module Serializable
    macro included
      # :nodoc:
      def self.new(__cbor_reader reader : ::Amber::Schema::CBOR::Reader, initial : ::UInt8, depth : ::Int32)
        new_from_cbor_reader(reader, initial, depth)
      end

      private def self.new_from_cbor_reader(reader : ::Amber::Schema::CBOR::Reader, initial : ::UInt8, depth : ::Int32)
        instance = allocate
        instance.initialize(__cbor_reader: reader, initial: initial, depth: depth)
        ::GC.add_finalizer(instance) if instance.responds_to?(:finalize)
        instance
      end

      # Decodes one CBOR document from *io* into this type. With
      # *max_document_body_bytes*, a longer body raises
      # `Amber::Exceptions::ParameterLimitExceeded`.
      def self.from_cbor(io : ::IO, max_document_body_bytes : ::UInt32? = nil) : self
        ::Amber::Schema::CBOR.decode_typed(self, io, max_document_body_bytes)
      end

      # Decodes one CBOR document held in *bytes* into this type.
      def self.from_cbor(bytes : ::Bytes) : self
        from_cbor(::Amber::Schema::CBOR::ByteReader.new(bytes))
      end

      macro inherited
        # :nodoc:
        def self.new(__cbor_reader reader : ::Amber::Schema::CBOR::Reader, initial : ::UInt8, depth : ::Int32)
          new_from_cbor_reader(reader, initial, depth)
        end
      end

      # :nodoc:
      def initialize(*, __cbor_reader reader : ::Amber::Schema::CBOR::Reader, initial : ::UInt8, depth : ::Int32)
        {% verbatim do %}
          {% begin %}
            {% if @type < ::JSON::Serializable::Unmapped %}
              {% raise "Amber::Schema::CBOR::Serializable does not support JSON::Serializable::Unmapped (#{@type})" %}
            {% end %}
            {% properties = {} of Nil => Nil %}
            {% for ivar in @type.instance_vars %}
              {% ann = ivar.annotation(::Amber::Schema::CBOR::Field) %}
              {% json_ann = ivar.annotation(::JSON::Field) %}
              {% for option in [:converter, :root, :presence] %}
                {% if (ann && ann[option]) || (json_ann && json_ann[option]) %}
                  {% raise "Amber::Schema::CBOR::Serializable does not support the #{option.id} option (#{@type}##{ivar})" %}
                {% end %}
              {% end %}
              {% is_ignored = (ann && (ann[:ignore] || ann[:ignore_deserialize])) || (json_ann && (json_ann[:ignore] || json_ann[:ignore_deserialize])) %}
              {% unless is_ignored %}
                {%
                  properties[ivar.id] = {
                    key:         ((ann && ann[:key]) || (json_ann && json_ann[:key]) || ivar).id.stringify,
                    has_default: ivar.has_default_value?,
                    nilable:     ivar.type.nilable?,
                  }
                %}
              {% end %}
            {% end %}

            {% for name, value in properties %}
              %var{name} = uninitialized ::Union(typeof(@{{ name }}))
              %found{name} = false
              %seen{name} = false
            {% end %}

            %count = reader.read_map_size_after(initial)
            # Keys up to 64 bytes are read into this stack buffer and matched
            # against the field names without building a String.
            %key_buffer = uninitialized ::StaticArray(::UInt8, 64)
            %set_of_unknown_keys = nil.as(::Set(::String)?)
            %count.times do
              %key_length = reader.read_text_length_after(reader.read_initial_byte)
              %long_key = nil.as(::String?)
              if %key_length <= 64
                %key = %key_buffer.to_slice[0, %key_length]
                reader.read_text_bytes(%key)
              else
                # Read in chunks as it arrives, as the tree reader reads a long text.
                %long_key = reader.read_counted_text(%key_length)
                %key = %long_key.to_slice
              end

              if false
              {% for name, value in properties %}
              elsif %key == {{ value[:key] }}.to_slice
                if %seen{name}
                  raise ::Amber::Schema::CBOR::DecodeError.new("duplicate map key '{{ value[:key].id }}'")
                end
                %seen{name} = true
                %value_initial = reader.read_initial_byte
                {% if value[:has_default] && !value[:nilable] %}
                  # A null keeps the field's default, as in JSON::Serializable.
                  unless %value_initial == ::Amber::Schema::CBOR::NULL_BYTE
                    %var{name} = ::Amber::Schema::CBOR.read_typed(reader, ::Union(typeof(@{{ name }})), %value_initial, depth + 1)
                    %found{name} = true
                  end
                {% else %}
                  %var{name} = ::Amber::Schema::CBOR.read_typed(reader, ::Union(typeof(@{{ name }})), %value_initial, depth + 1)
                  %found{name} = true
                {% end %}
              {% end %}
              else
                %unknown_key = %long_key || reader.text_from(%key)
                {% if @type < ::JSON::Serializable::Strict || @type < ::Amber::Schema::CBOR::Serializable::Strict %}
                  raise ::Amber::Schema::CBOR::DecodeError.new("unknown key '#{%unknown_key}'")
                {% end %}
                %unknown_keys = (%set_of_unknown_keys ||= ::Set(::String).new)
                unless %unknown_keys.add?(%unknown_key)
                  raise ::Amber::Schema::CBOR::DecodeError.new("duplicate map key '#{%unknown_key}'")
                end
                reader.read_json(depth + 1)
              end
            end

            {% for name, value in properties %}
              if %found{name}
                @{{ name }} = %var{name}
              else
                {% unless value[:has_default] || value[:nilable] %}
                  raise ::Amber::Schema::CBOR::DecodeError.new("missing field '{{ value[:key].id }}'")
                {% end %}
              end
            {% end %}
          {% end %}
        {% end %}
        after_initialize
      end
    end

    # Rejects any key the type does not declare, as
    # `JSON::Serializable::Strict` does for JSON (a type that includes that
    # module is strict in CBOR too).
    module Strict
    end

    # Runs after every field is read, as `JSON::Serializable#after_initialize`
    # does; a type overrides it to check the decoded value.
    protected def after_initialize
    end

    # Expands, inside `to_cbor(io)` or `cbor_size`, the one field list both
    # use, so the size always matches the bytes written. A field is left
    # out when its CBOR or JSON annotation says `ignore: true` or
    # `ignore_serialize: true`; any other `ignore_serialize` expression is
    # evaluated at run time, as `JSON::Serializable` does. A nil field is
    # written as null when its own `emit_null` (CBOR's, else JSON's) says
    # so, else when the type's `JSON::Serializable::Options(emit_nulls:)`
    # does, and left out otherwise.
    private macro __cbor_encode(io)
      {% begin %}
        {% options = @type.annotation(::JSON::Serializable::Options) %}
        {% type_emits_nulls = options && options[:emit_nulls] ? true : false %}
        {% list_of_fields = [] of Nil %}
        {% for ivar in @type.instance_vars %}
          {% ann = ivar.annotation(::Amber::Schema::CBOR::Field) %}
          {% json_ann = ivar.annotation(::JSON::Field) %}
          {% for option in [:converter, :root, :presence] %}
            {% if (ann && ann[option]) || (json_ann && json_ann[option]) %}
              {% raise "Amber::Schema::CBOR::Serializable does not support the #{option.id} option (#{@type}##{ivar})" %}
            {% end %}
          {% end %}
          {% list_of_conditions = [] of Nil %}
          {% is_left_out = false %}
          {% for field_annotation in [ann, json_ann] %}
            {% if field_annotation %}
              {% is_left_out = true if field_annotation[:ignore] %}
              {% condition = field_annotation[:ignore_serialize] %}
              {% if condition == true %}
                {% is_left_out = true %}
              {% elsif condition != nil && condition != false %}
                {% list_of_conditions << condition %}
              {% end %}
            {% end %}
          {% end %}
          {% unless is_left_out %}
            {% key = ((ann && ann[:key]) || (json_ann && json_ann[:key]) || ivar).id.stringify %}
            {% raise "Amber::Schema::CBOR::Serializable keys are printable ASCII; #{@type}'s key #{key} is not" unless key =~ /\A[ -~]*\z/ %}
            {% raise "Amber::Schema::CBOR::Serializable keys are at most 999 bytes; #{@type}'s key #{key} is longer" if key.size > 999 %}
            {% if ann && ann[:emit_null] != nil %}
              {% writes_null = ann[:emit_null] ? true : false %}
            {% elsif json_ann && json_ann[:emit_null] != nil %}
              {% writes_null = json_ann[:emit_null] ? true : false %}
            {% else %}
              {% writes_null = type_emits_nulls %}
            {% end %}
            {% list_of_fields << {ivar.id, key, ivar.type.nilable? && !writes_null, list_of_conditions} %}
          {% end %}
        {% end %}
        {% list_of_fields = list_of_fields.sort_by { |field| (field[1].size < 10 ? "00" : (field[1].size < 100 ? "0" : "")) + field[1].size.stringify + ":" + field[1] } %}

        %count = 0
        %total = 0
        {% for field in list_of_fields %}
          %value{field[0]} = @{{ field[0] }}
          %included{field[0]} = true
          {% for condition in field[3] %}
            %included{field[0]} = false if {{ condition }}
          {% end %}
          {% if field[2] %}
            %included{field[0]} = false if %value{field[0]}.nil?
          {% end %}
          if %included{field[0]}
            %count += 1
            {% if io %}
            {% else %}
              %total += ::Amber::Schema::CBOR.text_size({{ field[1] }}) + ::Amber::Schema::CBOR.typed_size(%value{field[0]})
            {% end %}
          end
        {% end %}

        {% if io %}
          ::Amber::Schema::CBOR.write_head({{ io }}, 5_u8, %count.to_u64)
          {% for field in list_of_fields %}
            if %included{field[0]}
              ::Amber::Schema::CBOR.write_text({{ io }}, {{ field[1] }})
              ::Amber::Schema::CBOR.write_typed({{ io }}, %value{field[0]})
            end
          {% end %}
        {% else %}
          %total + ::Amber::Schema::CBOR.head_size(%count.to_u64)
        {% end %}
      {% end %}
    end

    # Writes this value's CBOR to *io*.
    def to_cbor(io : IO) : Nil
      __cbor_encode(io)
    end

    # The number of bytes `to_cbor` writes.
    def cbor_size : Int32
      __cbor_encode(nil)
    end

    # Encodes this value as CBOR into a buffer of exactly its size. A
    # runtime `ignore_serialize` expression is evaluated twice (to size,
    # then to write) and must give the same answer both times; when it does
    # not, this raises rather than return a short or padded document.
    def to_cbor : Bytes
      bytes = Bytes.new(cbor_size)
      writer = ::Amber::Schema::CBOR::ByteWriter.new(bytes)
      to_cbor(writer)
      raise IO::Error.new("CBOR output did not fill its sized buffer") unless writer.filled?
      bytes
    end
  end

  # Decodes one CBOR document from *io* into *type*. With
  # *max_document_body_bytes*, a longer body raises
  # `Amber::Exceptions::ParameterLimitExceeded`.
  # A fault in the client's bytes, or a body that cannot be read (see
  # `Amber::Support::RefusedBody`), raises `DecodeError`. Any other error, such
  # as one from the type's own `after_initialize`, is raised as it is.
  # `HTTP::Server::ClientError` goes through untouched (see
  # `Amber::Pipe::Error#call`).
  def decode_typed(type : T.class, io : IO, max_document_body_bytes : UInt32? = nil) : T forall T
    body = Amber::Router::Parsers::BoundedIO.new(io, UInt64::MAX, "max_document_body_bytes")
    BufferedBody.read(body) do |buffered_body|
      reader = Reader.new(buffered_body, document_limit: max_document_body_bytes)
      value = read_typed(reader, T, reader.read_initial_byte, 0)
      reader.finish!
      value
    end
  rescue ex
    # Only what reading the body raised can be the client's; the type's own
    # `after_initialize` runs in here too.
    raise ex unless body && ex.same?(body.failure_behind(ex)) && Amber::Support::RefusedBody.read_failure?(ex, io)
    raise DecodeError.new(Amber::Support::RefusedBody.text_for_client(Amber::Support::RefusedBody::UNREADABLE, ex))
  end
end
