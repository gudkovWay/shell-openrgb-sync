#!/usr/bin/env bash
# Push Noctalia's current palette to OpenRGB.
#
# Noctalia's "hyprland" template rewrites ~/.config/hypr/noctalia.lua on every
# palette change; that file is the trigger and the colour source. The colour is
# sent over the OpenRGB SDK socket instead of grabbing the devices directly, so
# it does not fight the running OpenRGB GUI for hardware access.
#
# Material You dark palettes are deliberately washed out - `secondary` sits near
# 5% saturation - so the colour is amplified before it reaches the LEDs.
# GAIN multiplies saturation instead of forcing a floor, and that distinction
# matters: a floor takes the residual tint of a near-greyscale wallpaper, which
# is meaningless noise, and blows it up into a fully saturated colour that
# matches nothing on screen. With a gain, washed-out palettes stay washed out
# and only wallpapers that actually carry colour drive vivid LEDs.
# GAIN=1 disables amplification; VAL=0 keeps the palette's own brightness.
set -euo pipefail

src="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/noctalia.lua"
# Which Noctalia colour drives the LEDs: primary | secondary | surface | error.
# `primary` is what Hyprland paints the active window border with, so the LEDs
# track the same colour as the focused window.
role="${NOCTALIA_RGB_ROLE:-primary}"
server="${NOCTALIA_RGB_SERVER:-localhost:6742}"
# Saturation multiplier, and fixed brightness as a percentage (0 = keep as is).
gain="${NOCTALIA_RGB_GAIN:-3}"
val="${NOCTALIA_RGB_VAL:-100}"

[[ -r $src ]] || exit 0

raw="$(sed -n "s/^local ${role} *= *\"rgb(\([0-9a-fA-F]\{6\}\))\".*/\1/p" "$src" | head -n1)"
[[ -n $raw ]] || exit 0

hex="$(python3 - "$raw" "$gain" "$val" <<'PY'
import colorsys, sys

raw, gain, val = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]) / 100
r, g, b = (int(raw[i:i + 2], 16) / 255 for i in (0, 2, 4))

h, s, v = colorsys.rgb_to_hsv(r, g, b)
r, g, b = colorsys.hsv_to_rgb(h, min(1.0, s * gain), val or v)

print("%02X%02X%02X" % tuple(round(c * 255) for c in (r, g, b)))
PY
)"

# Wait for the SDK server; OpenRGB may still be enumerating devices at login.
for _ in {1..30}; do
    if openrgb --client "$server" --mode direct --color "$hex" >/dev/null 2>&1; then
        exit 0
    fi
    sleep 2
done

exit 1
