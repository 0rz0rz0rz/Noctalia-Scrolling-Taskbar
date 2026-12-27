#!/usr/bin/env python3
"""Showing only some windows, the empty-workspace slot and the keyboard command
(mock host: harness.py).
  L1  only_this_workspace shows the visible workspaces, only_this_monitor this bar's
      monitor; a workspace switch redraws.
  L2  nothing here: an empty strip, no message.
  L3  a pinned app that is open elsewhere shows as a pin, and a click goes there.
  L4  the menu's Close All and the wheel leave windows alone that are not shown.
  L5  a window that is not shown any more takes no middle-click.
  L6  a restarted script knows the workspaces right away.
  E1  the empty-workspace slot: only with an empty workspace on this monitor, after the
      last window, its "+" cut off while it is closed.
  E2  a drop there moves the column; refused, everything is as before.
  K1  "focus <n>" counts the icons as drawn: windows, counts, pins.
"""
from harness import build

build("filters", r'''
local function on(ws, id, app, col, over)
  local w = W(id, app, col, over)
  w.workspace = "ws-" .. ws
  return w
end
local function spaces(active, extra)
  local list = {}
  for i = 1, 3 do
    list[i] = { id = "ws-" .. i, index = i, output = "DP-1", active = i == active, occupied = i < 3 }
  end
  list[4] = { id = "ws-7", index = 1, output = "DP-2", active = true, occupied = true }
  for k, v in pairs(extra or {}) do list[k] = v end
  evcb("workspaces", list)
end
local settings = {}
noctalia.getConfig = function(k) return settings[k] end
local function set(t)
  settings = t
  settings.icon_size, settings.item_spacing = 16, 16
  onConfigChanged()
end
local function pins()
  local out = {}
  for _, c in ipairs(tree.c) do
    out[#out + 1] = string.match(tostring(c.p.key), "^pin:(.+)$")
  end
  return table.concat(out, ",")
end
local function all()
  return { on(1, "a", "kitty", 0, { active = true }), on(1, "b", "steam", 1), on(2, "c", "steam", 0),
    on(2, "d", "mpv", 1), on(7, "e", "foot", 0, { output = "DP-2" }) }
end
CFG["widget.taskbar.pinned"] = { "steam", "gimp" }
set({})
spaces(1)
evcb("windows", all())

-- L1
check("L1: all windows by default, the pinned app merged", drawn() == "a,b,d,e", drawn())
set({ only_this_monitor = true })
check("L1: this monitor", drawn() == "a,b,d", drawn())
set({ only_this_workspace = true })
check("L1: the visible workspace of each monitor", drawn() == "a,b,e", drawn())
set({ only_this_workspace = true, only_this_monitor = true })
check("L1: both", drawn() == "a,b", drawn())
spaces(2)
check("L1: follows a workspace switch", drawn() == "c,d", drawn())

-- L2
CFG["widget.taskbar.pinned"] = {}
set({ only_this_workspace = true, only_this_monitor = true })
spaces(3)
check("L2: an empty workspace: nothing, no message", drawn() == ""
  and find(tree, function(n) return n.k == "label" end) == nil)

-- L3
CFG["widget.taskbar.pinned"] = { "mpv", "gimp" }
set({ only_this_workspace = true, only_this_monitor = true, show_tooltips = true })
spaces(1)
check("L3: open elsewhere is a pin here", drawn() == "a,b" and pins() == "mpv,gimp", pins())
check("L3: and says so", key("pin:mpv").p.tooltip == "tooltip.pin_elsewhere"
  and key("pin:gimp").p.tooltip == "tooltip.pin_not_running")
local r = #runs
key("pin:mpv").p.onClick()
check("L3: a click goes there", sent[#sent][1] == "window-focus d" and #runs == r, sent[#sent][1])
key("pin:gimp").p.onClick()
check("L3: one that is not open is launched", #runs == r + 1)

-- L4
onTileHover("true", "win:b")
onRightClick()
check("L4: Close All knows only the shown window",
  table.concat(STATE["menuTarget"].appWindowIds, ",") == "b", table.concat(STATE["menuTarget"].appWindowIds, ","))
onRightClick()

-- L5
onTileHover("true", "win:b")
spaces(2)
local n = #sent
onMiddleClick()
check("L5: no action", #sent == n and hoveredWindowId == nil)

-- L6
workspaceActive, workspaceIndex = {}, {}
seedWindowsFromState()
check("L6: seeded", workspaceActive["ws-2"] == true and workspaceIndex["ws-7"] == 1)

-- E1
CFG["widget.taskbar.pinned"] = { "gimp" }
set({})
local function plus()
  for i, c in ipairs(tree.c) do
    if c.k == "dropZone" and string.sub(c.p.value, 1, 4) == "new|" then return c, tree.c[i - 1] end
  end
  return nil
end
local slot, before = plus()
check("E1: the first empty workspace of this monitor", slot ~= nil and slot.p.value == "new|ws-3")
check("E1: takes windows, after the line before the pins", slot.p.accepts[1] == "window" and before.p.key == "sep")
check("E1: thin and cut off", slot.p.width == DROP_ZONE_W and slot.p.clip == true and #slot.c == 1)
spaces(1, { [3] = { id = "ws-3", index = 3, output = "DP-1", occupied = true },
  [4] = { id = "ws-7", index = 1, output = "DP-2", active = true, occupied = false } })
check("E1: none without an empty workspace here", plus() == nil)
spaces(1)
check("E1: back again", plus() ~= nil)
set({ drag_windows = false })
check("E1: not with dragging off", plus() == nil)
set({ only_this_workspace = true })

-- E2
n = #sent
onWindowDrop("b", "new|ws-3")
check("E2: shown at once", drawn() == "b,e", drawn())
check("E2: focus first", sent[#sent][1] == "window-focus b")
sent[#sent][2](true)
check("E2: then the move", sent[#sent][1] == "column-move-to-workspace 3@DP-1" and #sent == n + 2, sent[#sent][1])
sent[#sent][2](false, "no")
for _ = 1, 40 do update() end
check("E2: refused: as before", drawn() == "a,b,e", drawn())
n = #sent
onWindowDrop("b", "new|gone")
check("E2: a workspace that is gone: nothing", #sent == n and drawn() == "a,b,e")

-- K1
CFG["widget.taskbar.pinned"] = { "steam", "gimp" }
set({})
local function press(k)
  n, r = #sent, #runs
  onIpc("focus", k)
  return #sent > n and sent[#sent][1] or #runs > r and runs[#runs][1][5] or "-"
end
evcb("windows", all())
check("K1: a window", press("3") == "window-focus d")
check("K1: the focused one just stays", press("1") == "window-focus a")
check("K1: an icon with a count: its first window", press("2") == "window-focus b")
local list = all()
list[1].active, list[2].active = false, true
evcb("windows", list)
check("K1: again: its next one", press("2") == "window-focus c")
list[2].active, list[3].active = false, true
evcb("windows", list)
check("K1: and round", press("2") == "window-focus b")
check("K1: a pin", press("5") == "gimp", press("5"))
check("K1: no such icon", press("6") == "-" and press("0") == "-" and press("x") == "-" and press(nil) == "-")
''')
