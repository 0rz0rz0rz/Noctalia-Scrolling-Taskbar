# Scrolling Taskbar

A taskbar for Umbriel's scrolling layout: one icon per open window, in the order the
windows sit on screen, and your pinned apps dimmed at the end. Move a window and its icon
moves along; drag an icon and its window moves.

![Moving a window across the screen: its taskbar icon moves along](screenshots/sorting.gif)

*Top: the taskbar, enlarged. Below: the screen.*

## Plugin

| Field | Value |
| --- | --- |
| ID | `0rz0rz0rz/scrolling-taskbar` |
| Entries | Bar widget: `taskbar`; panel: `menu`; service: `positions` |
| Version | `0.27.0` |
| Needs Noctalia | `5.8.0` or newer (plugin API 54) |
| Made for Umbriel | `1.1.0` |

## Requirements

- `umbriel`, the compositor: the taskbar reads the window positions of its scrolling
  layout. In another session it shows no windows.
- `sh`, `setsid` (util-linux) and `gtk-launch` (GTK 3) start pinned apps.
- `noctalia` on `PATH`: Pin and Unpin save the pin list with it.

## Setup

1. Install the plugin: [how](https://github.com/0rz0rz0rz/Noctalia-Scrolling-Taskbar#setup). If it is already in
   Noctalia's list, enable it in the settings under **Plugins**.
2. Open Noctalia's settings, click your bar (for example **Bar: default**) and add the **Scrolling Taskbar** widget
   (`taskbar`) in the tab **Widget List**. Your open windows now show up as icons in the bar.

## Usage

| Do this | On an open window | On a pinned app that is not open |
| --- | --- | --- |
| Click | Focuses it; restores it if minimized; minimizes it if focused and Umbriel allows it | Launches it |
| Middle click | Closes it | - |
| Right click | Opens the menu | Opens the menu |
| Scroll | Cycles through the app's windows | - |
| Drag | Moves the window | Moves the pin |

- **Several windows**: a pinned app with more than one window shares one icon with
  a count. It acts on the app's focused window, else on the leftmost one.
- **Marks on an icon**: a dot for the focused window, a small minus badge for a
  minimized one, a dot in the error color for one that asks for attention.
- **Fewer icons**: **Only this workspace** and **Only this monitor** in the settings hide the
  other windows. A pinned app that is open elsewhere then looks like one that is not open;
  a click on it goes to its window.
- **+N**: icons that do not fit are hidden, and **+N** at the end counts them. Click it
  for a list, and pick a window to focus it or a pinned app to launch it. The focused
  window always keeps its icon.

This command opens the same list with all windows, for a keybind for example:

```sh
noctalia msg panel-toggle 0rz0rz0rz/scrolling-taskbar:menu
```

### Keyboard shortcuts

This command focuses the third icon from the left. On an icon with a count, repeating it
goes through the app's windows; a pinned app that is not open is launched:

```sh
noctalia msg plugin 0rz0rz0rz/scrolling-taskbar:taskbar focused focus 3
```

`focused` picks the taskbar on the monitor you are on. The plugin adds no shortcut of its
own; bind the command in Umbriel (pick free combinations, `Mod+1` is often the first
workspace):

```toml
[keybinds]
"Mod+Alt+1" = "spawn noctalia msg plugin 0rz0rz0rz/scrolling-taskbar:taskbar focused focus 1"
"Mod+Alt+2" = "spawn noctalia msg plugin 0rz0rz0rz/scrolling-taskbar:taskbar focused focus 2"
```

### Sorting

The icons follow the window positions: by workspace, then column from left to right, then
row from top to bottom. A thin line separates two workspaces. Floating windows come last,
by their position on screen.

### Moving windows

![Dragging a window's icon to a new place: the window moves there](screenshots/moving.gif)

Drag the icon of an open window. A gap opens where it will land; letting go off the bar
cancels. Drop it between the icons of another workspace, on that side of the line, and the
window moves there; Umbriel then switches to that workspace. Drag further right, past your
last window and the line before the pinned apps, and a slot with a **+** opens: dropping there moves the window
to the first empty workspace of that monitor. Stacked windows move together. Floating
windows and icons with a count cannot be dragged.

### Remembering window positions

Turn on **Remember window positions** in the settings (off by default), and an app that
opens again moves back to its last place: a chat you keep left of the browser returns to
the left of the browser. There is nothing to set up, the last place is where you last had
the window. The taskbar remembers which app was left of which, so it also works while some
of them are closed.

- Umbriel first opens the window next to the focused one, so you see it move over.
- Only the first window of an app goes to its place; further ones open as usual. Floating
  windows, dialogs and windows that open in the background are left alone.
- The place counts within the workspace the window opens on. For a fixed workspace, use
  `default_workspace` in a window rule of Umbriel.
- What is open before Noctalia starts is not moved.
- **Forget Position** in the [right-click menu](#right-click-menu): the app opens as usual the next time, and
  is remembered from there.

### Reordering pinned apps

![Dragging a pinned app to a new place on the taskbar](screenshots/drag.gif)

Drag the icon of a pinned app that is not open. The order is saved and is the same on
every bar with this taskbar.

### Right-click menu

![Right-click menu attached to the bar](screenshots/menu.png)

It offers, whichever apply: **Pin** or **Unpin**, the app's own actions ("New Window", ...),
**Minimise** or **Restore**, **Close** and **Close All**. With **Remember window positions**
on, there is also [**Forget Position**](#remembering-window-positions). **Plugin Settings**
opens the [settings](#settings) of the taskbar. Close the menu by picking an
entry, with Esc, by clicking elsewhere, or with another right click on the same icon.

## Settings

Right-click an icon and choose **Plugin Settings**, or open Noctalia's settings under
**Plugins** and click the gear next to **Scrolling Taskbar**. The
bold name is the one you see there:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `icon_size` | `int` | `16` | **Icon size**: size of the icons in pixels, 12 to 48. |
| `item_spacing` | `int` | `16` | **Tile spacing**: space between two icons in pixels, 0 to 48. |
| `pinned_opacity` | `double` | `0.5` | **Pinned tile dimming**: opacity of pinned apps that are not open, 0 to 1. |
| `show_active_indicator` | `bool` | `true` | **Active window dot**: dot on the focused window's icon. |
| `active_indicator_color` | `color` | `primary` | **Active dot color**: a theme color or `#RRGGBB`. |
| `auto_sort` | `bool` | `true` | **Position sort**: order the icons by window position. Off: the last focused window first. |
| `only_this_workspace` | `bool` | `false` | **Only this workspace**: show only the windows of the workspace you are on (with several monitors: of each visible one). |
| `only_this_monitor` | `bool` | `false` | **Only this monitor**: show only the windows on the monitor of the bar. |
| `workspace_separators` | `bool` | `true` | **Workspace lines**: a thin line between two workspaces. Needs **Position sort**. |
| `pin_separator` | `bool` | `true` | **Pinned apps line**: a thin line between the open windows and the pinned apps that are not open. |
| `drag_windows` | `bool` | `true` | **Drag windows**: dragging an icon moves its window. Needs **Position sort**. |
| `remember_positions` | `bool` | `false` | **Remember window positions**: a reopened app moves back to its last place among the open windows. |
| `scroll_cycle` | `bool` | `true` | **Scroll window cycling**: scrolling over an icon cycles through the app's windows. |
| `merge_multi_window` | `bool` | `true` | **Merge pinned windows**: one icon with a count for a pinned app with several windows. |
| `max_width` | `int` | `0` | **Maximum width**: how long the taskbar may get in pixels, up to 4000. 0 works it out from the bar. |
| `show_tooltips` | `bool` | `false` | **Tooltips**: window titles and hints when hovering an icon. |
| `middle_click_close` | `bool` | `true` | **Middle-click close**: a middle click closes the window. |

Noctalia adds its own settings for the menu: **Placement** (**Attached** to the bar, or a
**Floating** card), **Open Near Clicked Widget**, and **Position** and **Layer** when
floating.

## Problems

| Problem | Solution |
| --- | --- |
| Icons are hidden although there is room, or run into the next widget | Set **Maximum width** (`max_width`) to the length that fits. Noctalia does not tell a widget how much room it has, so the taskbar estimates it from the bar's settings and the other widgets next to it. With this taskbar on two enabled bars of the same orientation, both use the first bar's numbers. |
| **"... was rejected"** or **"could not launch ..."** on the bar | Umbriel refused the action, or `gtk-launch` does not know the app. The message goes away after 4 seconds, or as soon as a window changes. |
| A pinned app stays dimmed while it is open | Its window reports another app id than its desktop file. Right click the window's own icon and pin that instead. |
| The taskbar is gone after an update from 0.24 or older | The ID was `local/scrolling-taskbar`. Enable the plugin again, add its widget to the bar again, and set changed settings again. Pins and their order are kept. |

## Notes

- **Files read**: `<app id>.desktop` in the XDG data folders, for an app's own actions in
  the menu (names stay untranslated).
- **Files written**: `pin-order.json` in the plugin's data folder, and `positions.json` with
  **Remember window positions** on: app ids only, no window titles.
- **Noctalia's config**: pins are shared with the built-in taskbar
  (`widget.taskbar.pinned`). Pin and Unpin change that setting, dragging does not.
- **Processes**: `sh`, `setsid` and `gtk-launch` for a pinned app, `noctalia msg config-set`
  for Pin and Unpin, and the command of the app action you pick.
- **Network**: none.
- The code is under the MIT License, see `LICENSE`. The app icons in the pictures
  are from KDE's [Breeze icons](https://invent.kde.org/frameworks/breeze-icons) (LGPL-3.0-or-later).
