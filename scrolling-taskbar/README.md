# Scrolling Taskbar

A taskbar for the Umbriel scrolling layout: one icon per open window, in the
order the windows sit on screen, and your pinned apps dimmed at the end.

![Moving a window across the screen: its taskbar icon moves along](screenshots/sorting.gif)

*Move a window and its icon moves with it. Top: the taskbar, enlarged. Below: the screen.*

## Plugin

| Field | Value |
| --- | --- |
| ID | `local/scrolling-taskbar` |
| Entries | Bar widget: `taskbar`; panel: `menu` |

## Requirements

- Noctalia 5.x with plugin API 54 or newer (built and tested on 5.8.0).
- The Umbriel compositor: the taskbar reads the window positions from its
  scrolling layout.
- `gtk-launch` starts pinned apps.

## Automatic sorting

The icons always follow the window positions: by workspace, then column from left to
right, then row from top to bottom. Move, open or close a window and the taskbar
matches. Floating windows come last, by their position on screen. To keep the order
Umbriel reports instead, turn off **Position sort** (`auto_sort`).

## Usage

Add the **Scrolling Taskbar** widget (`taskbar`) to a bar in Settings → Bar.

| Do this | On an open window | On a pinned app that is not open |
| --- | --- | --- |
| Left-click | Focuses it; restores it if minimized; minimizes it if focused and Umbriel allows it | Launches it |
| Middle-click | Closes it | - |
| Right-click | Opens the menu | Opens the menu |
| Scroll | Cycles through the app's windows | - |
| Drag | - | Moves it to another place |

- **Several windows**: a pinned app with more than one window shares one icon with
  a count. It acts on the app's focused window, else on the leftmost one.
- **Marks on an icon**: a dot for the focused window, a small minus badge for a
  minimized one, a dot in the palette's error color for one that asks for
  attention.
- **Errors**: a launch or window action that fails shows a message on the bar for
  up to 4 seconds.

## Reordering pinned apps

![Dragging a pinned app to a new place on the taskbar](screenshots/drag.gif)

Drag the icon of a pinned app that is not open. A gap opens where it will land.
Letting go off the bar cancels. The order is saved and is the same on every bar with
this taskbar.

## Right-click menu

![Right-click menu attached to the bar](screenshots/menu.png)

It offers pin/unpin, the app's own actions ("New Window", ...), minimise/restore,
close and close all, whichever apply. Close it by picking an entry, with Esc, by
clicking anywhere outside, or by right-clicking the same icon again. Right-clicking
another icon moves it there.

**Attached or floating**: Settings → Plugins → gear on the plugin row →
**Placement**. **Attached** (default) grows out of the bar, **Floating** is a
separate card near it. Noctalia also offers **Open Near Clicked Widget**, and
**Position** and **Layer** for the floating menu. In the config file these are
`menu_placement`, `menu_open_near_click`, `menu_position` and `menu_layer` under
`[plugin_settings."local/scrolling-taskbar"]`.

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

## Strip width

There is nothing to set. Icons that do not fit are hidden from the end, never cut
off, and the focused window's icon always stays visible.

The available width is worked out from the live bar config:

- It is the space of the widget's section (start, center or end) minus the other
  widgets in it, the gaps between them and a 32px safety margin. Widget widths are
  estimates by type, because Noctalia does not report the real ones.
- If the focused window would be hidden, the row slides along until it shows. The
  order of the icons never changes.
- With this taskbar on two enabled bars of the same orientation, both use the
  first bar's numbers.

## Notes

- Pins are shared with Noctalia's built-in taskbar (`widget.taskbar.pinned`). Pin
  and Unpin change that setting; dragging does not. The order is kept in
  `pin-order.json` in the plugin's data folder.
- App actions come from `<app id>.desktop` in the XDG data dirs, with their
  untranslated names.
- The plugin does not use the network.
