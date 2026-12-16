module Amber::Schema::CBOR
  # Reads one value of *type* whose initial byte, *initial*, was already
  # read, with the same bounds and rejections as `Reader#read_json`.
  #
  # Supported types: `String`, `Bool`, `Nil`, every `Int` and `Float`,
  # `JSON::Any`, `Array(T)`, `Hash(String, T)`, a nilable union of one of
  # these (`T?`), and any type that includes `CBOR::Serializable`.
  def read_typed(reader : Reader, type : T.class, initial : UInt8, depth : Int32) forall T
    raise DecodeError.new("nesting exceeds #{MAX_DEPTH}") if depth > MAX_DEPTH
    initial, depth = reader.untagged(initial, depth)
    {% if T == Nil %}
      raise DecodeError.new("expected null") unless initial == NULL_BYTE
      nil
    {% elsif T.union? %}
      {% list_of_present_types = T.union_types.reject { |member| member == Nil } %}
      {% unless T.nilable? && list_of_present_types.size == 1 %}
        {% raise "Amber::Schema::CBOR decodes a union only when it is one type or Nil, not #{T}" %}
      {% end %}
      initial == NULL_BYTE ? nil : read_typed(reader, {{list_of_present_types[0]}}, initial, depth)
    {% elsif T == String %}
      reader.read_text_after(initial)
    {% elsif T == Bool %}
      reader.read_bool_after(initial)
    {% elsif T == Int128 || T == UInt128 %}
      {% raise "Amber::Schema::CBOR carries integers up to 64 bits; #{T} is wider" %}
    {% elsif T == Int64 %}
      reader.read_int_after(initial)
    {% elsif T == UInt64 %}
      reader.read_unsigned_after(initial)
    {% elsif T < Int %}
      integer = reader.read_int_after(initial)
      unless {{T}}::MIN <= integer <= {{T}}::MAX
        raise DecodeError.new("integer exceeds {{T}}")
      end
      {{T}}.new(integer)
    {% elsif T == Float64 %}
      reader.read_float_after(initial)
    {% elsif T == Float32 %}
      # A finite number outside the Float32 range is the client's fault;
      # `Float64#to_f32` would raise `OverflowError` for it.
      float = reader.read_float_after(initial)
      raise DecodeError.new("number exceeds Float32") unless Float32::MIN <= float <= Float32::MAX
      float.to_f32
    {% elsif T == JSON::Any %}
      reader.read_json_after(initial, depth)
    {% elsif T < Array %}
      count = reader.read_array_size_after(initial)
      # Grown as elements arrive, not reserved from the declared count.
      list_of_values = {{T}}.new
      count.times do
        list_of_values << read_typed(reader, {{T.type_vars[0]}}, reader.read_initial_byte, depth + 1)
      end
      list_of_values
    {% elsif T < Hash %}
      {% unless T.type_vars[0] == String %}
        {% raise "Amber::Schema::CBOR decodes maps with String keys only, not #{T}" %}
      {% end %}
      count = reader.read_map_size_after(initial)
      map = {{T}}.new
      count.times do
        key = reader.read_map_key
        raise DecodeError.new("duplicate map key '#{key}'") if map.has_key?(key)
        map[key] = read_typed(reader, {{T.type_vars[1]}}, reader.read_initial_byte, depth + 1)
      end
      map
    {% elsif T < ::Amber::Schema::CBOR::Serializable %}
      {{T}}.new(__cbor_reader: reader, initial: initial, depth: depth)
    {% else %}
      {% raise "Amber::Schema::CBOR cannot decode #{T}; include Amber::Schema::CBOR::Serializable in it or use a supported type" %}
    {% end %}
  end

  # :nodoc:
  # Writes *value* as CBOR, the typed counterpart of `write_json`: an
  # overload per supported type, each writing exactly `typed_size(value)`
  # bytes.
  def write_typed(io : IO, value : Int128 | UInt128) : Nil
    {% raise "Amber::Schema::CBOR carries integers up to 64 bits; Int128 and UInt128 are wider" %}
  end

  # :nodoc:
  def write_typed(io : IO, value : Nil) : Nil
    io.write_byte(NULL_BYTE)
  end

  # :nodoc:
  def write_typed(io : IO, value : Bool) : Nil
    io.write_byte(value ? TRUE_BYTE : FALSE_BYTE)
  end

  # :nodoc:
  def write_typed(io : IO, value : Int) : Nil
    if value >= 0
      write_head(io, 0_u8, value.to_u64)
    else
      write_head(io, 1_u8, (-1_i128 - value.to_i128).to_u64)
    end
  end

  # :nodoc:
  # The typed and tree encoders share the shortest exact representation.
  def write_typed(io : IO, value : Float32 | Float64) : Nil
    write_float(io, value)
  end

  # :nodoc:
  def write_typed(io : IO, value : String) : Nil
    write_text(io, value)
  end

  # :nodoc:
  def write_typed(io : IO, value : JSON::Any) : Nil
    write_json(io, value)
  end

  # :nodoc:
  def write_typed(io : IO, value : Array) : Nil
    write_head(io, 4_u8, value.size.to_u64)
    value.each { |item| write_typed(io, item) }
  end

  # :nodoc:
  def write_typed(io : IO, value : Hash(String, V)) : Nil forall V
    write_head(io, 5_u8, value.size.to_u64)
    each_key_in_canonical_order(value) do |key|
      write_text(io, key)
      write_typed(io, value[key])
    end
  end

  # :nodoc:
  def write_typed(io : IO, value : Serializable) : Nil
    value.to_cbor(io)
  end

  # :nodoc:
  def typed_size(value : Int128 | UInt128) : Int32
    {% raise "Amber::Schema::CBOR carries integers up to 64 bits; Int128 and UInt128 are wider" %}
  end

  # :nodoc:
  # The number of bytes `write_typed` writes for *value*.
  def typed_size(value : Nil | Bool) : Int32
    1
  end

  # :nodoc:
  def typed_size(value : Int) : Int32
    head_size(value >= 0 ? value.to_u64 : (-1_i128 - value.to_i128).to_u64)
  end

  # :nodoc:
  def typed_size(value : Float32 | Float64) : UInt8
    float_size(value)
  end

  # :nodoc:
  def typed_size(value : String) : Int32
    text_size(value)
  end

  # :nodoc:
  def typed_size(value : JSON::Any) : Int32
    encoded_size(value)
  end

  # :nodoc:
  def typed_size(value : Array) : Int32
    value.sum(head_size(value.size.to_u64)) { |item| typed_size(item) }
  end

  # :nodoc:
  def typed_size(value : Hash(String, V)) : Int32 forall V
    total = head_size(value.size.to_u64)
    value.each { |key, item| total += text_size(key) + typed_size(item) }
    total
  end

  # :nodoc:
  def typed_size(value : Serializable) : Int32
    value.cbor_size
  end
end
