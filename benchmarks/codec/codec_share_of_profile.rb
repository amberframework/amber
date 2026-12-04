#!/usr/bin/ruby
# Share of a profiled request's CPU spent decoding and encoding the body, from
# the Round 28 harness's folded perf stacks (inclusive: a collection started
# inside the decoder counts as decoding).
#
#   /usr/bin/ruby benchmarks/codec/codec_share_of_profile.rb CELL_DIR/pair*-profile/perf.folded
DECODE_FRAMES = /JSON::Parser|JSON::Lexer|JSON::PullParser|JSON::parse|CBOR::Reader|CBOR::decode_object/
ENCODE_FRAMES = /to_json|JSON::Builder|CBOR::encode|CBOR::write_json/

abort File.read(__FILE__).lines[1, 5].join if ARGV.empty?
ARGV.each do |path|
  total_samples = 0
  decode_samples = 0
  encode_samples = 0
  File.foreach(path) do |line|
    stack, _, count = line.rpartition(" ")
    samples = count.to_i
    total_samples += samples
    if stack.match?(DECODE_FRAMES)
      decode_samples += samples
    elsif stack.match?(ENCODE_FRAMES)
      encode_samples += samples
    end
  end
  next puts("#{path}: no samples") if total_samples.zero?
  printf("%s decode %.1f%% encode %.1f%%\n", path, 100.0 * decode_samples / total_samples, 100.0 * encode_samples / total_samples)
end
