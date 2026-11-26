# Overview (gregoire.overview)

Gregor's own fork of [Exposé for Omarchy](https://github.com/kristofferR/omarchy-expose)
6.0.1 (MIT, Kristoffer Risanger; itself based on Bird's Eye by Harel Malka; see LICENSE),
married to omacast:

- Exposé's grid of every window on every workspace, workspace strip, Quick Look, settings.
- Typing filters windows **and** shows omacast's apps and Omarchy commands in a panel
  under the search field (instant results from the desktop entries first, then omacast's
  ranked answer over `omarchy-shell omacast call rootSearch.search`).
- Windows Hyprland will not capture (scrolled off-screen in the scrolling layout, or on a
  hidden workspace) show their **last seen** still instead of "Live preview unavailable".

## Keys

| Key | Action |
| --- | --- |
| Super, Super (double tap) | Open / close (binding in `~/.config/hypr/bindings.lua`) |
| type | Filter windows + search apps/commands |
| Tab | With results showing: move between the window grid and the app panel (otherwise: scope) |
| ↑ / ↓ | In the panel: choose a row (↑ on the first row goes back to the grid) |
| Enter | Window selected: open it. Panel focused, or no window matches: open the app / run the command |
| Shift+Enter | Start a new window of the selected app |
| Esc | Leave the panel, then close |

Everything else is Exposé's (arrows, Space Quick Look, Shift+Q, 1–0, Settings in the footer).
Hot corners are off by default here so they do not double-fire with Exposé.

## Last-seen previews

Hyprland 0.56 drops window-capture frames for windows that do not overlap a monitor
(`ScreenshareManager.cpp`). `snapshot-windows` keeps a ~640 px JPEG of every window that is
on screen, by its foreign-toplevel id (`grim -T`, so the window itself, not what covers it),
in `$XDG_RUNTIME_DIR/gregoire-overview/frames` (RAM, private, gone at logout). It runs
on Hyprland window events (throttled to one run per ~0.8 s, a window at most every 3 s),
plus every 45 s while the desktop is in use; never while the overview is open or hyprlock
runs. Frames of closed windows are deleted.

## Settings

`appSource` on this plugin's entry in `~/.config/omarchy/shell.json`: `"omacast"` (default)
or `"omarchy"` (desktop entries only, no omacast IPC).

IPC: `omarchy-shell goverview toggle|open|close|filter <text>|apps|launchApp|snapshot|frames`
plus every Exposé setting command (`omarchy-shell goverview backgroundBlur 4`, …).

## Revert

Double-Super back to Exposé: set `DOUBLE_SUPER_OVERLAY = "expose.window-overview"` in
`~/.config/hypr/bindings.lua` (or restore `bindings.lua.bak-overview`), then `hyprctl reload`.
Remove entirely: `omarchy plugin disable gregoire.overview`, delete this folder.

## Speed (0.2.2)

The overview opens without animations and without waiting on the blur setup:

- No open/close/Quick Look/drag animations by default. Set `"animations": true` on this plugin's entry in `shell.json` to bring them back (the Exposé animation style and timings then apply).
- The grid's window is created once and stays mapped (transparent and click-through) while closed, so opening only builds the cards and shows it.
- The blur session (`background-blur-session`) runs alongside opening instead of before it.
