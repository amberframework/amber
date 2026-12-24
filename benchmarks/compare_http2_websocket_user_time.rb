#!/usr/bin/env ruby
# Compares the server user time per WebSocket message over HTTP/2 of two
# builds of benchmarks/http2_websocket_user_time.cr, one from each commit.
#
#   ruby benchmarks/compare_http2_websocket_user_time.rb BEFORE AFTER [pairs] [arguments of "drive"...]
#   ruby benchmarks/compare_http2_websocket_user_time.rb ./before ./after 10 tls echo 800 300 36
#
# A pair is one run of each build, one right after the other; which goes
# first alternates from pair to pair, so a drift of the machine cancels out.
# BEFORE drives every run, so only the server differs. Prints every run,
# then the means, the mean of the pairs' differences with its 95% confidence
# interval (Student's t), and the range of each. Give one build twice to see
# what the machine alone makes of it.
require "open3"

# The two-sided 95% points of Student's t for 1 to 30 degrees of freedom.
T_95 = [12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228, 2.201, 2.179, 2.160, 2.145, 2.131,
        2.120, 2.110, 2.101, 2.093, 2.086, 2.080, 2.074, 2.069, 2.064, 2.060, 2.056, 2.052, 2.048, 2.045, 2.042].freeze

before, after, pairs, *drive_arguments = ARGV
abort "usage: compare_http2_websocket_user_time.rb BEFORE AFTER [pairs] [drive arguments...]" unless before && after
pairs = Integer(pairs || 10)
abort "pairs must be 2 to 31" unless pairs.between?(2, 31)

def mean(values)
  values.sum / values.size
end

def interval(values)
  middle = mean(values)
  deviation = Math.sqrt(values.sum { |value| (value - middle)**2 } / (values.size - 1))
  T_95[values.size - 2] * deviation / Math.sqrt(values.size)
end

figures = { "before" => [], "after" => [] }
programs = { "before" => before, "after" => after }
pairs.times do |index|
  order = index.even? ? %w[before after] : %w[after before]
  order.each do |build|
    output, status = Open3.capture2(before, "drive", programs[build], *drive_arguments)
    abort "a run failed: #{output}" unless status.success?
    puts "pair=#{index + 1} build=#{build} #{output}"
    $stdout.flush
    figures[build] << output.scan(/(\w+)=(\S+)/).to_h
  end
end

%w[user_us_per_message system_us_per_message].each do |figure|
  list_before = figures["before"].map { |run| run.fetch(figure).to_f }
  list_after = figures["after"].map { |run| run.fetch(figure).to_f }
  differences = list_after.zip(list_before).map { |b, a| b - a }
  puts format("%s: before %.4f, after %.4f, difference %+.4f ± %.4f (%+.1f%%), %d pairs", figure, mean(list_before),
              mean(list_after), mean(differences), interval(differences), 100 * mean(differences) / mean(list_before), pairs)
  puts format("  range: before %.4f to %.4f, after %.4f to %.4f, differences %+.4f to %+.4f", *list_before.minmax, *list_after.minmax, *differences.minmax)
end
