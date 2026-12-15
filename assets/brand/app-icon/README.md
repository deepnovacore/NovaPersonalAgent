# App icon

`app-icon.mjs` holds the artwork and writes the SVG masters beside it:

```bash
node assets/brand/app-icon/app-icon.mjs
```

| Master | Used for |
|---|---|
| `icon-light.svg` | iOS default appearance, Android launcher, README header |
| `icon-dark.svg` | iOS dark appearance; iOS tinted is this one in grayscale |
| `icon-macos.svg` | Desktop icon ladder (macOS Dock, Windows, Linux) |
| `icon-blue.svg` | Brand-blue variant for marketing |

iOS masks its icons itself, so the iOS and Android rasters are full-bleed squares. macOS does not: its icon carries
the rounded shape, the transparent margin and the shadow of Apple's grid, which is why the desktop ladder comes from
`icon-macos.svg`.

## Rasters

Rendered with `rsvg-convert` and ImageMagick (`magick`). The iOS and Android files have no alpha channel.

```bash
A=clients/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset
D=clients/desktop/resources/icon-source
B=assets/brand/app-icon
rsvg-convert -w 1024 -h 1024 $B/icon-light.svg | magick - -background white -alpha remove -alpha off PNG24:$A/AppIcon.png
rsvg-convert -w 1024 -h 1024 $B/icon-dark.svg | magick - -background black -alpha remove -alpha off PNG24:$A/AppIcon-dark.png
rsvg-convert -w 1024 -h 1024 $B/icon-dark.svg | magick - -background black -alpha remove -alpha off \
  -colorspace Gray -level 8%,92% -colorspace sRGB PNG24:$A/AppIcon-tinted.png
cp $A/AppIcon.png clients/flutter/android/app/src/main/res/mipmap-nodpi/ic_launcher.png
rsvg-convert -w 1024 -h 1024 $B/icon-macos.svg | magick - PNG32:$D/1024x1024.png
for s in 16 22 24 32 44 48 64 128 256 512; do
  magick $D/1024x1024.png -filter Lanczos -resize ${s}x${s} -strip PNG32:$D/${s}x${s}.png
done
```

The Windows/Linux tray uses the full-bleed icon with rounded corners, since the macOS grid's margin is too small at
tray sizes. `clients/desktop/scripts/make-icons.mjs` copies it from `resources/tray-source` into `resources/tray`;
the macOS menu bar uses its own one-colour template (`resources/tray-source/tray*Template.svg`).

```bash
T=clients/desktop/resources/tray-source
magick $A/AppIcon.png \( -size 1024x1024 xc:none -fill white -draw "roundrectangle 0,0 1023,1023 230,230" \) \
  -compose CopyOpacity -composite PNG32:/tmp/tray-full.png
for s in 16 22 32 44 64; do magick /tmp/tray-full.png -filter Lanczos -resize ${s}x${s} -strip PNG32:$T/${s}x${s}.png; done
npm --prefix clients/desktop run icons
```

The README header (`assets/brand/npa-header.svg`) embeds `AppIcon.png` at 384px as its only base64 image.
