# Scrolling Taskbar

A [Noctalia](https://github.com/noctalia-dev/noctalia) bar widget for the Umbriel
scrolling layout: one icon per open window, in the order the windows sit on screen,
and your pinned apps dimmed at the end.

![Moving a window across the screen: its taskbar icon moves along](scrolling-taskbar/screenshots/sorting.gif)

*Move a window and its icon moves with it. Top: the taskbar, enlarged. Below: the screen.*

- **Sorts itself**: icons always follow the window positions, by workspace, column
  and row. Move, open or close a window and the taskbar matches.
- **Mouse**: click to focus, minimize or restore, middle-click to close, scroll to
  cycle an app's windows.
- **Pinned apps**: click to launch, drag the icon to reorder. Several windows of a
  pinned app share one icon with a count.
- **Right-click menu** like the stock taskbar's, attached to the bar or floating.
- **Always fits**: icons that do not fit are hidden, never cut off, and the focused
  window stays visible.

Drag a pinned app to reorder it:

![Dragging a pinned app to a new place on the taskbar](scrolling-taskbar/screenshots/drag.gif)

The right-click menu:

<img src="scrolling-taskbar/screenshots/menu.png" width="384" alt="Right-click menu attached to the bar">

Usage, all settings and the menu options are in the
[plugin manual](scrolling-taskbar/README.md).

## Requirements

- Noctalia 5.x with plugin API 54 or newer (built and tested on 5.8.0).
- The Umbriel compositor: the taskbar reads the window positions from its
  scrolling layout.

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

## Layout (for contributors)

- `scrolling-taskbar/` is the plugin:
  - `plugin.toml`: manifest, id `local/scrolling-taskbar`
  - `taskbar.luau`: the bar widget
  - `menu.luau`: the right-click menu panel
  - `translations/en.json`: every user-visible string, used through tr()/trp()
  - `README.md`, `screenshots/`, `thumbnail.webp`: the manual and its images.
    Noctalia's plugin page only shows images stored inside the plugin folder, and
    only the first frame of a GIF, so the GIFs start in the middle of the action.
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
