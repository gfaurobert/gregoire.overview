# Overview

I was missing GNOME's Super-tap overview: tap Super, see every window from every workspace, and start typing to launch an app. So I merged [Exposé for Omarchy](https://github.com/kristofferR/omarchy-expose) and [omacast](https://github.com/typecraft-dev/oma-cast) into one Omarchy plugin.

This is a fork of Exposé 6.0.1 (MIT, Kristoffer Risanger), itself based on [Bird's Eye](https://github.com/harel/omarchy-birdseye) by Harel Malka. See [LICENSE](LICENSE).

<img width="1920" height="1080" alt="image" src="https://github.com/user-attachments/assets/420f0b28-3041-4646-a07d-70c7ddf8971c" />


## Features

- A grid of every window from every workspace, with live previews when Hyprland can capture them, last-seen snapshots when it cannot, and the app icon as a fallback.
- The search field is for launching only. Typing asks [omacast](https://github.com/typecraft-dev/oma-cast) for apps and Omarchy commands, with an icon on every row, and never hides windows.
- Keyboard-first: arrows move between windows, Tab reaches the app panel, Enter opens the selection, Escape closes.
- Opens instantly, in about 130 ms on a ThinkPad T490, with no animations by default.

## Install

```sh
omarchy plugin add https://github.com/gfaurobert/gregoire.overview.git --enable
```

Or clone this repository into `~/.config/omarchy/plugins/gregoire.overview` and run `omarchy plugin enable gregoire.overview`. The folder name must match the plugin id. Do not symlink the folder: Omarchy rejects plugin trees that contain symlinks.

Then bind a key. A simple mapping is:

```lua
o.bind("SUPER + A", "Overview", hl.dsp.event("gregoire.overview:toggle"))
```

For a GNOME-style Super tap, Hyprland cannot reliably treat Super alone as a bind, so use a raw `input.keyboard.key` handler in `~/.config/hypr/bindings.lua`. A tap is a press shorter than 250 ms with no other key. Set `EXPOSE_TAPS` to `1` for a single tap, or `2` for a double tap. Super+key combos such as Super+Q never fire it. Then run `hyprctl reload`:

```lua
local EXPOSE_SUPER_L = 133      -- XKB keycode for Super_L (libinput 125 + 8)
local EXPOSE_TAP_MAX_MS = 250
local EXPOSE_DOUBLE_MAX_MS = 320
local EXPOSE_TAPS = 1           -- 1 = single tap, 2 = double tap

local down_at, tap_broken, first_tap_at
local last_keycode, last_time, last_state

hl.on("input.keyboard.key", function(keycode, time_ms, state)
  if keycode == last_keycode and time_ms == last_time and state == last_state then
    return
  end
  last_keycode, last_time, last_state = keycode, time_ms, state

  if keycode ~= EXPOSE_SUPER_L then
    if state == 1 then
      tap_broken = true
      first_tap_at = nil
    end
    return
  end

  if state == 1 then
    down_at = time_ms
    tap_broken = false
  elseif state == 0 and down_at then
    if not tap_broken and (time_ms - down_at) <= EXPOSE_TAP_MAX_MS then
      if EXPOSE_TAPS == 1 or (first_tap_at and (time_ms - first_tap_at) <= EXPOSE_DOUBLE_MAX_MS) then
        hl.dispatch(hl.dsp.event("gregoire.overview:toggle"))
        first_tap_at = nil
      else
        first_tap_at = time_ms
      end
    else
      first_tap_at = nil
    end
    down_at = nil
    tap_broken = false
  end
end)
```

You can also toggle it with `omarchy-shell goverview toggle`.

## Keys

| Key | Action |
| --- | --- |
| Super (or your bind) | Open / close |
| Type | Search apps and commands. Windows stay in the grid |
| Tab | With results showing: move between the window grid and the app panel. Otherwise: switch workspace scope |
| ↑ / ↓ | In the panel: choose a row (↑ on the first row returns to the grid) |
| Enter | Window selected: focus it. Panel focused: open the app or run the command |
| Shift+Enter | Start a new window of the selected app |
| Esc | Leave the panel, then close |
| Arrows, Space, 1–0, Shift+Q | Exposé's window navigation, Quick Look, workspaces, and close-window |

Hot corners are off by default so they do not double-fire if Exposé is also installed. Turn them on in Settings.

## Settings

On this plugin's entry in `~/.config/omarchy/shell.json`:

```json
{
  "id": "gregoire.overview",
  "appSource": "omacast",
  "animations": false
}
```

- `appSource`: `"omacast"` (default) uses omacast's ranked results over its IPC, with desktop entries as a fallback while that answer is on its way. `"omarchy"` uses desktop entries only, with no omacast IPC.
- `animations`: set to `true` to restore Exposé's open, close, Quick Look, and drag animations. Omarchy's own `omarchy toggle animations` (reduce motion) is still honoured either way.

Background, workspace strip, and the other Exposé options are in the in-overview Settings panel, or over IPC (`omarchy-shell goverview backgroundBlur 4`, and so on).

## Speed

The overview opens without animations and without waiting on the blur setup:

- The first frame is the final frame. Opening, closing, Quick Look, card moves, and drags are instant unless `"animations": true` is set.
- The grid's window is created once and stays mapped (transparent and click-through) while closed, so opening only builds the cards and shows it.
- The blur session (`background-blur-session`) runs alongside opening instead of before it.

## Known limitations

- Hyprland will not capture a window that does not overlap a monitor (for example one scrolled off-screen, or on a hidden workspace). Those cards show a last-seen still taken with `grim -T` into `$XDG_RUNTIME_DIR/gregoire-overview/frames` (RAM, private, gone at logout), or the app icon if no still exists yet. Snapshots run on window events while the overview is closed, never while it is open or the session is locked.
- The app panel shows omacast's apps and Omarchy commands only. Built-in omacast rows such as Clipboard History, Emoji & Symbols, calculator results, and web-search fallbacks are left out.

## Dependencies

Omarchy (omarchy-shell) and Hyprland. `jq`, GNU `timeout`, and `flock` are used by the blur session. `grim` is used for last-seen snapshots. Ranked search needs [omacast](https://github.com/typecraft-dev/oma-cast) installed and enabled; without it, or with `"appSource": "omarchy"`, the panel still lists desktop entries.

The plugin does not edit your Hyprland bindings, and it does not write outside its own settings in `~/.config/omarchy/shell.json` and temporary files under `$XDG_RUNTIME_DIR`. While open it may temporarily adjust Hyprland's blur size, and it restores the previous values when you close it.

## Remove

```sh
omarchy plugin remove gregoire.overview --yes
```

If you added the Super-tap handler or another bind, delete that from `~/.config/hypr/bindings.lua` and run `hyprctl reload`. Temporary preview frames disappear at logout.

## License

MIT. This plugin keeps Exposé's copyright and permission notice:

Copyright (c) 2026 Harel Malka, kristofferR, and Gregor Faurobert.
