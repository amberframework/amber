#!/usr/bin/ruby
# Builds social.svg, the 1280x640 link preview card (rendered to ../social-preview.png).
# Usage: social.rb <art-dir> <out.svg>
require_relative 'amber_kit'
include AmberKit

ART, OUT = ARGV
abort 'usage: social.rb <art-dir> <out.svg>' unless OUT
palette = LIGHT
svg = svg_open(1280, 640, 'Amber: build the business, not the boilerplate',
               'Amber, the framework\'s lead, at a desk with a laptop, holding out a hand, beside the words: Amber, build the business, not the boilerplate.') + <<~SVG
  <defs><radialGradient id="glow" gradientUnits="userSpaceOnUse" cx="940" cy="290" r="480"><stop offset="0" stop-color="#FFC777" stop-opacity=".6"/><stop offset="1" stop-color="#FFC777" stop-opacity="0"/></radialGradient>
  <linearGradient id="fade" gradientUnits="userSpaceOnUse" x1="575" x2="640" y1="0" y2="0"><stop offset="0" stop-color="#000"/><stop offset="1" stop-color="#fff"/></linearGradient>
  <mask id="desk"><rect width="1280" height="640" fill="url(#fade)"/></mask></defs>
  <rect width="1280" height="640" fill="#{palette[:ground]}"/><rect width="1280" height="640" fill="url(#glow)"/>
  <g mask="url(#desk)"><image x="290" y="-14" width="1010" height="678" href="#{data_uri(File.join(ART, 'desk.webp'))}"/></g>
  #{text_at('Manrope-800', 20, 0.13, 'THE CRYSTAL WEB FRAMEWORK', left: 66, baseline: 130, fill: palette[:accent])}
  #{text_at('Fraunces-700', 150, -0.01, 'Amber', left: 60, baseline: 272, fill: palette[:text])}
  #{text_at('Fraunces-600', 56, -0.005, 'Build the business.', left: 64, baseline: 372, fill: palette[:text])}
  #{text_at('Fraunces-600', 56, -0.005, 'Not the boilerplate.', left: 64, baseline: 438, fill: palette[:text])}
</svg>
SVG
File.write(OUT, svg)
