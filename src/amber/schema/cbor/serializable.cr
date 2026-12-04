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
      def self.new(__cbor_reader reader : ::Amber::Schema::CBOR::Reader, initial : UInt8, depth : Int32)
        new_from_cbor_reader(reader, initial, depth)
      end

      private def self.new_from_cbor_reader(reader : ::Amber::Schema::CBOR::Reader, initial : UInt8, depth : Int32)
        instance = allocate
        instance.initialize(__cbor_reader: reader, initial: initial, depth: depth)
        ::GC.add_finalizer(instance) if instance.responds_to?(:finalize)
        instance
      end

      # Decodes one CBOR document from *io* into this type. With
      # *max_document_body_bytes*, a longer body raises
      # `Amber::Exceptions::ParameterLimitExceeded`.
      def self.from_cbor(io : IO, max_document_body_bytes : Int32? = nil) : self
        ::Amber::Schema::CBOR.decode_typed(self, io, max_document_body_bytes)
      end

      def self.from_cbor(bytes : Bytes) : self
        from_cbor(::Amber::Schema::CBOR::ByteReader.new(bytes))
      end

      macro inherited
        def self.new(__cbor_reader reader : ::Amber::Schema::CBOR::Reader, initial : UInt8, depth : Int32)
          new_from_cbor_reader(reader, initial, depth)
        end
      end

      def initialize(*, __cbor_reader reader : ::Amber::Schema::CBOR::Reader, initial : UInt8, depth : Int32)
        {% verbatim do %}
          {% begin %}
            {% if @type < ::JSON::Serializable::Unmapped %}
              {% raise "Amber::Schema::CBOR::Serializable does not support JSON::Serializable::Unmapped ()" %}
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
            %key_buffer = uninitialized StaticArray(UInt8, 64)
            %set_of_unknown_keys = nil.as(Set(String)?)
            %count.times do
              %key_length = reader.read_text_length_after(reader.read_initial_byte)
              %long_key = nil.as(String?)
              if %key_length <= 64
                %key = %key_buffer.to_slice[0, %key_length]
                reader.read_text_bytes(%key)
              else
                %long_key_bytes = Bytes.new(%key_length)
                reader.read_text_bytes(%long_key_bytes)
                %long_key = reader.text_from(%long_key_bytes)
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
                %unknown_keys = (%set_of_unknown_keys ||= Set(String).new)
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

    # Writes this value's CBOR to *io*.
    def to_cbor(io : IO) : Nil
      {% begin %}
        {% emits_nulls = (options = @type.annotation(::JSON::Serializable::Options)) && options[:emit_nulls] %}
        {% list_of_fields = [] of Nil %}
        {% for ivar in @type.instance_vars %}
          {% ann = ivar.annotation(::Amber::Schema::CBOR::Field) %}
          {% json_ann = ivar.annotation(::JSON::Field) %}
          {% for option in [:converter, :root, :presence] %}
            {% if (ann && ann[option]) || (json_ann && json_ann[option]) %}
              {% raise "Amber::Schema::CBOR::Serializable does not support the #{option.id} option (#{@type}##{ivar})" %}
            {% end %}
          {% end %}
          {% unless (ann && (ann[:ignore] || ann[:ignore_serialize])) || (json_ann && (json_ann[:ignore] || json_ann[:ignore_serialize])) %}
            {% key = ((ann && ann[:key]) || (json_ann && json_ann[:key]) || ivar).id.stringify %}
            {% raise "Amber::Schema::CBOR::Serializable keys are printable ASCII; #{@type}'s key #{key} is not" unless key =~ /\A[ -~]*\z/ %}
            {% raise "Amber::Schema::CBOR::Serializable keys are at most 999 bytes; #{@type}'s key #{key} is longer" if key.size > 999 %}
            {% writes_null = emits_nulls || (ann && ann[:emit_null]) || (json_ann && json_ann[:emit_null]) %}
            {% list_of_fields << {ivar.id, key, ivar.type.nilable? && !writes_null} %}
          {% end %}
        {% end %}
        {% list_of_fields = list_of_fields.sort_by { |field| (field[1].size < 10 ? "00" : (field[1].size < 100 ? "0" : "")) + field[1].size.stringify + ":" + field[1] } %}

        %count = 0
        {% for field in list_of_fields %}
          {% if field[2] %}
            %count += 1 unless @{{ field[0] }}.nil?
          {% else %}
            %count += 1
          {% end %}
        {% end %}
        ::Amber::Schema::CBOR.write_head(io, 5_u8, %count.to_u64)
        {% for field in list_of_fields %}
          {% if field[2] %}
            unless (%value{field[0]} = @{{ field[0] }}).nil?
              ::Amber::Schema::CBOR.write_text(io, {{ field[1] }})
              ::Amber::Schema::CBOR.write_typed(io, %value{field[0]})
            end
          {% else %}
            ::Amber::Schema::CBOR.write_text(io, {{ field[1] }})
            ::Amber::Schema::CBOR.write_typed(io, @{{ field[0] }})
          {% end %}
        {% end %}
      {% end %}
    end

    # The number of bytes `to_cbor` writes.
    def cbor_size : Int32
      {% begin %}
        {% emits_nulls = (options = @type.annotation(::JSON::Serializable::Options)) && options[:emit_nulls] %}
        {% list_of_fields = [] of Nil %}
        {% for ivar in @type.instance_vars %}
          {% ann = ivar.annotation(::Amber::Schema::CBOR::Field) %}
          {% json_ann = ivar.annotation(::JSON::Field) %}
          {% for option in [:converter, :root, :presence] %}
            {% if (ann && ann[option]) || (json_ann && json_ann[option]) %}
              {% raise "Amber::Schema::CBOR::Serializable does not support the #{option.id} option (#{@type}##{ivar})" %}
            {% end %}
          {% end %}
          {% unless (ann && (ann[:ignore] || ann[:ignore_serialize])) || (json_ann && (json_ann[:ignore] || json_ann[:ignore_serialize])) %}
            {% key = ((ann && ann[:key]) || (json_ann && json_ann[:key]) || ivar).id.stringify %}
            {% raise "Amber::Schema::CBOR::Serializable keys are printable ASCII; #{@type}'s key #{key} is not" unless key =~ /\A[ -~]*\z/ %}
            {% raise "Amber::Schema::CBOR::Serializable keys are at most 999 bytes; #{@type}'s key #{key} is longer" if key.size > 999 %}
            {% writes_null = emits_nulls || (ann && ann[:emit_null]) || (json_ann && json_ann[:emit_null]) %}
            {% list_of_fields << {ivar.id, key, ivar.type.nilable? && !writes_null} %}
          {% end %}
        {% end %}
        {% list_of_fields = list_of_fields.sort_by { |field| (field[1].size < 10 ? "00" : (field[1].size < 100 ? "0" : "")) + field[1].size.stringify + ":" + field[1] } %}
        %total = 0
        %count = 0
        {% for field in list_of_fields %}
          {% if field[2] %}
            unless (%value{field[0]} = @{{ field[0] }}).nil?
              %count += 1
              %total += ::Amber::Schema::CBOR.text_size({{ field[1] }}) + ::Amber::Schema::CBOR.typed_size(%value{field[0]})
            end
          {% else %}
            %count += 1
            %total += ::Amber::Schema::CBOR.text_size({{ field[1] }}) + ::Amber::Schema::CBOR.typed_size(@{{ field[0] }})
          {% end %}
        {% end %}
        %total + ::Amber::Schema::CBOR.head_size(%count.to_u64)
      {% end %}
    end

    # Encodes this value as CBOR into a buffer of exactly its size.
    def to_cbor : Bytes
      bytes = Bytes.new(cbor_size)
      to_cbor(::Amber::Schema::CBOR::ByteWriter.new(bytes))
      bytes
    end
  end

  # Decodes one CBOR document from *io* into *type*. With
  # *max_document_body_bytes*, a longer body raises
  # `Amber::Exceptions::ParameterLimitExceeded`.
  def decode_typed(type : T.class, io : IO, max_document_body_bytes : Int32? = nil) : T forall T
    reader = Reader.new(io, document_limit: max_document_body_bytes)
    value = read_typed(reader, T, reader.read_initial_byte, 0)
    reader.finish!
    value
  rescue ex : DecodeError | Amber::Exceptions::ParameterLimitExceeded
    raise ex
  rescue ex
    raise DecodeError.new(ex.message || "malformed document")
  end
end
