#!/usr/bin/env python3
"""Assorted bug fixes (menu look: test_menu).

One mock host with a two-bar config shaped like the live one: a DISABLED
"default" bar first in bar.order and the enabled "Testing" bar second.

  F1  strip budget reads the enabled bar that carries the widget
  F2  the menu is the host-placed panel, no position math from the bar config
  F3  a spacer without a length counts as the host default (20px)
  F4  repeated scroll steps walk through all windows of an app
  F5  a merged tile follows its focused member (dot, visibility, click, menu)
  F6  a failed launch shows a label that goes away; menu picks run here
  F7  windows sort by workspace before column
  F8  no lone separator when the first pin does not fit
  F9  the focused window's dot survives the menu taking the keyboard focus

Run with:  luau tests/build/replica-fixes.luau
"""
from harness import build

build("fixes", r'''
local function reconfigure() onConfigChanged() end
local function tileOf(id) return key("win:" .. id) end

-- F1 / F3 ---------------------------------------------------------------------
reconfigure()
local live = stripBudgetPx()
CFG[D .. ".margin_ends"] = 700
reconfigure()
check("F1: the disabled bar's config does not matter", stripBudgetPx() == live)
CFG[T .. ".margin_ends"] = 300
reconfigure()
check("F1: the enabled bar's config does", stripBudgetPx() ~= live)
CFG[T .. ".margin_ends"] = 200
CFG["widget.spacer_2.length"] = 20
reconfigure()
check("F3: no length = the 20px host default", stripBudgetPx() == live)
CFG["widget.spacer_2.length"] = 50
reconfigure()
check("F3: two spacers 30px longer cost 60px", stripBudgetPx() == live - 60, stripBudgetPx())
CFG["widget.spacer_2.length"] = nil
reconfigure()

-- F2 ---------------------------------------------------------------------------
evcb("windows", { W("a", "firefox", 0), W("b", "kitty", 1) })
onTileHover("true", "win:b")
onRightClick()
local MENU = "0rz0rz0rz/scrolling-taskbar:menu"
check("F2: the menu opens for the hovered tile", shown[MENU] and STATE["menuTarget"].id == "b")
check("F2: no hand-made position is published", STATE["menuTarget"].place == nil)
onRightClick()
check("F2: the same tile closes it", not shown[MENU])
onTileHover("false", "win:b")

-- F4 ---------------------------------------------------------------------------
local function four(active)
  local t = {}
  for i = 1, 4 do t[i] = W("w" .. i, "firefox", i - 1, { active = active == "w" .. i }) end
  return t
end
CFG["widget.taskbar.pinned"] = { "firefox" } -- only pinned apps merge
reconfigure()
for _, merge in ipairs({ true, false }) do
  mergeMultiWindow = merge
  evcb("windows", four("w1"))
  onTileHover("true", "win:w1")
  local path = {}
  for i = 1, 5 do
    onScroll("vertical", 1, true)
    path[i] = string.match(sent[#sent][1], "(w%d)$")
    evcb("windows", four(path[i]))
  end
  check("F4: scrolling reaches every window, merge=" .. tostring(merge),
    table.concat(path, ",") == "w2,w3,w4,w1,w2", table.concat(path, ","))
  onTileHover("false", "win:w1")
end

-- F5 ---------------------------------------------------------------------------
mergeMultiWindow = true
evcb("windows", { W("w1", "firefox", 0), W("w2", "firefox", 1, { active = true }) })
local dot = find(tileOf("w1"), function(n) return n.k == "box" and n.p.opacity ~= nil end)
check("F5: the dot is lit for any focused member", dot ~= nil and dot.p.opacity == 1)
onTileHover("true", "win:w1")
onRightClick()
check("F5: the menu targets the focused member and lists both windows",
  STATE["menuTarget"].id == "w2" and #STATE["menuTarget"].windows == 2, STATE["menuTarget"].id)
onRightClick()
onMiddleClick()
check("F5: middle-click closes the focused member", sent[#sent][1] == "window-close w2", sent[#sent][1])
onTileHover("false", "win:w1")
local many = {}
for i = 1, 90 do many[i] = W("k" .. i, "app" .. i, i) end
many[91] = W("m1", "firefox", 100)
many[92] = W("m2", "firefox", 101, { active = true })
evcb("windows", many)
check("F5: an overflowing strip keeps the focused merged tile",
  tileOf("m1") ~= nil and tileOf("k1") == nil, drawn())

-- F6 ---------------------------------------------------------------------------
local function shows(text)
  return find(tree, function(n) return n.p.text == text end) ~= nil
end
evcb("windows", { W("a", "firefox", 0) })
launchPin("steam")
local cb = runs[#runs][2]
check("F6: a launch has a callback", type(cb) == "function")
cb({ exitCode = 0 })
update()
check("F6: success shows no label", not shows("status.launch_failed"))
cb({ exitCode = 2 })
check("F6: exit 2 shows the label", shows("status.launch_failed"))
for _ = 1, 16 do update() end
check("F6: the strip comes back after 4s without an event", drawn() == "a", drawn())
launchPin("steam")
runs[#runs][2]({ timedOut = true, exitCode = -1 })
check("F6: a slow launch is not a failure", not shows("status.launch_failed"))
onTileHover("true", "win:a")
onRightClick()
local owner = STATE["menuTarget"].owner
local before = #sent
noctalia.state.set("menuPick", { owner = "someone else", action = "window-close", ids = { "a" } })
check("F6: another widget's menu pick is ignored", #sent == before)
noctalia.state.set("menuPick", { owner = owner, action = "window-close", ids = { "a" } })
check("F6: our menu pick runs here", sent[#sent][1] == "window-close a")
sent[#sent][2](false, "nope")
check("F6: its rejection shows the label", shows("status.action_rejected"))
for _ = 1, 16 do update() end
onRightClick()
onTileHover("false", "win:a")

-- F7 ---------------------------------------------------------------------------
evcb("workspaces", { { id = "ws-9", index = 1, output = "DP-1" }, { id = "ws-2", index = 2, output = "DP-1" } })
evcb("windows", { W("b0", "d", 0, { workspace = "ws-2" }), W("a0", "a", 0, { workspace = "ws-9" }),
  W("b1", "e", 1, { workspace = "ws-2" }), W("a1", "b", 1, { workspace = "ws-9" }) })
check("F7: workspaces in index order, columns inside", drawn() == "a0,a1,b0,b1", drawn())
evcb("workspaces", { { id = "ws-9", index = 2, output = "DP-1" }, { id = "ws-2", index = 1, output = "DP-1" } })
check("F7: reordering workspaces re-sorts", drawn() == "b0,b1,a0,a1", drawn())

-- F9 ---------------------------------------------------------------------------
local function dotOf(id)
  local box = find(tileOf(id), function(n) return n.k == "box" and n.p.opacity ~= nil end)
  return box and box.p.opacity
end
evcb("windows", { W("a", "app-a", 0), W("b", "app-b", 1, { active = true }) })
onTileHover("true", "win:a")
onRightClick()
evcb("windows", { W("a", "app-a", 0), W("b", "app-b", 1) })
check("F9: the dot stays lit while the menu holds the focus", dotOf("b") == 1 and dotOf("a") == 0)
evcb("windows", { W("a", "app-a", 0, { active = true }), W("b", "app-b", 1) })
check("F9: a real focus change still wins", dotOf("a") == 1 and dotOf("b") == 0)
onRightClick()
evcb("windows", { W("a", "app-a", 0), W("b", "app-b", 1) })
check("F9: without the menu no focus means no dot", dotOf("a") == 0 and dotOf("b") == 0)
onTileHover("false", "win:a")

-- F8 ---------------------------------------------------------------------------
for budget = 0, 120 do
  local l = layoutStrip(budget, { { w = W("a", "x", 0), count = 1 } }, { "steam" })
  local seen = {}
  for _, it in ipairs(l.kept) do seen[it.kind] = true end
  if seen.sep and not seen.pin then
    check("F8: budget " .. budget .. " draws a separator without a pin", false)
  end
end
check("F8: no budget from 0 to 120 leaves a lone separator", true)
''')
