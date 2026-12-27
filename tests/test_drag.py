#!/usr/bin/env python3
"""Drag and drop, window markers and update ticks (mock host: harness.py).
  D1  hovering a pin arms its drag source, and only that one; its own "false" does
      not disarm it, a window tile, another pin or the widget background does.
  D2  right-click on an armed pin opens that pin's menu; between tiles nothing.
  D3  the strip is as thick as the bar and keeps its length without the pin.
  D4  every drop starts fresh slots, also a no-op one.
  D5  two widgets keep one pin order.
  D6  minimized / urgent windows show their marker, the focused one its dot.
  D7  update() renders only when something is due.
  D8  a closed window under a resting pointer takes no middle-click.
  D9  Close All on 20 windows asks for at most 16 replies.
"""
from harness import build

build("drag", r'''
local function armed()
  local out = {}
  for _, id in ipairs(pinnedIds) do
    local n = key("drag:pin:" .. id)
    if n and n.p.enabled == true then out[#out + 1] = id end
  end
  return table.concat(out, ",")
end
local function slots()
  local out = {}
  for _, c in ipairs(tree.c) do
    if c.k == "dropZone" then out[#out + 1] = c.p.key end
  end
  return table.concat(out, " ")
end
CFG["widget.taskbar.pinned"] = { "steam", "discord", "gimp" }
onConfigChanged()
evcb("windows", { W("a", "firefox", 0), W("b", "kitty", 1, { active = true }) })

-- D1
check("D1: nothing armed at rest", armed() == "", armed())
onTileHover("true", "pin:steam")
check("D1: hover arms the pin", armed() == "steam", armed())
onTileHover("false", "pin:steam")
check("D1: the leave that arming causes keeps it armed", armed() == "steam", armed())
onTileHover("true", "pin:gimp")
check("D1: the next pin takes over", armed() == "gimp", armed())
evcb("windows", { W("a", "firefox", 0), W("b", "kitty", 1, { active = true }) })
check("D1: a windows event keeps it armed", armed() == "gimp", armed())
onTileHover("true", "win:a")
check("D1: a window tile disarms", armed() == "" and hoveredWindowId == "a", armed())
onTileHover("true", "pin:steam")
onHover(true)
check("D1: the widget background disarms", armed() == "", armed())

-- D2
local MENU = "0rz0rz0rz/scrolling-taskbar:menu"
onTileHover("true", "pin:discord")
onTileHover("false", "pin:discord")
onRightClick()
check("D2: right-click on an armed pin opens its menu",
  shown[MENU] and STATE["menuTarget"].pin == "discord")
onRightClick()
onHover(true)
onRightClick()
check("D2: between tiles nothing opens", not shown[MENU])

-- D3
local content = RING_FILL_PX + separatorWidth() + 5 * (iconSize + itemSpacing)
check("D3: the strip keeps its length", tree.p.minWidth == content, tree.p.minWidth)
check("D3: the strip is as thick as the bar, never thicker",
  tree.p.minHeight <= 25 and tree.p.minHeight >= 24, tree.p.minHeight)
CFG[T .. ".scale"] = 1.25
onConfigChanged()
check("D3: a scaled bar counts", tree.p.minHeight * 1.25 <= 25, tree.p.minHeight)
CFG[T .. ".scale"] = nil
onConfigChanged()

-- D4
local before = slots()
onPinDrop("steam", "before|steam")
check("D4: a no-op drop closes its gap with fresh slots", slots() ~= before)
before = slots()
onPinDrop("gimp", "before|steam")
check("D4: a drop reorders", table.concat(pinnedIds, ",") == "gimp,steam,discord", table.concat(pinnedIds, ","))
local reused = false
for k in string.gmatch(slots(), "%S+") do
  if string.find(" " .. before .. " ", " " .. k .. " ", 1, true) then reused = true end
end
check("D4: no slot of the old generation is reused", not reused)

-- D5
check("D5: the new order is announced", table.concat(STATE["pinOrder"] or {}, ",") == "gimp,steam,discord")
noctalia.state.set("pinOrder", { "discord", "gimp", "steam" })
check("D5: another widget's drop arrives here", table.concat(pinnedIds, ",") == "discord,gimp,steam",
  table.concat(pinnedIds, ","))
noctalia.state.set("pinOrder", { "steam", "ghost" })
check("D5: an unknown id is no pin, a missing one stays",
  table.concat(pinnedIds, ",") == "steam,discord,gimp", table.concat(pinnedIds, ","))

-- D6
local function marker(id)
  local t = key("win:" .. id)
  if find(t, function(n) return n.p.border == "tertiary" end) then return "minus" end
  local dot = find(t, function(n) return n.k == "box" and n.p.opacity == 1 end)
  return dot and dot.p.fill or "none"
end
evcb("windows", { W("a", "firefox", 0, { minimized = true }), W("b", "kitty", 1, { active = true, urgent = true }),
  W("c", "mpv", 2, { urgent = true }), W("d", "foot", 3) })
check("D6: a minimized window", marker("a") == "minus", marker("a"))
check("D6: the focused window keeps its dot", marker("b") == "primary", marker("b"))
check("D6: an urgent window", marker("c") == "error", marker("c"))
check("D6: any other window", marker("d") == "none", marker("d"))
evcb("windows", { W("a", "steam", 0, { minimized = true }), W("b", "steam", 1) })
check("D6: a merged tile with one window left is not minimized", marker("a") == "none", marker("a"))
evcb("windows", { W("a", "steam", 0, { minimized = true }), W("b", "steam", 1, { minimized = true }) })
check("D6: a merged tile with all windows minimized is", marker("a") == "minus", marker("a"))

-- D7
update()
local at = tree
for _ = 1, 8 do update() end
check("D7: idle ticks do not render", tree == at)
onIpc("ping", "x")
check("D7: the ping line shows", find(tree, function(n) return n.k == "label" end) ~= nil)
update()
check("D7: and goes with the next tick", key("win:a") ~= nil)
CFG[T .. ".margin_ends"] = 1000
settingCache = {}
at = tree
update()
check("D7: a new budget renders", tree ~= at)
CFG[T .. ".margin_ends"] = 200
onConfigChanged()

-- D8
evcb("windows", { W("a", "firefox", 0), W("b", "kitty", 1) })
onTileHover("true", "win:a")
evcb("windows", { W("b", "kitty", 1) })
local n = #sent
onMiddleClick()
check("D8: no action for a closed window", #sent == n)

-- D9
local many, ids = {}, {}
for i = 1, 20 do many[i] = W("m" .. i, "firefox", i) ids[i] = "m" .. i end
evcb("windows", many)
n = #sent
noctalia.state.set("menuPick", { owner = ownerToken, action = "window-close", ids = ids })
local replies = 0
for i = n + 1, #sent do replies = replies + (sent[i][2] and 1 or 0) end
check("D9: all 20 are sent, at most 16 with a reply", #sent - n == 20 and replies <= 16, replies)
''')
