# Scrolling Taskbar

A [Noctalia](https://github.com/noctalia-dev/noctalia) bar widget for the Umbriel
scrolling layout: one icon per open window, in the order the windows sit on screen,
and your pinned apps dimmed at the end.

![Moving a window across the screen: its taskbar icon moves along](scrolling-taskbar/screenshots/sorting.gif)

*Move a window and its icon moves with it. Top: the taskbar, enlarged. Below: the screen.*

**[Install it in two steps](#install)** · [Manual](scrolling-taskbar/README.md)

- **Sorts itself**: icons always follow the window positions, by workspace, column
  and row. Move, open or close a window and the taskbar matches.
- **Mouse**: click to focus, minimize or restore, middle-click to close, scroll to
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

Drag an icon and its window moves:

![Dragging a window's icon to a new place: the window moves there](scrolling-taskbar/screenshots/moving.gif)

Drag a pinned app to reorder it:

![Dragging a pinned app to a new place on the taskbar](scrolling-taskbar/screenshots/drag.gif)

The right-click menu:

<img src="scrolling-taskbar/screenshots/menu.png" width="384" alt="Right-click menu attached to the bar">

Usage, all settings and the menu options are in the
[plugin manual](scrolling-taskbar/README.md).

## Install

Two steps: add the plugin to Noctalia, then put it on your bar.

**Before you start**, check that you have:

- **Noctalia 5.8.0 or newer**: `noctalia --version` tells you.
- **Umbriel** (made for 1.1.0) as your compositor, with its scrolling layout. Under another
  compositor the taskbar shows no windows.
- **git**, `gtk-launch` and `setsid`. On Arch: `sudo pacman -S --needed git gtk3 util-linux`

### 1. Add the plugin

Do this in Noctalia's settings **or** in the terminal. Both do the same.

**In Noctalia's settings**

1. Open the settings and click **Plugins** on the left.
2. Unfold **Sources** and click **Add Source**.
3. Fill in the three fields:

   | Field | What to enter |
   | --- | --- |
   | **Kind** | **Git** |
   | **Source ID** | `scrolling-taskbar` |
   | **Location** | `https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar` |

4. Click **Add Source** to save it.
5. Under **Plugins**, click **Browse Plugins** and search for **Scrolling Taskbar**.
6. Click it, then click **Add to Noctalia**.

**Or in the terminal**

```sh
noctalia msg plugins source add scrolling-taskbar git https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar
noctalia msg plugins enable 0rz0rz0rz/scrolling-taskbar
```

The first command tells Noctalia where the plugin is, the second one downloads it and turns
it on.

### 2. Put it on your bar

1. Open Noctalia's settings and click your bar on the left, for example **Bar: default**.
2. Open the tab **Widget List**.
3. Choose where the taskbar should sit: **Start**, **Center** or **End**. Click **Add
   Widget** there.
4. Search for **Scrolling Taskbar** and click it.

Done: your open windows now show up as icons on the bar. If Noctalia's own **Taskbar** is on
the bar too, you can remove it.

### What next?

- **Pin an app**: right-click its icon and choose **Pin**.
- **Change the settings**: Settings → **Plugins** → the gear next to **Scrolling Taskbar**.
- **Everything else** is in the [manual](scrolling-taskbar/README.md).

### If something is wrong

| What you see | What to do |
| --- | --- |
| **Scrolling Taskbar** is not in the widget list | Run `noctalia msg plugins list`. If the plugin is not in there, or says `disabled`, repeat step 1. |
| The taskbar is on the bar but shows no windows | Check that you are in an Umbriel session: `umbriel windows` lists your windows. |
| Icons are missing or overlap other widgets | See [Troubleshooting](scrolling-taskbar/README.md#troubleshooting) in the manual. |

### Update

Noctalia looks for new versions by itself, unless you changed **Auto-Update Plugins** (under
**Plugins** → **Sources**). To update now:

```sh
noctalia msg plugins update scrolling-taskbar
```

Coming from 0.24 or older? The plugin has a new ID, so add it again (step 1), put it on your
bar again (step 2), and set the settings you had changed again. Your pins and their order are
kept.

### Uninstall

Remove the widget from your bar. Then turn the plugin off and remove its source under
**Plugins** in the settings, or run:

```sh
noctalia msg plugins disable 0rz0rz0rz/scrolling-taskbar
noctalia msg plugins source remove scrolling-taskbar
```

### Install from a folder instead

For trying out your own changes, Noctalia can run the plugin from a folder:

```sh
git clone https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar ~/Noctalia-Scrolling-Taskbar
noctalia msg plugins source add scrolling-taskbar path ~/Noctalia-Scrolling-Taskbar
noctalia msg plugins enable 0rz0rz0rz/scrolling-taskbar
```

In the settings, that is **Add Source** with the kind **Path** and the folder as the location;
the plugin then appears in the list under **Plugins**, with a switch. Keep the folder. To
update, run `git -C ~/Noctalia-Scrolling-Taskbar pull` and `noctalia msg config-reload`.

## Development

| Path | What it is |
| --- | --- |
| `scrolling-taskbar/` | the plugin: `plugin.toml`, `taskbar.luau` (bar widget), `menu.luau` (menu and lists), `positions.luau` (remembers window positions), `translations/en.json`, manual, images |
| `tests/` | the plugin's scripts behind a mock Noctalia host, with made-up windows (`windows.json`) |
| `tools/check.py` | runs every check; GitHub runs it on each push |
| `catalog.toml` | what Noctalia reads when someone adds this repository as a Git source; written by `tools/catalog.py` |

```sh
python tools/check.py                # everything
python tools/check.py menu drag      # only tests/test_menu.py and tests/test_drag.py
```

It needs Python 3.11+ and [`luau`](https://github.com/luau-lang/luau/releases), and also
uses `ruff`, `noctalia plugins lint` and the community repository's validator when they
are there. To run the plugin from a checkout, [install it from the folder](#install-from-a-folder-instead).
After a change to `plugin.toml`, run `noctalia msg config-reload`.

- After a new version or another change at the top of `plugin.toml`, run
  `python tools/catalog.py`: it writes `catalog.toml`. The checks fail when it is out of date.
- Keep `plugin.toml` inside `scrolling-taskbar/`: Noctalia looks for plugins in the
  subfolders of a source.
- Noctalia's plugin page shows only images inside the plugin folder, and only the first
  frame of a GIF, so the GIFs start in the middle of the action.

## License

MIT © 2026 0rz0rz0rz — see [LICENSE](LICENSE).

The MIT license covers the code. App icons, logos and the wallpaper shown in the
screenshots belong to their respective owners.
