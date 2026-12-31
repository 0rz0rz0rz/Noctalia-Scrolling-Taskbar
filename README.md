# Scrolling Taskbar

A taskbar for the [Noctalia](https://noctalia.dev) shell that follows Umbriel's scrolling layout: one icon per open window,
in the order the windows sit on screen, and your pinned apps dimmed at the end.

It runs as a **Noctalia plugin**, with Umbriel as the compositor.

<p align="center">
  <img src="scrolling-taskbar/screenshots/sorting.gif" alt="Moving a window across the screen: its taskbar icon moves along. Top: the taskbar, enlarged. Below: the screen." width="768">
</p>

<table>
  <tr>
    <td valign="top"><img src="scrolling-taskbar/screenshots/moving.gif" alt="Dragging a window's icon to a new place: the window moves there" width="400"></td>
    <td valign="top"><img src="scrolling-taskbar/screenshots/menu.png" alt="Right-click menu attached to the bar" width="400"></td>
  </tr>
  <tr>
    <td align="center">Drag an icon and its window moves</td>
    <td align="center">The right-click menu</td>
  </tr>
  <tr>
    <td colspan="2"><img src="scrolling-taskbar/screenshots/drag.gif" alt="Dragging a pinned app to a new place on the taskbar" width="820"></td>
  </tr>
  <tr>
    <td colspan="2" align="center">Drag a pinned app to reorder it</td>
  </tr>
</table>

- **Sorts itself**: icons always follow the window positions, by workspace, column
  and row. Move, open or close a window and the taskbar matches.
- **Mouse**: click to focus, minimize or restore, middle click to close, scroll to
  cycle an app's windows.
- **Drag an icon** to move its window on the screen, also to another workspace. A thin
  line separates the workspaces.
- **Your choice**: all windows, or only those of this workspace or this monitor. A command
  for keybinds focuses the first, second, third... icon.
- **Remembers places**: with **Remember window positions** on (off by default), an app that
  opens again moves back to where it was among the open windows.
- **Pinned apps**: click to launch, drag to reorder. Several windows of a
  pinned app share one icon with a count.
- **Right-click menu** like the stock taskbar's, attached to the bar or floating.
- **Always fits**: icons that do not fit go into a **+N** list at the end, and the focused
  window stays visible.

<a id="install"></a>

## Setup

You need:

- **Noctalia 5.8.0 or newer**: `noctalia --version` tells you.
- **Umbriel** (made for 1.1.0) as your compositor, with its scrolling layout. Under another compositor the taskbar shows no
  windows.
- `git`, `gtk-launch` and `setsid`. On Arch Linux and its relatives: `sudo pacman -S --needed git gtk3 util-linux`

1. Paste these lines into a terminal:

   ```sh
   noctalia msg plugins source add scrolling-taskbar git https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar
   noctalia msg plugins enable 0rz0rz0rz/scrolling-taskbar
   ```
2. Open Noctalia's settings, click your bar (for example **Bar: default**) and add the **Scrolling Taskbar** widget in
   the tab **Widget List**. Your open windows now show up as icons in the bar. If Noctalia's own **Taskbar** is there
   too, you can remove it.
3. To pin an app, right click its icon and choose **Pin**.

**To update**, run `noctalia msg plugins update scrolling-taskbar`. Noctalia also looks for new versions by itself, unless you
switched that off.

**To remove it**, take the widget off your bar and run:

```sh
noctalia msg plugins disable 0rz0rz0rz/scrolling-taskbar
noctalia msg plugins source remove scrolling-taskbar
```

More about the plugin, with all settings, is in its [README](scrolling-taskbar/README.md).

### Without a terminal

This does the same as step 1:

1. Open Noctalia's settings and click **Plugins** on the left.
2. Unfold **Sources**, click **Add Source** and fill in the three fields:

   | Field | What to enter |
   | --- | --- |
   | **Kind** | **Git** |
   | **Source ID** | `scrolling-taskbar` |
   | **Location** | `https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar` |

3. Click **Add Source** to save it.
4. Under **Plugins**, click **Browse Plugins** and search for **Scrolling Taskbar**.
5. Click it, then click **Add to Noctalia**.

### Coming from 0.24 or older

The plugin has a new ID, so repeat steps 1 and 2, and set the settings you had changed again. Your pins and their order are
kept.

### From a folder

For trying out your own changes, Noctalia can run the plugin from a folder:

```sh
git clone https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar ~/Noctalia-Scrolling-Taskbar
noctalia msg plugins source add scrolling-taskbar path ~/Noctalia-Scrolling-Taskbar
noctalia msg plugins enable 0rz0rz0rz/scrolling-taskbar
```

In the settings, that is **Add Source** with the kind **Path** and the folder as the location;
the plugin then appears in the list under **Plugins**, with a switch. Keep the folder. To
update, run `git -C ~/Noctalia-Scrolling-Taskbar pull` and `noctalia msg config-reload`.

## Problems

| Problem | Solution |
| --- | --- |
| **Scrolling Taskbar** is not in the widget list | Run `noctalia msg plugins list`. If the plugin is not in there, or says `disabled`, repeat step 1. |
| The taskbar is on the bar but shows no windows | Check that you are in an Umbriel session: `umbriel windows` lists your windows. |
| Icons are missing or overlap other widgets | See [Problems](scrolling-taskbar/README.md#problems) in the plugin's README. |

## Development

| Path | Content |
| --- | --- |
| [`scrolling-taskbar/`](scrolling-taskbar/README.md) | The plugin: `plugin.toml`, `taskbar.luau` (bar widget), `menu.luau` (menu and lists), `positions.luau` (remembers window positions), `translations/en.json`, images |
| `tests/` | Tests: the plugin's scripts behind a mock Noctalia host, with made-up windows (`windows.json`) |
| `tools/check.py` | Runs every check; GitHub runs it on each push |
| `catalog.toml` | What Noctalia reads to install the plugin by its link; written by `tools/catalog.py` |

```sh
python3 tools/check.py               # all tests and checks
python3 tools/check.py menu drag     # only tests/test_menu.py and tests/test_drag.py
```

It needs Python 3.11+ and [`luau`](https://github.com/luau-lang/luau/releases), and also
uses `ruff`, `noctalia plugins lint` and the community repository's validator when they
are there. To run the plugin from a checkout, [install it from the folder](#from-a-folder).
After a change to `plugin.toml`, run `noctalia msg config-reload`.

- After a new version or another change at the top of `plugin.toml`, run
  `python3 tools/catalog.py`: it writes `catalog.toml`. The checks fail when it is out of date.
- Keep `plugin.toml` inside `scrolling-taskbar/`: Noctalia looks for plugins in the
  subfolders of a source.
- Noctalia's plugin page shows only images inside the plugin folder, and only the first
  frame of a GIF, so the GIFs start in the middle of the action.

## License

The code is under the [MIT License](LICENSE). The app icons in the pictures are from KDE's
[Breeze icons](https://invent.kde.org/frameworks/breeze-icons) (LGPL-3.0-or-later).
