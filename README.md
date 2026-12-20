# shell-openrgb-sync

Drive your RGB hardware from your Wayland desktop shell accent. Supports both **[Quickshell](https://quickshell.org/)** and **[Noctalia](https://github.com/noctalia-dev/noctalia-shell)** — pushing wallpaper-derived colours to the OpenRGB SDK server with no background polling daemon.

```
wallpaper  →  Quickshell / Noctalia extracts an accent or Material You palette
           →  accent hook or systemd .path unit triggers sync
           →  flock serializes concurrent runs & polls OpenRGB SDK readiness
           →  colour is gamma-linearized / amplified / night-dimmed and sent to OpenRGB
```

---

## Supported shells

| Backend | Script | Trigger & source | Extra features |
|---|---|---|---|
| **Quickshell** | [`quickshell-openrgb-sync.sh`](quickshell-openrgb-sync.sh) | Direct `#RRGGBB` CLI arg (`services/Accent.qml`) persisted to `$XDG_STATE_HOME/quickshell/rgb-accent`, or systemd `.path` watching `~/.config/kitty/theme-colors.conf` | LED PWM gamma linearization (`QS_RGB_GAMMA=2.2`), night-mode dimming factor (`$XDG_STATE_HOME/night-mode/factor`), DPMS screen-off blackout lock (`$XDG_RUNTIME_DIR/screen-off-rgb.lock`) |
| **Noctalia** | [`noctalia-openrgb-sync.sh`](noctalia-openrgb-sync.sh) | systemd `.path` watching `~/.config/hypr/noctalia.lua` | Material You saturation multiplier (`NOCTALIA_RGB_GAIN=3`), selectable role (`primary`, `secondary`, `surface`, `error`) |

---

## Design details

### OpenRGB 1.0 SDK server & readiness probe
Colours always go through `openrgb-server.service` (`openrgb --server`), never directly to hardware, so sync runs never fight the server for I2C/HID devices. Because OpenRGB 1.0 opens its TCP port roughly a second before device enumeration completes, both scripts query `REQUEST_CONTROLLER_COUNT` directly over the `ORGB` binary protocol until at least one controller is exposed before invoking `openrgb --mode direct --color <HEX>`.

### Saturation multiplier vs floor, and LED gamma
- **Gain is a multiplier, never a floor:** a floor blows residual tint in greyscale wallpapers into loud neon noise; multiplying keeps monochrome wallpapers subtle while making colourful wallpapers vivid.
- **PWM LED gamma (`QS_RGB_GAMMA=2.2`):** Quickshell's OKLCH-normalized pastel accents are linearized before driving PWM LEDs so hardware matches screen perception.

### Night dimming & DPMS blackout (Quickshell backend)
- Reads `${XDG_STATE_HOME:-$HOME/.local/state}/night-mode/factor` (float in `[0..1]`, overridable via `QS_RGB_DIM`) as the final RGB multiplier — dimming brightness without shifting hue.
- When `${XDG_RUNTIME_DIR:-/tmp}/screen-off-rgb.lock` exists, every sync emits `000000` regardless of wallpaper or night-mode ticks until wake removes the marker.

### Concurrency safety
Both scripts acquire an exclusive `flock` on `${XDG_RUNTIME_DIR:-/tmp}/openrgb-sync.lock` for the full run (including SDK readiness wait) so rapid wallpaper switches, night-mode ticks, and DPMS dim/restore calls never apply colours out of order.

---

## Configuration

### Quickshell (`quickshell-openrgb-sync.sh`)

| Variable | Default | Meaning |
|---|---|---|
| `QS_RGB_GAIN` | `1` | Saturation multiplier (`1` keeps OKLCH-tuned accent as-is) |
| `QS_RGB_VAL` | `100` | Fixed brightness percentage (`0` keeps accent brightness) |
| `QS_RGB_GAMMA` | `2.2` | sRGB → LED gamma curve (`1` disables) |
| `QS_RGB_DIM` | *(state file / `1.0`)* | Override night-mode brightness multiplier `[0..1]` |
| `QS_RGB_WAIT` | `60` | Seconds to wait for OpenRGB SDK controllers |
| `QS_ACCENT_FILE` | *(auto)* | Explicit colour source file override |
| `SCREEN_OFF_RGB_LOCK` | `$XDG_RUNTIME_DIR/screen-off-rgb.lock` | Marker file forcing `000000` while displays are off |

### Noctalia (`noctalia-openrgb-sync.sh`)

| Variable | Default | Meaning |
|---|---|---|
| `NOCTALIA_RGB_ROLE` | `primary` | Palette token: `primary`, `secondary`, `surface`, `error` |
| `NOCTALIA_RGB_GAIN` | `3` | Saturation multiplier (`1` disables amplification) |
| `NOCTALIA_RGB_VAL` | `100` | Fixed brightness percentage (`0` keeps palette brightness) |
| `NOCTALIA_RGB_WAIT` | `60` | Seconds to wait for OpenRGB SDK controllers |

---

## Install

Requires OpenRGB (`1.0+`) and `python3` (stdlib only).

### Quickshell

```sh
install -Dm755 quickshell-openrgb-sync.sh ~/.config/hypr/scripts/quickshell-openrgb-sync.sh
cp systemd/openrgb-server.service systemd/quickshell-openrgb-sync.{path,service} ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now openrgb-server.service quickshell-openrgb-sync.path
```

You can also call the script directly from Quickshell (`services/Accent.qml`) with a `#RRGGBB` argument:

```sh
~/.config/hypr/scripts/quickshell-openrgb-sync.sh "#FAA178"
```

### Noctalia

```sh
install -Dm755 noctalia-openrgb-sync.sh ~/.config/hypr/scripts/noctalia-openrgb-sync.sh
cp systemd/openrgb-server.service systemd/noctalia-openrgb-sync.{path,service} ~/.config/systemd/user/
# Optional: update Wants=/Before= in openrgb-server.service to noctalia-openrgb-sync.service
systemctl --user daemon-reload
systemctl --user enable --now openrgb-server.service noctalia-openrgb-sync.path
```

Manual trigger check:

```sh
systemctl --user start quickshell-openrgb-sync.service   # or noctalia-openrgb-sync.service
```

---

## License

MIT
