# noctalia-openrgb-sync

Drive your RGB hardware from your wallpaper. When
[Noctalia](https://github.com/noctalia-dev/noctalia-shell) regenerates its
Material You palette from the current wallpaper, this pushes the new colour to
OpenRGB, so the LEDs in the case track whatever is on screen.

Two files and a shell script. No daemon.

## How it hangs together

```
wallpaper  →  Noctalia extracts a Material You palette
           →  rewrites ~/.config/hypr/noctalia.lua   ← the trigger, and the colour source
           →  systemd .path unit fires
           →  this script reads the colour, amplifies it, sends it over the OpenRGB SDK socket
```

Noctalia's `hyprland` template rewrites `noctalia.lua` on every palette change,
which makes it both a reliable trigger and a plain-text source for the colour —
no IPC, no polling.

The colour is sent to the **OpenRGB SDK socket** (`localhost:6742`) rather than
by grabbing the devices directly, so this does not fight a running OpenRGB GUI
for hardware access.

## The gain, and why it is a multiplier

Material You dark palettes are deliberately washed out — `secondary` sits near
5% saturation — so the colour needs amplifying before it is worth sending to an
LED.

`GAIN` **multiplies** saturation instead of forcing a floor, and the distinction
is the whole point. A floor takes the residual tint of a near-greyscale
wallpaper — meaningless noise — and blows it up into a fully saturated colour
that matches nothing on screen. With a gain, washed-out palettes stay washed out
and only wallpapers that actually carry colour drive vivid LEDs.

## Configuration

Environment variables, all optional:

| variable | default | meaning |
| --- | --- | --- |
| `NOCTALIA_RGB_ROLE` | `primary` | which palette colour drives the LEDs: `primary`, `secondary`, `surface`, `error`. `primary` is what Hyprland paints the active window border with, so the LEDs track the focused window. |
| `NOCTALIA_RGB_SERVER` | `localhost:6742` | OpenRGB SDK server |
| `NOCTALIA_RGB_GAIN` | `3` | saturation multiplier; `1` disables amplification |
| `NOCTALIA_RGB_VAL` | `100` | fixed brightness, percent; `0` keeps the palette's own |

Set them in a drop-in:

```sh
systemctl --user edit noctalia-openrgb-sync.service
# [Service]
# Environment=NOCTALIA_RGB_ROLE=secondary
```

## Install

Needs OpenRGB with its SDK server enabled, and `python3` (stdlib only).

```sh
install -Dm755 noctalia-openrgb-sync.sh ~/.config/hypr/scripts/noctalia-openrgb-sync.sh
cp systemd/noctalia-openrgb-sync.{path,service} ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now noctalia-openrgb-sync.path
```

Change your wallpaper and the LEDs follow. To check by hand:

```sh
systemctl --user start noctalia-openrgb-sync.service
```

The script retries the SDK connection for a minute before giving up — at login
OpenRGB is often still enumerating devices when the palette lands.

## License

MIT
