# How the README art is made

Every picture in the repository's README is an SVG built by the Ruby scripts here. Words are drawn as outlines, because GitHub blocks fonts inside images.

| Art file | Made from | How |
|---|---|---|
| `desk.webp` | amberframework.org `app/assets/characters/amber-hero-desk-transparent-higgsfield.webp` | 1100 px wide, WebP quality 88 |
| `desk-dark.webp` | the same file, after `clean_cutout.sh` | 1100 px wide, WebP quality 88 |
| `first-page.jpg` | a capture of a new app's first page at 1200x760, 2x | 1800 px wide, JPEG quality 88 |
| `face-amber.jpg`, `face-grant.jpg`, `face-gemma.jpg` | amberframework.org `app/assets/characters/*-id-original-studio.webp` | cropped to the head, 300 px |
| `face-mica.jpg`, `face-beryl.jpg` | the Amberverse canon's `*-id-original-studio.png` | cropped to the head, 300 px |

Put the two fonts named in `amber_kit.rb` in `docs/brand/fonts/` (check each sha256) and the art in a folder of your own. Then, from this folder:

```bash
swiftc -O textpath.swift -o textpath
ruby hero.rb ART_FOLDER ..
ruby assets.rb ART_FOLDER .. ../../../shard.yml
ruby social.rb ART_FOLDER social.svg   # render at 1280x640 to ../social-preview.png
```

Keep the fonts, the art folder, `textpath` and `social.svg` out of the commit.

The speed chart's numbers are copied from `benchmarks/digitalocean/round28/AC6/cross_framework_table.md`. Change them there first.

After a version change in `shard.yml`, run `ruby docs/brand/source/readme_versions.rb` from the repository root.
