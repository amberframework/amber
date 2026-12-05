# AC4 (vault plans/amber-capacity-2026-12-03/PLAN.md section 7): encode and
# decode cost of JSON against CBOR for three message sizes, on whatever
# machine runs it (the $4 droplet, a Mac, or the game kit's wasm32 build in a
# browser). It prints one JSON object per line: an `environment` line, then
# one `measurement` line per message and operation, then a `done` line.
#
#   crystal-alpha build --release benchmarks/codec/cbor_json_codec_bench.cr -o bin/codec_bench
#   bin/codec_bench --place=macos-arm64 [--sample-seconds=0.25] [--samples=7]
#
# Operations, each on the same message:
#   json_decode_tree   JSON.parse into JSON::Any (Amber's schema parser path for JSON bodies)
#   json_decode_typed  T.from_json into a JSON::Serializable struct (the house rule's path)
#   cbor_decode_tree   Amber::Schema::CBOR.decode_object (Amber's path for CBOR bodies)
#   json_encode_tree   JSON::Any#to_json
#   json_encode_typed  T#to_json from the struct
#   cbor_encode_tree   Amber::Schema::CBOR.encode (deterministic map order)
#   cbor_decode_typed  T.from_cbor into an Amber::Schema::CBOR::Serializable struct (AC7)
#   cbor_encode_typed  T#to_cbor from the struct (AC7)
require "json"
# Amber::Schema::CBOR rescues HTTP::Server::ClientError (a body read past its deadline), so the
# standard library's HTTP server comes first.
require "http/server"
require "../../src/amber/exceptions/exceptions"
require "../../src/amber/schema/errors"
require "../../src/amber/schema/cbor"
require "./codec_messages"

module Amber::Benchmarks::Codec
  # One measured operation: repeated samples of a calibrated batch.
  struct OperationMeasurement
    getter list_of_ns_per_operation : Array(Float64)
    getter allocated_bytes_per_operation : Float64
    getter iterations_per_sample : Int32

    def initialize(@list_of_ns_per_operation, @allocated_bytes_per_operation, @iterations_per_sample)
    end

    def median_ns_per_operation : Float64
      sorted = list_of_ns_per_operation.sort
      middle = sorted.size // 2
      sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    end
  end

  # Runs one operation in batches: grows the batch until it takes at least
  # *sample_seconds*, then times *sample_count* batches of that size. The
  # block answers a number folded into `checksum`, so the work cannot be
  # optimized away.
  class MeasureOperationCost
    getter checksum : Int64 = 0_i64

    def initialize(@sample_seconds : Float64, @sample_count : Int32, @operation : -> Int32)
    end

    def perform : OperationMeasurement
      iterations = calibrated_iterations
      list_of_ns = Array(Float64).new(@sample_count)
      allocated_bytes = 0.0
      @sample_count.times do
        allocated_before = GC.stats.total_bytes
        started = Time.instant
        iterations.times { @checksum &+= @operation.call }
        list_of_ns << (Time.instant - started).total_nanoseconds / iterations
        allocated_bytes += bytes_allocated_between(allocated_before, GC.stats.total_bytes)
      end
      OperationMeasurement.new(list_of_ns, allocated_bytes / (iterations.to_i64 * @sample_count), iterations)
    end

    # The collector's running byte count is a machine word: on wasm32 it wraps
    # past 4 GiB, so one sample's growth is taken modulo the word size. A
    # single sample allocates far less than 4 GiB.
    private def bytes_allocated_between(before : UInt64, after : UInt64) : Float64
      {% if flag?(:bits32) %}
        (after.to_u32! &- before.to_u32!).to_f64
      {% else %}
        (after &- before).to_f64
      {% end %}
    end

    private def calibrated_iterations : Int32
      iterations = 1
      loop do
        started = Time.instant
        iterations.times { @checksum &+= @operation.call }
        elapsed = (Time.instant - started).total_seconds
        return iterations if elapsed >= @sample_seconds || iterations >= 1 << 26
        grown = elapsed > 0 ? (iterations * @sample_seconds / elapsed * 1.1).ceil.to_i64 : iterations.to_i64 * 10
        iterations = grown.clamp(iterations.to_i64 * 2, 1_i64 << 26).to_i32
      end
    end
  end

  class CodecMismatch < Exception
  end

  # Measures every operation for one message and prints a line per operation.
  class MeasureCodecCostOfMessage(T)
    def initialize(@message_name : String, @typed_message : T, @place : String, @sample_seconds : Float64,
                   @sample_count : Int32, @output : IO)
    end

    def perform : Int64
      typed_message = @typed_message
      json_text = typed_message.to_json
      tree = JSON.parse(json_text).as_h
      cbor_bytes = Amber::Schema::CBOR.encode(tree)
      confirm_round_trips!(json_text, tree, cbor_bytes)
      print_message(json_text, cbor_bytes)

      list_of_operations = [
        {"json_decode_tree", -> { JSON.parse(json_text).size }},
        {"json_decode_typed", -> { T.from_json(json_text).hash.to_i32! }},
        {"cbor_decode_tree", -> { Amber::Schema::CBOR.decode_object(IO::Memory.new(cbor_bytes, false)).size }},
        {"cbor_decode_typed", -> { T.from_cbor(IO::Memory.new(cbor_bytes, false)).hash.to_i32! }},
        {"json_encode_tree", -> { tree.to_json.bytesize }},
        {"json_encode_typed", -> { typed_message.to_json.bytesize }},
        {"cbor_encode_tree", -> { Amber::Schema::CBOR.encode(tree).size }},
        {"cbor_encode_typed", -> { typed_message.to_cbor.size }},
      ]
      checksum = 0_i64
      list_of_operations.each do |operation_name, operation|
        measure = MeasureOperationCost.new(@sample_seconds, @sample_count, operation)
        measurement = measure.perform
        checksum &+= measure.checksum
        print_measurement(operation_name, measurement, json_text.bytesize, cbor_bytes.size)
      end
      checksum
    end

    private def confirm_round_trips!(json_text : String, tree : Hash(String, JSON::Any), cbor_bytes : Bytes) : Nil
      from_cbor = Amber::Schema::CBOR.decode_object(IO::Memory.new(cbor_bytes))
      raise CodecMismatch.new("#{@message_name}: CBOR round trip changed the tree") unless from_cbor == tree
      raise CodecMismatch.new("#{@message_name}: typed JSON round trip changed the text") unless T.from_json(json_text).to_json == json_text
      raise CodecMismatch.new("#{@message_name}: tree JSON round trip changed the tree") unless JSON.parse(tree.to_json).as_h == tree
      raise CodecMismatch.new("#{@message_name}: typed CBOR encode differs from the tree's") unless @typed_message.to_cbor == cbor_bytes
      raise CodecMismatch.new("#{@message_name}: typed CBOR round trip changed the text") unless T.from_cbor(cbor_bytes).to_json == json_text
    end

    # The exact message, so a reader can check the bytes and the browser page
    # can time the JavaScript engine's own JSON on the same text.
    private def print_message(json_text : String, cbor_bytes : Bytes) : Nil
      line = JSON.build do |json|
        json.object do
          json.field "line", "message"
          json.field "place", @place
          json.field "message", @message_name
          json.field "json_text", json_text
          json.field "cbor_hex", cbor_bytes.hexstring
        end
      end
      @output.puts line
      @output.flush
    end

    private def print_measurement(operation_name : String, measurement : OperationMeasurement, json_bytes : Int32, cbor_bytes : Int32) : Nil
      line = JSON.build do |json|
        json.object do
          json.field "line", "measurement"
          json.field "place", @place
          json.field "message", @message_name
          json.field "operation", operation_name
          json.field "json_bytes", json_bytes
          json.field "cbor_bytes", cbor_bytes
          json.field "iterations_per_sample", measurement.iterations_per_sample
          json.field "median_ns_per_operation", measurement.median_ns_per_operation.round(1)
          json.field "list_of_ns_per_operation", measurement.list_of_ns_per_operation.map(&.round(1))
          json.field "allocated_bytes_per_operation", measurement.allocated_bytes_per_operation.round(1)
        end
      end
      @output.puts line
      @output.flush
    end
  end

  # The whole run: an environment line, then each message in turn.
  class RunCodecBenchmark
    def initialize(@place : String, @sample_seconds : Float64, @sample_count : Int32, @output : IO)
    end

    def perform : Nil
      print_environment
      checksum = 0_i64
      checksum &+= MeasureCodecCostOfMessage.new("game_update_200b", Codec.game_update, @place, @sample_seconds, @sample_count, @output).perform
      checksum &+= MeasureCodecCostOfMessage.new("record_2kb", Codec.pet_record, @place, @sample_seconds, @sample_count, @output).perform
      checksum &+= MeasureCodecCostOfMessage.new("list_50kb", Codec.pet_summary_page, @place, @sample_seconds, @sample_count, @output).perform
      @output.puts({"line" => "done", "place" => @place, "checksum" => checksum}.to_json)
      @output.flush
    end

    private def print_environment : Nil
      line = JSON.build do |json|
        json.object do
          json.field "line", "environment"
          json.field "place", @place
          json.field "crystal_version", Crystal::VERSION
          json.field "llvm_version", Crystal::LLVM_VERSION
          json.field "operating_system", {{ flag?(:wasm32) ? "wasi" : (flag?(:darwin) ? "darwin" : (flag?(:linux) ? "linux" : "other")) }}
          json.field "architecture", {{ flag?(:aarch64) ? "aarch64" : (flag?(:x86_64) ? "x86_64" : (flag?(:wasm32) ? "wasm32" : "other")) }}
          json.field "is_release_build", {{ flag?(:release) }}
          json.field "sample_seconds", @sample_seconds
          json.field "samples", @sample_count
          json.field "started_at", Time.utc.to_rfc3339
        end
      end
      @output.puts line
      @output.flush
    end
  end
end

place = "unnamed"
sample_seconds = 0.25
sample_count = 7
ARGV.each do |argument|
  if value = argument.lchop?("--place=")
    place = value
  elsif value = argument.lchop?("--sample-seconds=")
    sample_seconds = value.to_f64
  elsif value = argument.lchop?("--samples=")
    sample_count = value.to_i32
  end
end
Amber::Benchmarks::Codec::RunCodecBenchmark.new(place, sample_seconds, sample_count, STDOUT).perform
