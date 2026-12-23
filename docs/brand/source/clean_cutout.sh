#!/bin/zsh
# clean_cutout.sh <cutout> <out.png>: the cutout was made on white, so thin hair
# strands keep a pale fringe that shows on a dark ground. This tints the pale,
# colorless pixels within 6 px of the transparent edge to the hair's own orange.
set -e; T=$(mktemp -d)
magick $1 -alpha extract $T/alpha.png
magick $T/alpha.png -threshold 60% -morphology Erode Disk:6 -negate $T/band.png
magick $1 -alpha off -colorspace HSL -channel G -separate +channel -negate -level 25%,55% $T/colorless.png
magick $1 -alpha off -colorspace Gray -level 22%,42% $T/pale.png
magick $T/band.png $T/colorless.png -compose Multiply -composite $T/pale.png -compose Multiply -composite -blur 0x0.6 $T/mask.png
# The laptop keeps its own gray rim.
magick $T/mask.png -fill black -draw 'rectangle 1545,690 1800,1208' $T/mask.png
magick $1 -alpha off \( +clone -fill '#B4540F' -colorize 100 \) $T/mask.png -compose Over -composite $T/rgb.png
magick $T/alpha.png -level 25%,100% $T/a2.png
magick $T/rgb.png $T/a2.png -alpha off -compose CopyOpacity -composite $2
rm -r $T
