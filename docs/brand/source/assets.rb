#!/usr/bin/ruby
# Builds the README's badges, speed chart and crew cards, in light and dark.
# Badges and the chart also have a phone version (*-phone-*.svg).
# Usage: assets.rb <art-dir> <out-dir> <shard.yml>
require 'yaml'
require_relative 'amber_kit'
include AmberKit

ART, OUT, SHARD = ARGV
abort 'usage: assets.rb <art-dir> <out-dir> <shard.yml>' unless SHARD
LOWEST_CRYSTAL = YAML.safe_load(File.read(SHARD)).fetch('crystal')[/>=\s*(\d+\.\d+)/, 1]

BADGES = ['2.0 BETA', "CRYSTAL #{LOWEST_CRYSTAL}+", 'MACOS + LINUX', 'SQLITE · POSTGRES · MYSQL', 'MIT'].freeze

def badges(palette, rows, size)
  height = size * 2.7
  gap = size * 0.8
  remaining = BADGES.dup
  lines = rows.map { |count| remaining.shift(count) }
  widths = lines.map { |line| line.map { |label| text_width('Manrope-700', size, 0.1, label) + size * 2.5 } }
  total = widths.map { |line| line.inject(:+) + gap * (line.size - 1) }.max.ceil
  parts = []
  lines.each_with_index do |line, row|
    cursor = (total - widths[row].inject(:+) - gap * (line.size - 1)) / 2
    top = row * (height + gap)
    line.each_with_index do |label, index|
      width = widths[row][index]
      color = BADGES.index(label).even? ? palette[:accent] : palette[:text]
      parts << %(<rect x="#{(cursor + 0.75).round(2)}" y="#{(top + 0.75).round(2)}" width="#{(width - 1.5).round(2)}" height="#{(height - 1.5).round(2)}" rx="#{(height / 2 - 0.75).round(2)}" fill="#{palette[:panel]}" stroke="#{color}" stroke-opacity=".7" stroke-width="1.2"/>)
      parts << text_at('Manrope-700', size, 0.1, label, left: cursor + width / 2.0, baseline: (top + height / 2 + size * 0.36).round(2), fill: color, anchor: :middle)
      cursor += width + gap
    end
  end
  svg_open(total, (lines.size * height + (lines.size - 1) * gap).ceil, 'Amber at a glance', BADGES.join(', ')) + parts.join("\n") + '</svg>'
end

# Median requests per second, TLS 1.3 ended by the framework itself, 16 connections,
# on a 1 vCPU, 512 MB DigitalOcean droplet. Copied from the "own | 16" rows of
# benchmarks/digitalocean/round28/AC6/cross_framework_table.md (measured 2026-12-04).
SPEED = [
  ['Answer a GET', [['Kemal', 27_548], ['Amber', 27_103], ['Go net/http', 21_577], ['Node Fastify', 11_135], ['Phoenix', 4_784], ['Rails', 1_169]]],
  ['Check and answer a JSON POST', [['Go net/http', 14_629], ['Kemal', 14_030], ['Amber', 12_223], ['Node Fastify', 5_774], ['Phoenix', 2_997], ['Rails', 918]]]
].freeze

PEER_BAR = { LIGHT[:ground] => "#E3BE95", DARK[:ground] => "#7A6252" }.freeze

def with_commas(number)
  number.to_s.reverse.scan(/\d{1,3}/).join(',').reverse
end

def speed_panel(palette, heading, rows, left:, top:, width:, size:)
  label_width = size * 7.2
  value_width = size * 3.9
  room = width - label_width - value_width
  largest = rows.map(&:last).max.to_f
  row_height = size * 2.3
  parts = [text_at('Manrope-800', size * 1.05, 0, heading, left: left, baseline: top, fill: palette[:accent])]
  rows.each_with_index do |(name, rate), index|
    row_top = top + size * 1.1 + index * row_height
    is_amber = name == 'Amber'
    bar = [room * rate / largest, 4].max
    face = is_amber ? 'Manrope-800' : 'Manrope-600'
    parts << text_at(face, size, 0, name, left: left, baseline: (row_top + size * 1.3).round(1), fill: palette[:text])
    parts << %(<rect x="#{(left + label_width).round(1)}" y="#{(row_top + size * 0.15).round(1)}" width="#{bar.round(1)}" height="#{(size * 1.6).round(1)}" rx="5" fill="#{is_amber ? palette[:series] : PEER_BAR.fetch(palette[:ground])}"/>)
    parts << text_at(face, size, 0, with_commas(rate), left: left + label_width + bar + size * 0.6, baseline: (row_top + size * 1.3).round(1), fill: palette[:text])
  end
  parts.join("\n")
end

def speed(palette, phone)
  width, height = phone ? [720, 1060] : [1280, 480]
  title_lines = phone ? ['A fresh Amber app on', 'a $4 server'] : ['A fresh Amber app on a $4 server']
  title_size = phone ? 50 : 36
  note = phone ? 'Requests each second, over HTTPS' : 'Requests answered each second, over HTTPS. Longer is faster.'
  left = phone ? 40 : 48
  parts = [%(<rect x=".75" y=".75" width="#{width - 1.5}" height="#{height - 1.5}" rx="22" fill="#{palette[:panel]}" stroke="#{palette[:panel_edge]}" stroke-width="1.5"/>)]
  cursor = phone ? 78 : 70
  title_lines.each { |line| parts << text_at('Fraunces-600', title_size, -0.005, line, left: left, baseline: cursor, fill: palette[:text]); cursor += title_size * 1.15 }
  parts << text_at('Manrope-500', phone ? 27 : 20, 0, note, left: left + 1, baseline: (cursor - title_size * 0.2).round(1), fill: palette[:muted])
  if phone
    parts << speed_panel(palette, *SPEED[0], left: left, top: 250, width: 640, size: 25)
    parts << speed_panel(palette, *SPEED[1], left: left, top: 675, width: 640, size: 25)
  else
    parts << speed_panel(palette, *SPEED[0], left: left, top: 156, width: 570, size: 19)
    parts << speed_panel(palette, *SPEED[1], left: 670, top: 156, width: 570, size: 19)
  end
  words = SPEED.map { |heading, rows| "#{heading}: " + rows.map { |name, rate| "#{name} #{with_commas(rate)}" }.join(', ') }.join('. ')
  svg_open(width, height, 'Requests per second on the smallest DigitalOcean server', words) + parts.join("\n") + '</svg>'
end

CREW = [['amber', 'Amber', 'The framework'], ['grant', 'Grant', 'Your database'], ['gemma', 'Gemma', 'Your files'],
        ['mica', 'Mica', 'Reads the input'], ['beryl', 'Beryl', 'Keeps it safe']].freeze

def crew_card(palette, file, name, job)
  parts = [%(<defs><clipPath id="face"><circle cx="120" cy="112" r="98"/></clipPath></defs>)]
  parts << %(<image x="22" y="14" width="196" height="196" clip-path="url(#face)" href="#{data_uri(File.join(ART, "face-#{file}.jpg"))}"/>)
  parts << %(<circle cx="120" cy="112" r="98" fill="none" stroke="#{palette[:panel_edge]}" stroke-width="3"/>)
  parts << text_at('Fraunces-700', 36, -0.005, name, left: 120, baseline: 254, fill: palette[:text], anchor: :middle)
  parts << text_at('Manrope-600', 22, 0, job, left: 120, baseline: 286, fill: palette[:muted], anchor: :middle)
  svg_open(240, 300, "#{name}: #{job}", "Portrait of #{name}, from the Amber crew.") + parts.join("\n") + '</svg>'
end

{ 'light' => LIGHT, 'dark' => DARK }.each do |name, palette|
  files = { 'badges' => badges(palette, [5], 12.5), 'badges-phone' => badges(palette, [3, 2], 12.5),
            'speed' => speed(palette, false), 'speed-phone' => speed(palette, true) }
  CREW.each { |file, crew_name, job| files["crew-#{file}"] = crew_card(palette, file, crew_name, job) }
  files.each { |file, svg| File.write(File.join(OUT, "#{file}-#{name}.svg"), svg + "\n") }
end
puts "wrote #{Dir[File.join(OUT, '*.svg')].size} SVG files"

# Line icons for the "What's inside" table, in one amber that reads on both themes.
ICONS = {
  'routes' => '<circle cx="6" cy="6" r="2.5"/><circle cx="18" cy="18" r="2.5"/><path d="M8.500 6H15a3 3 0 0 1 0 6H9a3 3 0 0 0 0 6h6.500"/>',
  'schemas' => '<path d="M12 3l7.500 3v5.500c0 4.500-3 7.800-7.500 9.500-4.500-1.700-7.500-5-7.500-9.500V6z"/><path d="M8.800 12l2.300 2.300 4.200-4.600"/>',
  'jobs' => '<circle cx="12" cy="12" r="8.500"/><path d="M12 7v5l3.500 2"/>',
  'mail' => '<rect x="3.500" y="5.500" width="17" height="13" rx="2"/><path d="M4.500 7.500L12 13l7.500-5.500"/>',
  'sockets' => '<path d="M4 5.500h16v10.500h-9L7 19.500V16H4z"/><path d="M8 9.500h8M8 12.500h5"/>',
  'tests' => '<path d="M9 3.500h6M10 3.500v6L5 18a1.700 1.700 0 0 0 1.500 2.500h11A1.700 1.700 0 0 0 19 18l-5-8.500v-6M7.500 15h9"/>',
  'models' => '<ellipse cx="12" cy="6" rx="7.500" ry="2.800"/><path d="M4.500 6v12c0 1.500 3.400 2.800 7.500 2.800s7.500-1.300 7.500-2.800V6M4.500 12c0 1.500 3.400 2.800 7.500 2.800s7.500-1.300 7.500-2.800"/>'
}.freeze
ICONS.each do |name, shapes|
  File.write(File.join(OUT, "icon-#{name}.svg"), %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="#E5690F" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">#{shapes}</svg>\n))
end
