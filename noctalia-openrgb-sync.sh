#!/usr/bin/env bash
# Push Noctalia's current palette to OpenRGB.
#
# Noctalia's "hyprland" template rewrites ~/.config/hypr/noctalia.lua on every
# palette change; that file is the trigger and the colour source. The colour
# goes to the OpenRGB SDK server (openrgb-server.service), never to the
# hardware directly, so it does not fight the server for the I2C/HID devices.
#
# Two OpenRGB 1.0 traps shape the code below:
#
#   * A bare CLI run autoconnects to the local SDK server and then skips
#     hardware detection entirely - that is the path we want. `--client
#     host:port` is no longer it: it adds the remote devices on top of locally
#     detected ones (every device appears twice), and when the connection fails
#     it quietly drives the hardware itself, sets no usable colour, and still
#     exits 0. So the CLI's exit status proves nothing about a sync.
#   * The server starts listening about a second before device detection
#     finishes, and clients that connect into that window get dropped. A plain
#     "is the port open" probe therefore passes too early, the CLI's autoconnect
#     fails, and it falls back to the broken local path. Readiness is measured
#     by asking the server how many controllers it has instead.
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
# Concurrent runs must not interleave: the palette sync (systemd path unit),
# the screen-off dim and the wake-up restore each end in one `openrgb` call,
# and two racing runs can apply the older colour last. One lock, held for the
# whole run - including the wait for the SDK server, so a stuck run blocks
# instead of reordering.
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/openrgb-sync.lock"
flock 9

src="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/noctalia.lua"
conf="${XDG_CONFIG_HOME:-$HOME/.config}/OpenRGB/OpenRGB.json"
# Which Noctalia colour drives the LEDs: primary | secondary | surface | error.
# `primary` is what Hyprland paints the active window border with, so the LEDs
# track the same colour as the focused window.
role="${NOCTALIA_RGB_ROLE:-primary}"
# Saturation multiplier, and fixed brightness as a percentage (0 = keep as is).
gain="${NOCTALIA_RGB_GAIN:-3}"
val="${NOCTALIA_RGB_VAL:-100}"
# Seconds to wait for the server; OpenRGB may still be enumerating at login.
wait_for="${NOCTALIA_RGB_WAIT:-60}"

[[ -r $src ]] || exit 0

raw="$(sed -n "s/^local ${role} *= *\"rgb(\([0-9a-fA-F]\{6\}\))\".*/\1/p" "$src" | head -n1)"
[[ -n $raw ]] || exit 0

# Amplify the colour, and block until the SDK server reports at least one
# controller. The listening address comes from OpenRGB's own settings, because
# the CLI's autoconnect reads it from there too.
hex="$(python3 - "$raw" "$gain" "$val" "$conf" "$wait_for" <<'PY'
import colorsys, json, socket, struct, sys, time

raw, gain, val, conf, wait_for = sys.argv[1:6]
gain, val, wait_for = float(gain), float(val) / 100, float(wait_for)

r, g, b = (int(raw[i:i + 2], 16) / 255 for i in (0, 2, 4))
h, s, v = colorsys.rgb_to_hsv(r, g, b)
r, g, b = colorsys.hsv_to_rgb(h, min(1.0, s * gain), val or v)

try:
    server = json.load(open(conf)).get("Server", {})
except (OSError, ValueError):
    server = {}
host = server.get("default_host") or "127.0.0.1"
port = int(server.get("default_port") or 6742)

MAGIC = b"ORGB"
REQUEST_CONTROLLER_COUNT = 0


def controller_count():
    """Devices the SDK server currently exposes, 0 if it is not serving yet."""
    with socket.create_connection((host, port), timeout=2) as sock:
        sock.sendall(MAGIC + struct.pack("<III", 0, REQUEST_CONTROLLER_COUNT, 0))
        reply = b""
        while len(reply) < 20:
            chunk = sock.recv(20 - len(reply))
            if not chunk:
                return 0
            reply += chunk
    if reply[:4] != MAGIC:
        return 0
    _device, packet, size = struct.unpack("<III", reply[4:16])
    if packet != REQUEST_CONTROLLER_COUNT or size != 4:
        return 0
    return struct.unpack("<I", reply[16:20])[0]


deadline = time.monotonic() + wait_for
while True:
    try:
        if controller_count() > 0:
            break
    except OSError:
        pass
    if time.monotonic() >= deadline:
        sys.exit("openrgb SDK server at %s:%d served no devices within %gs; "
                 "LEDs left untouched" % (host, port, wait_for))
    time.sleep(2)

print("%02X%02X%02X" % tuple(round(c * 255) for c in (r, g, b)))
PY
)"

openrgb --mode direct --color "$hex"
