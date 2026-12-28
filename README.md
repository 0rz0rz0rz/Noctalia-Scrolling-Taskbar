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
- **Drag an icon** to move its window on the screen, also to another workspace. A thin
  line separates the workspaces.
- **Your choice**: all windows, or only those of this workspace or this monitor. A command
  for keybinds focuses the first, second, third... icon.
- **Remembers places** (optional): an app that opens again moves back to where it was
  among the open windows.
- **Pinned apps**: click to launch, drag to reorder. Several windows of a
  pinned app share one icon with a count.
- **Right-click menu** like the stock taskbar's, attached to the bar or floating.
- **Always fits**: icons that do not fit go into a **+N** list at the end, and the focused
  window stays visible.

Drag an icon and its window moves:

![Dragging a window's icon to a new place: the window moves there](scrolling-taskbar/screenshots/moving.gif)

Drag a pinned app to reorder it:

![Dragging a pinned app to a new place on the taskbar](scrolling-taskbar/screenshots/drag.gif)

The right-click menu:

<img src="scrolling-taskbar/screenshots/menu.png" width="384" alt="Right-click menu attached to the bar">

Usage, all settings and the menu options are in the
[plugin manual](scrolling-taskbar/README.md).

## Requirements

- Noctalia 5.8.0 or newer (plugin API 54).
- The Umbriel compositor: the taskbar reads the window positions from its
  scrolling layout.
- `gtk-launch` and `setsid` to start pinned apps.

## Install

The repo root is the plugin source root: the scanner reads
`scrolling-taskbar/plugin.toml`. Point a source at the repo root, not at the
`scrolling-taskbar/` subdir.

**Git source (recommended):**

1. Settings → Plugins → **Add source** → git →
   `https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar`
2. Enable **Scrolling Taskbar** with its toggle.
3. Add the bar widget from the add-widget picker (id
   `0rz0rz0rz/scrolling-taskbar:taskbar`).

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
noctalia msg plugins enable 0rz0rz0rz/scrolling-taskbar
```

Coming from 0.24 or older? The ID was `local/scrolling-taskbar`: enable the plugin and add
its widget again. Pins and their order are kept.

## Development

| Path | What it is |
| --- | --- |
| `scrolling-taskbar/` | the plugin: `plugin.toml`, `taskbar.luau` (bar widget), `menu.luau` (menu and lists), `translations/en.json`, manual, images |
| `tests/` | the plugin's scripts behind a mock Noctalia host, with made-up windows (`windows.json`) |
| `tools/check.py` | runs every check; GitHub runs it on each push |

```sh
python tools/check.py                # everything
python tools/check.py menu drag      # only tests/test_menu.py and tests/test_drag.py
```

It needs Python 3.11+ and [`luau`](https://github.com/luau-lang/luau/releases), and also
uses `ruff`, `noctalia plugins lint` and the community repository's validator when they
are there. To run the plugin from a checkout, add the repository folder as a path source.
After a change to `plugin.toml`, run `noctalia msg config-reload`.

- Keep `plugin.toml` inside `scrolling-taskbar/`: Noctalia looks for plugins in the
  subfolders of a source.
- Noctalia's plugin page shows only images inside the plugin folder, and only the first
  frame of a GIF, so the GIFs start in the middle of the action.

## License

MIT © 2026 0rz0rz0rz — see [LICENSE](LICENSE).
