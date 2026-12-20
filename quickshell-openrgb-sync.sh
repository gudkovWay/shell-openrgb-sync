#!/usr/bin/env bash
# Push the Quickshell rice's current accent to OpenRGB.
#
# The shell (services/Accent.qml) derives the accent from the wallpaper and
# rewrites ~/.config/kitty/theme-colors.conf whenever that accent changes - on
# every wallpaper switch and on every accent tweak - and its `cursor` line
# holds the accent the rest of the desktop is painted with (the same tuned
# accent as the Hyprland active border). That file is therefore both the
# trigger (quickshell-openrgb-sync.path) and the colour source; the boot-time
# paint comes from openrgb-server.service, which starts this sync once at
# login even when the shell restores an accent the file already holds. The
# colour goes to the OpenRGB SDK server (openrgb-server.service), never to the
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
# Amplification: unlike Noctalia's Material You palette (whose `primary` sits
# near 5% saturation), the Quickshell accent is already normalized to the house
# look - OKLCH L 0.79, C 0.12..0.17 - so it needs no gain to read as a colour.
# GAIN stays as a knob (multiplies saturation, never forces a floor: a floor
# takes the meaningless residual tint of a near-greyscale wallpaper and blows
# it up into a fully saturated colour that matches nothing on screen).
# GAIN=1 disables amplification; VAL=0 keeps the colour's own brightness.
#
# Night dimming: the night-mode driver (night-mode.sh) writes the current
# night factor to ${XDG_STATE_HOME:-$HOME/.local/state}/night-mode/factor as
# one line, a float in [0..1]; 1.0 means full daylight brightness. The factor
# is multiplied into the FINAL r,g,b after the accent x GAIN x VAL pipeline,
# so it dims whatever the accent stage produced without touching hue or
# saturation. No file, unparsable content or out-of-range value counts as 1.0
# (daylight) - the sync must never fail or dim just because the driver has
# not run yet. QS_RGB_DIM overrides the file (same validation) - handy for
# tests and for forcing a level by hand.
#
# Screen-off marker: while the screens are DPMS-dark (see wake-on-space.py),
# the file SCREEN_OFF_RGB_LOCK below exists. Any sync that finds it forces the
# final night-factor multiplier to 0.0, so the emitted colour is 000000 no
# matter what QS_RGB_VAL, GAIN or the accent say (VAL=0 still means "keep the
# accent's brightness" - the blackout is enforced on the final multiplier, not
# by abusing that sentinel). Accent changes and night-mode ticks fired while
# the screens are off are therefore harmless - every later sync stays black
# until the marker is removed on wake and an ordinary sync restores the accent.
set -euo pipefail
# Concurrent runs must not interleave: the accent sync (systemd path unit),
# the screen-off dim and the wake-up restore each end in one `openrgb` call,
# and two racing runs can apply the older colour last. One lock, held for the
# whole run - including the wait for the SDK server, so a stuck run blocks
# instead of reordering.
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/openrgb-sync.lock"
flock 9

# The screen-off marker (also defined in wake-on-space.py and monitors.sh):
# its mere existence, not its content, is the signal. Read under the lock so a
# marker removed by a concurrent wake is not missed after the check.
SCREEN_OFF_RGB_LOCK="${SCREEN_OFF_RGB_LOCK:-${XDG_RUNTIME_DIR:-/tmp}/screen-off-rgb.lock}"

state_accent="${XDG_STATE_HOME:-$HOME/.local/state}/quickshell/rgb-accent"
kitty_accent="${XDG_CONFIG_HOME:-$HOME/.config}/kitty/theme-colors.conf"
conf="${XDG_CONFIG_HOME:-$HOME/.config}/OpenRGB/OpenRGB.json"
# Saturation multiplier, fixed brightness as a percentage (0 = keep as is),
# and sRGB->LED gamma (2.2 linearizes pastel screen colours for PWM LEDs; 1 disables).
gain="${QS_RGB_GAIN:-1}"
val="${QS_RGB_VAL:-100}"
gamma="${QS_RGB_GAMMA:-2.2}"
# Seconds to wait for the server; OpenRGB may still be enumerating at login.
wait_for="${QS_RGB_WAIT:-60}"

# Night factor: env override first, else the driver's state file. Missing,
# unparsable or out-of-range -> 1.0 (daylight); a failed read must never kill
# an accent sync, hence the || true around cat. Regex admits only plain
# decimals; awk double-checks the [0..1] range so "1.5" and "-1" fall back.
dim="${QS_RGB_DIM:-$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/night-mode/factor" 2>/dev/null || true)}"
if ! [[ ${dim:-} =~ ^[0-9]+\.?[0-9]*$ ]] || ! awk -v d="$dim" 'BEGIN{exit !(d>=0 && d<=1)}'; then
    dim=1.0
fi

# Marker present -> screens are DPMS-dark: the FINAL multiplier is forced to
# 0.0, so the emitted colour is 000000 regardless of QS_RGB_VAL, GAIN or the
# accent. (VAL=0 is deliberately left meaning "keep the accent's brightness":
# the marker is enforced here, after the pipeline, not by abusing that
# sentinel.) The marker state is captured under the lock, after dim
# validation, so a concurrently waking restore sync never sees a stale black.
marker_active=false
if [ -e "$SCREEN_OFF_RGB_LOCK" ]; then
    marker_active=true
    dim=0.0
fi

# Black does not depend on accent readability: with the marker active the
# final dim is 0.0, so any raw colour is multiplied to 000000 anyway. A
# missing/unreadable theme-colors.conf, a path that is not a regular file
# (typo in QS_ACCENT_FILE, a directory, a vanished file) or a file without the
# cursor line is therefore not a reason to skip the run - a safe raw fallback
# keeps the normal server probe and OpenRGB call going so the blackout still
# lands. Without the marker, all those cases keep the old quiet exit.
read_hex_file() {
    local f="$1"
    [[ -f $f && -r $f ]] || return 0
    sed -n -E 's/^(cursor[[:space:]]+)?#?([0-9a-fA-F]{6})([[:space:]].*)?$/\2/p' "$f" 2>/dev/null | head -n1 || true
}

raw=""
if [[ ${1:-} =~ ^#?([0-9a-fA-F]{6})$ ]]; then
    raw="${BASH_REMATCH[1]}"
    mkdir -p "$(dirname "$state_accent")"
    tmp_accent="$(mktemp "$(dirname "$state_accent")/.rgb-accent.XXXXXX")"
    printf '#%s\n' "${raw,,}" >"$tmp_accent"
    mv -f "$tmp_accent" "$state_accent"
elif [[ -n ${QS_ACCENT_FILE:-} ]]; then
    raw="$(read_hex_file "$QS_ACCENT_FILE")"
else
    raw="$(read_hex_file "$state_accent")"
    if [[ -z $raw ]]; then
        raw="$(read_hex_file "$kitty_accent")"
    fi
fi
if [[ -z $raw ]]; then
    $marker_active || exit 0
    raw=000000
fi

# Amplify/linearize the colour, and block until the SDK server reports at least one
# controller. The listening address comes from OpenRGB's own settings, because
# the CLI's autoconnect reads it from there too.
hex="$(python3 - "$raw" "$gain" "$val" "$conf" "$wait_for" "$dim" "$gamma" <<'PY'
import colorsys, json, socket, struct, sys, time

raw, gain, val, conf, wait_for, dim, gamma = sys.argv[1:8]
gain, val, wait_for, dim, gamma = (
    float(gain),
    float(val) / 100,
    float(wait_for),
    float(dim),
    float(gamma),
)

r, g, b = (int(raw[i:i + 2], 16) / 255 for i in (0, 2, 4))
h, s, v = colorsys.rgb_to_hsv(r, g, b)
r, g, b = colorsys.hsv_to_rgb(h, min(1.0, s * gain), val or v)
if gamma > 0 and gamma != 1.0:
    lin = [c ** gamma for c in (r, g, b)]
    peak = max(lin)
    if peak > 0:
        scale = (val if val > 0 else max(r, g, b)) / peak
        r, g, b = (min(1.0, c * scale) for c in lin)
# Night dimming is the LAST stage: it scales whatever the accent produced,
# preserving hue/saturation, so LEDs stay in the wallpaper's colour family.
r, g, b = (c * dim for c in (r, g, b))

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
