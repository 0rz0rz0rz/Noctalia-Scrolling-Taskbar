# Scrolling Taskbar

A Noctalia bar widget for the Umbriel scrolling layout: one icon tile per open
window, ordered by position in the scrolling layout (column/row; x/y for the
floating tail). Pinned apps that are not open sit dimmed at the end.

- Left-click focuses / minimizes / restores a window, middle-click closes it
  (disable with `middle_click_close`), wheel scroll cycles an app's windows in
  strip order.
- A pinned app with several windows open merges into one tile with a count.
- Drag reorders the pinned tiles; the order persists.
- Right-click opens a menu: pin/unpin, minimise/restore, close, close-all.
- The width budget is derived from the live bar config on every update; tiles
  that do not fit are hidden, never cut off — except the focused window's
  tile, which stays visible: the strip's window start slides forward, tiles
  never reorder.
- A failed launch or window action shows a visible status label on the bar
  until the next window event.

## Requirements

- Noctalia 5.x with plugin API 54+ (built and tested on 5.8.0).
- The Umbriel compositor: tiles read window positions from its scrolling
  layout.

## Install

The repo root is the plugin source root: the scanner reads
`scrolling-taskbar/plugin.toml`. Point a source at the repo root, not at the
`scrolling-taskbar/` subdir.

**Git source (recommended):**

1. Settings → Plugins → **Add source** → git →
   `https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar`
2. Enable **Scrolling Taskbar** with its toggle.
3. Add the bar widget from the add-widget picker (id
   `local/scrolling-taskbar:taskbar`).

**Download / clone + path source:**

1. `git clone https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar` (or
   download the ZIP and unpack it).
2. Settings → Plugins → **Add source** → local directory → the repo root.
3. Enable + add the widget as above.

Command-line equivalents:

```bash
noctalia msg plugins source add scrolling-taskbar git https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar
# or a path source:
noctalia msg plugins source add scrolling-taskbar path ~/Noctalia-Scrolling-Taskbar
noctalia msg plugins enable local/scrolling-taskbar
```

## Settings

Plugin-level, edited under Settings → Plugins (gear on the plugin row):

| Key                      | Default | Meaning                                               |
| ------------------------ | ------- | ----------------------------------------------------- |
| `icon_size`              | 16      | Icon/tile edge in px                                  |
| `item_spacing`           | 16      | Gap between tiles in px                               |
| `pinned_opacity`         | 0.5     | Dimming for pinned-not-open tiles (0-1)               |
| `show_active_indicator`  | true    | Dot overlapping the focused window's icon             |
| `active_indicator_color` | primary | Palette role token or `#RRGGBB`                       |
| `auto_sort`              | true    | Order tiles by scrolling-layout position              |
| `scroll_cycle`           | true    | Wheel over a tile cycles the app's windows            |
| `merge_multi_window`     | true    | One tile with a count per multi-window pin            |
| `show_tooltips`          | false   | Window titles and hints as hover tooltips             |
| `middle_click_close`     | true    | Middle-click on a tile closes its window; off = no-op |

## Right-click menu

- A tile right-click opens a plugin-drawn layer popup (pin/unpin,
  minimise/restore, close, close-all); the menu hides on pick. Noctalia 5.8.0
  has no context-menu API for bar widgets, so this is a layer surface.
- Dismiss: pick an entry, left-click anywhere outside the popup (a transparent
  catcher layer sits under it), or re-right-click any tile.
- Known gaps in 5.8.0: no Esc (layers have no script key path — close by
  picking, outside click, re-right-click, or
  `noctalia msg plugin local/scrolling-taskbar:menu all ping hide`); the menu
  cannot open at the click point (pointer coords never reach widget scripts);
  right-clicks below the bar strip are swallowed by the catcher, and a
  right-click on the bar's dead zone opens the control center.

## Strip width

No knobs: the budget is derived from the live bar config on every update —
widget widths by type, groups expanded (members + padding + border), spacers
by their length, disabled widgets skipped. Budget = the space left of the
center group minus the other start widgets, gaps, a 32px safety margin, and
the bar's content padding when it touches the screen edge (margin_ends = 0);
tiles past it are hidden, not clipped — except the active window's tile: when
the prefix would hide it, the window start slides forward until it is drawn
(the order of tiles never changes; an active tile wider than the budget is
never drawn).

## Layout (for contributors)

- `scrolling-taskbar/` — the plugin: `plugin.toml` (manifest, id
  `local/scrolling-taskbar`), `taskbar.luau` (bar widget entry), `menu.luau`
  - `menu-dismiss.luau` (right-click menu layers), `translations/en.json`
  (every user-visible string — settings labels, menu rows, status labels,
  tooltips — goes through tr()/trp() with its key there).
- The source root is a container of plugin subdirs: the scanner only reads
  `<subdir>/plugin.toml`. Never move plugin.toml to the repo root.

## Testing

- Offline (no bar reload needed), from the repo root:
  `luau scrolling-taskbar/taskbar.luau` and `luau scrolling-taskbar/menu.luau`
  (syntax + bare run).
- The author also runs manifest checks, a translation key-sync check, and
  host-mocking replica tests from a local probes folder; they are
  development-only and not part of this repo.

## License

MIT © 2026 0rz0rz0rz — see [LICENSE](LICENSE).
