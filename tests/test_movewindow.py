#!/usr/bin/env python3
"""Dragging a window tile moves the window's column (mock host: harness.py).
  M1  which tiles can be dragged: one window, in a column, strip sorted by position.
  M2  slots sit between columns, never inside one, on both sides of a workspace line.
  M3  a drop focuses the window, then moves its column step by step, in order.
  M4  the strip shows the result at once and skips the snapshots in between.
  M5  a rejected step says so and shows the compositor's order again.
  M6  drops that change nothing send nothing.
  M7  hover, clicks and the menu keep working on a tile that can be dragged.
"""
from harness import build

build("movewindow", r'''
local function source(id) return key("drag:win:" .. id) end
local function windowSlotList()
  local out = {}
  for _, c in ipairs(tree.c) do
    if c.k == "dropZone" and c.p.onDrop == "onWindowDrop" then
      out[#out + 1] = c.p.accepts[1] .. " " .. c.p.value
    end
  end
  return table.concat(out, ", ")
end
local function reply(ok, err) -- answers the newest request
  sent[#sent][2](ok, err)
end
local function sentSince(n)
  local out = {}
  for i = n + 1, #sent do out[#out + 1] = sent[i][1] end
  return table.concat(out, ", ")
end
local function abc(order, active)
  local list = {}
  for i = 1, #order do
    local id = string.sub(order, i, i)
    list[i] = W(id, "app" .. id, i - 1, { active = id == active })
  end
  return list
end
CFG["widget.taskbar.pinned"] = {}
onConfigChanged()

-- M1
evcb("windows", { W("a", "kitty", 0), W("f", "mpv", -1, { floating = true, row = -1 }) })
check("M1: a window in a column can be dragged", source("a") ~= nil)
check("M1: a floating one cannot", source("f") == nil and key("win:f") ~= nil)
check("M1: the source is off until its tile is hovered", source("a").p.enabled == false)
onTileHover("true", "win:a")
check("M1: and on while it is", source("a").p.enabled == true and source("a").p.liftFromLayout == true)
onHover(true)
autoSort = false
render()
check("M1: not without the position sort", source("a") == nil)
autoSort = true
dragWindows = false
render()
check("M1: not with drag_windows off", source("a") == nil and windowSlotList() == "")
dragWindows = true
CFG["widget.taskbar.pinned"] = { "steam" }
onConfigChanged()
evcb("windows", { W("a", "steam", 0), W("b", "steam", 1), W("c", "kitty", 2) })
check("M1: a tile for several windows cannot", source("a") == nil and source("c") ~= nil)
CFG["widget.taskbar.pinned"] = {}
onConfigChanged()

-- M2
evcb("windows", { W("a", "x", 0), W("b", "y", 1), W("c", "z", 1, { row = 1 }), W("d", "w", 2) })
check("M2: no slot inside a stacked column",
  windowSlotList() == "window before|a, window before|b, window before|d, window after|d", windowSlotList())
evcb("workspaces", { { id = "ws-1", index = 1 }, { id = "ws-2", index = 2 } })
evcb("windows", { W("a", "x", 0), W("b", "y", 0, { workspace = "ws-2" }) })
check("M2: each workspace has its own slots", windowSlotList()
  == "window before|a, window after|a, window before|b, window after|b", windowSlotList())
local n = #sent

-- M3 / M4
evcb("windows", abc("abcd", "a"))
n = #sent
onWindowDrop("d", "before|b")
check("M4: the strip shows the result at once", drawn() == "a,d,b,c", drawn())
check("M3: focus first", sentSince(n) == "window-focus d", sentSince(n))
reply(true)
check("M3: then one step", sentSince(n) == "window-focus d, column-move-left", sentSince(n))
evcb("windows", abc("abdc", "d"))
check("M4: the step in between is not drawn", drawn() == "a,d,b,c", drawn())
reply(true)
check("M3: and the next", sentSince(n) == "window-focus d, column-move-left, column-move-left", sentSince(n))
reply(true)
evcb("windows", abc("adbc", "d"))
check("M4: arrived", drawn() == "a,d,b,c" and columnMove == nil, drawn())
evcb("windows", abc("dabc", "d"))
check("M4: later changes show again", drawn() == "d,a,b,c", drawn())
n = #sent
onWindowDrop("d", "after|c")
check("M3: the focused window needs no focus request", sentSince(n) == "column-move-right", sentSince(n))
reply(true) reply(true) reply(true)
check("M3: three steps to the end", #sent - n == 3, #sent - n)
for _ = 1, 10 do update() end
check("M4: without a matching snapshot the last real order returns", drawn() == "d,a,b,c", drawn())

-- a stacked column moves as one
evcb("windows", { W("a", "x", 0, { active = true }), W("b", "y", 1), W("c", "z", 1, { row = 1 }), W("d", "w", 2) })
n = #sent
onWindowDrop("a", "before|d")
check("M3: past a stacked column is one step", sentSince(n) == "column-move-right" and drawn() == "b,c,a,d", drawn())
reply(true)
evcb("windows", { W("a", "x", 1, { active = true }), W("b", "y", 0), W("c", "z", 0, { row = 1 }), W("d", "w", 2) })

-- M5
evcb("windows", abc("abc", "a"))
n = #sent
onWindowDrop("a", "after|c")
reply(false, "no")
check("M5: nothing more is sent", #sent - n == 1, #sent - n)
check("M5: the message shows", find(tree, function(x) return x.k == "label" and x.p.text == "status.action_rejected" end) ~= nil)
for _ = 1, 40 do update() end
check("M5: then the real order", drawn() == "a,b,c", drawn())

-- M6
n = #sent
onWindowDrop("b", "before|b")
onWindowDrop("b", "before|c")
onWindowDrop("c", "after|c")
onWindowDrop("gone", "before|a")
onWindowDrop("a", "nonsense")
check("M6: nothing sent, nothing moved", #sent == n and drawn() == "a,b,c")

-- M7
onTileHover("true", "win:b")
onTileHover("false", "win:b") -- its drag source took the pointer over
check("M7: still hovered", hoveredWindowId == "b" and source("b").p.enabled == true)
source("b").p.onClick()
check("M7: a click focuses", sent[#sent][1] == "window-focus b", sent[#sent][1])
onMiddleClick()
check("M7: a middle-click closes", sent[#sent][1] == "window-close b", sent[#sent][1])
onRightClick()
check("M7: a right-click opens the menu", STATE["menuTarget"].id == "b")
check("M7: without a remembered position", STATE["menuTarget"].positioned == false)
STATE["positionApps"] = { appb = true, steam = true }
check("M7: with one", menuTargetSnapshot("b").positioned == true
  and menuTargetSnapshot(nil, "Steam").positioned == true
  and menuTargetSnapshot("a").positioned == false)
''')
