#!/usr/bin/ruby
# Builds the animated README banner, in light and dark, for a wide page
# (hero-*.svg, 1280x440) and for a phone (hero-phone-*.svg, 720x990).
# The terminal types one real command, then shows what that command writes.
# It plays four times, slowly, and rests on the finished state.
# Usage: hero.rb <art-dir> <out-dir>
require_relative 'amber_kit'
include AmberKit

ART = ARGV[0] or abort 'usage: hero.rb <art-dir> <out-dir>'
OUT = ARGV[1] or abort 'usage: hero.rb <art-dir> <out-dir>'
# 1100x738, transparent. The dark one has its hair edges cleaned (clean_cutout.sh).
AMBER = { '#FFF9EF' => data_uri(File.join(ART, 'desk.webp')), '#241A15' => data_uri(File.join(ART, 'desk-dark.webp')) }.freeze

COMMAND = 'amber generate scaffold Pet name:string species:string'.freeze
PARTS = %w[Model Migration Controller Schema Views Specs].freeze # what the scaffold generator writes
TITLE = 'Amber: build the business, not the boilerplate. A web framework for Crystal.'.freeze
DESCRIPTION = "Amber, the framework's lead, sits at a desk with a laptop and holds out a hand. Beside Amber, a terminal " \
              "types \"#{COMMAND}\" and shows what it writes: #{PARTS.join(', ').downcase}.".freeze

THEMES = {
  'dark' => { ground: '#241A15', strip: '#171311', text: '#FFF7ED', muted: '#CDBEB4', faint: '#AA9A90',
              accent: '#FFBD74', edge: '#4B3B32', glow: '#F47A16', glow_alpha: '.30', prompt: '#F47A16' },
  'light' => { ground: '#FFF9EF', strip: '#FFFDF9', text: '#211914', muted: '#453930', faint: '#76675D',
               accent: '#A93D08', edge: '#D9AD7E', glow: '#FFC777', glow_alpha: '.55', prompt: '#D95B0A' }
}.freeze

# A 14-second play that mostly rests, four times over. The first frame is already complete, so a browser that
# holds the animation shows the finished terminal: it clears at 2.5 s, types
# the command, adds the parts one by one, and rests complete.
def part_frames(index)
  shown = 42 + index * 3
  "@keyframes part-#{index} { 0%, 16% { opacity: 1; transform: none; } 18%, #{shown}% { opacity: 0; transform: translateY(8px); } #{shown + 3}%, 100% { opacity: 1; transform: none; } }"
end

STYLE = <<~CSS.freeze
  .typed { animation: typed 14s 4 both; transform-box: fill-box; transform-origin: left center; }
  @keyframes typed { 0%, 17.9% { transform: scaleX(1); } 18%, 22% { transform: scaleX(0); animation-timing-function: steps(#{COMMAND.size}, end); } 38%, 100% { transform: scaleX(1); } }
  #{PARTS.each_index.map { |index| ".part-#{index} { animation: part-#{index} 14s 4 both; } #{part_frames(index)}" }.join("\n  ")}
  @media (prefers-reduced-motion: reduce) { .typed, .part { animation: none !important; } }
CSS

# The terminal: a prompt, the command, and one chip for each part it writes.
# rows: how many chips sit on each line.
def terminal(theme, left:, top:, width:, height:, command_lines:, size:, line_height:, chip_size:, chip_height:, rows:)
  parts = [%(<rect x="#{left}" y="#{top}" width="#{width}" height="#{height}" rx="16" fill="#{theme[:strip]}" stroke="#{theme[:edge]}" stroke-width="1.2"/>)]
  pad = size * 1.2
  baseline = top + pad + size * 0.85
  parts << %(<path d="M#{left + pad} #{baseline - size * 0.72} l#{size * 0.36} #{size * 0.36} l-#{size * 0.36} #{size * 0.36}" fill="none" stroke="#{theme[:prompt]}" stroke-width="#{size * 0.15}" stroke-linecap="round" stroke-linejoin="round"/>)
  prompt_width = size * 0.95
  command_lines.each_with_index do |line, index|
    line_left = left + pad + prompt_width
    line_baseline = baseline + index * line_height
    clip = "typed-#{index}"
    parts << %(<clipPath id="#{clip}"><rect class="typed" x="#{line_left - 2}" y="#{line_baseline - size * 1.1}" width="#{width - pad - prompt_width}" height="#{size * 1.5}"/></clipPath>)
    parts << %(<g clip-path="url(##{clip})">#{text_at('Manrope-600', size, 0, line, left: line_left, baseline: line_baseline.round(1), fill: theme[:text])}</g>)
  end
  chip_top = baseline + (command_lines.size - 1) * line_height + size * 0.95
  remaining = PARTS.each_with_index.to_a
  rows.each do |count|
    row = remaining.shift(count)
    gap = chip_size * 0.6
    check = chip_size * 0.9
    list_of_label_widths = row.map { |label, _| text_width('Manrope-700', chip_size, 0, label) }
    # Every chip gets the same space around its label, so the row fills the terminal.
    spare = (width - pad * 2 - gap * (count - 1) - list_of_label_widths.inject(:+)) / count
    chip_left = left + pad
    row.each_with_index do |(label, index), column|
      label_width = list_of_label_widths[column]
      chip_width = label_width + spare
      inner = chip_left + (chip_width - label_width - check - chip_size * 0.35) / 2
      middle = chip_top + chip_height / 2.0
      parts << %(<g class="part part-#{index}">)
      parts << %(<rect x="#{chip_left.round(1)}" y="#{chip_top.round(1)}" width="#{chip_width.round(1)}" height="#{chip_height}" rx="#{chip_height * 0.28}" fill="#{theme[:accent]}" fill-opacity=".12"/>)
      parts << %(<path d="M#{inner.round(1)} #{(middle + check * 0.02).round(1)} l#{(check * 0.28).round(1)} #{(check * 0.28).round(1)} l#{(check * 0.5).round(1)} -#{(check * 0.56).round(1)}" fill="none" stroke="#{theme[:prompt]}" stroke-width="#{(chip_size * 0.15).round(1)}" stroke-linecap="round" stroke-linejoin="round"/>)
      parts << text_at('Manrope-700', chip_size, 0, label, left: inner + check + chip_size * 0.35, baseline: (middle + chip_size * 0.35).round(1), fill: theme[:accent])
      parts << '</g>'
      chip_left += chip_width + gap
    end
    chip_top += chip_height + gap
  end
  parts.join("\n")
end

def open_svg(width, height, theme, fade_from, fade_to, glow, hidden: "")
  <<~SVG
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{width} #{height}" width="#{width}" height="#{height}" role="img" aria-labelledby="title desc">
    <title id="title">#{escape(TITLE)}</title><desc id="desc">#{escape(DESCRIPTION)}</desc>
    <style>#{STYLE}</style>
    <defs>
      <clipPath id="card"><rect width="#{width}" height="#{height}" rx="22"/></clipPath>
      <linearGradient id="fade" gradientUnits="userSpaceOnUse" x1="#{fade_from}" x2="#{fade_to}" y1="0" y2="0"><stop offset="0" stop-color="#000"/><stop offset="1" stop-color="#fff"/></linearGradient>
      <mask id="desk"><rect width="#{width}" height="#{height}" fill="url(#fade)"/>#{hidden}</mask>
      <radialGradient id="glow" gradientUnits="userSpaceOnUse" cx="#{glow[0]}" cy="#{glow[1]}" r="#{glow[2]}"><stop offset="0" stop-color="#{theme[:glow]}" stop-opacity="#{theme[:glow_alpha]}"/><stop offset=".55" stop-color="#{theme[:glow]}" stop-opacity="#{(theme[:glow_alpha].to_f * 0.35).round(3)}"/><stop offset="1" stop-color="#{theme[:glow]}" stop-opacity="0"/></radialGradient>
    </defs>
    <g clip-path="url(#card)"><rect width="#{width}" height="#{height}" fill="#{theme[:ground]}"/><rect width="#{width}" height="#{height}" fill="url(#glow)"/>
  SVG
end

def close_svg(width, height, theme)
  %(</g><rect x=".75" y=".75" width="#{width - 1.5}" height="#{height - 1.5}" rx="21.5" fill="none" stroke="#{theme[:edge]}" stroke-width="1.5"/></svg>\n)
end

def wide(theme)
  left = 48
  # The card's lower edge would cut the mug on the desk in half, so the mask leaves the mug out.
  mug = '<rect x="700" y="402" width="157" height="60" fill="#000"/>'
  open_svg(1280, 440, theme, 730, 815, [1030, 190, 360], hidden: mug) + <<~SVG + close_svg(1280, 440, theme)
    <g mask="url(#desk)"><image x="512" y="4" width="790" height="530" href="#{AMBER.fetch(theme[:ground])}"/></g>
    #{text_at('Manrope-800', 14.5, 0.13, 'THE CRYSTAL WEB FRAMEWORK', left: left + 2, baseline: 54, fill: theme[:accent])}
    #{text_at('Fraunces-700', 92, -0.01, 'Amber', left: left - 2, baseline: 138, fill: theme[:text])}
    #{text_at('Fraunces-600', 46, -0.005, 'Build the business.', left: left, baseline: 204, fill: theme[:text])}
    #{text_at('Fraunces-600', 46, -0.005, 'Not the boilerplate.', left: left, baseline: 256, fill: theme[:text])}
    #{terminal(theme, left: left, top: 286, width: 700, height: 116, command_lines: [COMMAND], size: 21, line_height: 0, chip_size: 16, chip_height: 36, rows: [6])}
  SVG
end

def phone(theme)
  left = 40
  open_svg(720, 990, theme, 20, 110, [420, 200, 400]) + <<~SVG + close_svg(720, 990, theme)
    <g mask="url(#desk)"><image x="-190" y="8" width="910" height="610" href="#{AMBER.fetch(theme[:ground])}"/></g>
    <rect y="400" width="720" height="590" fill="#{theme[:ground]}"/>
    <rect y="399" width="720" height="2" fill="#{theme[:edge]}"/>
    #{text_at('Manrope-800', 24, 0.11, 'THE CRYSTAL WEB FRAMEWORK', left: left + 2, baseline: 456, fill: theme[:accent])}
    #{text_at('Fraunces-700', 112, -0.01, 'Amber', left: left - 2, baseline: 566, fill: theme[:text])}
    #{text_at('Fraunces-600', 60, -0.005, 'Build the business.', left: left, baseline: 646, fill: theme[:text])}
    #{text_at('Fraunces-600', 60, -0.005, 'Not the boilerplate.', left: left, baseline: 712, fill: theme[:text])}
    #{terminal(theme, left: left, top: 744, width: 640, height: 212, command_lines: ['amber generate scaffold Pet'], size: 31, line_height: 0, chip_size: 24, chip_height: 42, rows: [3, 3])}
  SVG
end

THEMES.each do |name, theme|
  { "hero-#{name}.svg" => wide(theme), "hero-phone-#{name}.svg" => phone(theme) }.each do |file, svg|
    File.write(File.join(OUT, file), svg)
    puts "#{file}: #{svg.bytesize} bytes"
  end
end
