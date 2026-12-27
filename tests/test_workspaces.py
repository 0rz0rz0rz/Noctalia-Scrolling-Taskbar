#!/usr/bin/env python3
"""Several workspaces on one taskbar (mock host: harness.py).
  W1  a line between two workspaces, none at the ends, none when switched off.
  W1b the line before the pinned apps has its own switch.
  W2  the lines count in the width and never end up at an edge of the row.
  W3  a drop on another workspace: focus, move there, then the steps from where
      Umbriel puts the column (after the focused one, or at the end).
  W4  a stacked column moves as a whole.
  W5  the strip shows the result at once, on the right side of the line.
  W6  a refused move shows the real order again.
  W7  max_width replaces the width worked out from the bar.
"""
from harness import build

build("workspaces", r'''
local function on(ws, id, col, over)
  local w = W(id, "app" .. id, col, over)
  w.workspace = "ws-" .. ws
  return w
end
local function row() -- the tiles and lines as drawn, "a|b,c"
  local out = ""
  for _, c in ipairs(tree.c) do
    local k = tostring(c.p.key)
    local id = string.match(k, "^win:(.+)$")
    if id then
      out = out .. (string.find(out, "%w$") and "," or "") .. id
    elseif string.sub(k, 1, 4) == "sep:" then
      out = out .. "|"
    end
  end
  return out
end
local function sentSince(n)
  local out = {}
  for i = n + 1, #sent do out[#out + 1] = sent[i][1] end
  return table.concat(out, ", ")
end
local function answerAll(n) -- accepts every request sent after the n-th
  local i = n + 1
  while sent[i] do
    sent[i][2](true)
    i = i + 1
  end
end
local function focus(one, two)
  evcb("workspaces", { { id = "ws-1", index = 1, focused_window = one },
    { id = "ws-9", index = 2, focused_window = two } })
end
CFG["widget.taskbar.pinned"] = {}
onConfigChanged()

-- W1
focus("a", "")
evcb("windows", { on(1, "a", 0, { active = true }), on(1, "b", 1), on(9, "c", 0), on(9, "d", 1) })
check("W1: one line between two workspaces", row() == "a,b|c,d", row())
evcb("windows", { on(1, "a", 0), on(1, "b", 1) })
check("W1: none on a single one", row() == "a,b", row())
evcb("windows", { on(1, "a", 0), on(9, "c", 0), on(1, "f", -1, { floating = true, row = -1 }) })
check("W1: floating windows come after a line of their own workspace", row() == "a|c|f", row())
workspaceLines = false
render()
check("W1: switched off", row() == "a,c,f", row())
workspaceLines = true

-- W1b
local pinSettings = {}
noctalia.getConfig = function(k) return pinSettings[k] end
CFG["widget.taskbar.pinned"] = { "steam" }
onConfigChanged()
evcb("windows", { on(1, "a", 0), on(9, "c", 0) })
local function used() return layoutWithMore(600, displayTiles(), pinsNotRunning()).used end
local with = used()
check("W1b: on by default", key("sep") ~= nil and row() == "a|c", row())
pinSettings.pin_separator = false
onConfigChanged()
check("W1b: off: gone, the workspace line stays", key("sep") == nil and key("pin:steam") ~= nil
  and row() == "a|c", row())
check("W1b: and takes no room", used() == with - separatorWidth(), used())
pinSettings = { workspace_separators = false }
onConfigChanged()
check("W1b: and the other way round", key("sep") ~= nil and row() == "a,c", row())
pinSettings = { icon_size = 16, item_spacing = 16 }
CFG["widget.taskbar.pinned"] = {}
onConfigChanged()

-- W2
local many = {}
for i = 1, 12 do many[i] = on(i, "w" .. i, 0, { active = i == 9 }) end
evcb("windows", many)
local ok, detail = true, ""
for budget = 20, 700 do
  local l = layoutWithMore(budget, displayTiles(), {})
  local first, last = l.kept[1], l.kept[#l.kept]
  if l.used > budget or (first and (first.kind == "sep" or last.kind == "sep")) then
    ok, detail = false, budget
  end
end
check("W2: fits every budget, no line at an edge", ok, detail)

-- W3 / W5
local start = { on(1, "a", 0, { active = true }), on(1, "b", 1), on(9, "c", 0), on(9, "d", 1), on(9, "e", 2) }
local function try(name, dropped, slot, wanted, requests)
  evcb("windows", start)
  local n = #sent
  onWindowDrop(dropped, slot)
  check("W5: " .. name .. ": shown at once", row() == wanted, row())
  answerAll(n)
  check("W3: " .. name .. ": requests", sentSince(n) == requests, sentSince(n))
  for _ = 1, 6 do update() end
end
focus("a", "")
try("to the end, nothing focused there", "a", "after|e", "b|c,d,e,a", "column-move-to-workspace 2@DP-1")
try("to the front", "a", "before|c", "b|a,c,d,e",
  "column-move-to-workspace 2@DP-1, column-move-left, column-move-left, column-move-left")
focus("a", "c")
try("right after the focused one", "a", "before|d", "b|c,a,d,e", "column-move-to-workspace 2@DP-1")
try("further right", "a", "after|e", "b|c,d,e,a",
  "column-move-to-workspace 2@DP-1, column-move-right, column-move-right")
try("an unfocused window", "b", "before|c", "a|b,c,d,e",
  "window-focus b, column-move-to-workspace 2@DP-1, column-move-left")
focus("b", "c")
try("back to the first workspace", "e", "before|a", "e,a,b|c,d",
  "window-focus e, column-move-to-workspace 1@DP-1, column-move-left, column-move-left")

-- the order of the ids alone does not tell that the window arrived
focus("a", "")
evcb("windows", start)
local n = #sent
onWindowDrop("b", "before|c")
evcb("windows", start)
check("W5: a list from before the move is skipped", row() == "a|b,c,d,e", row())
answerAll(n)
evcb("windows", { on(1, "a", 0), on(9, "b", 0, { active = true }), on(9, "c", 1), on(9, "d", 2), on(9, "e", 3) })
check("W5: arrived", row() == "a|b,c,d,e" and columnMove == nil, row())

-- W4
evcb("windows", { on(1, "a", 0), on(1, "b", 1), on(1, "x", 1, { row = 1 }), on(9, "c", 0) })
onWindowDrop("b", "after|c")
check("W4: both windows of the column", row() == "a|c,b,x", row())
sent[#sent][2](false, "no")
check("W6: refused", columnMove == nil)
for _ = 1, 40 do update() end
check("W6: the real order", row() == "a,b,x|c", row())
n = #sent
evcb("workspaces", {})
onWindowDrop("a", "after|c")
check("W6: an unknown workspace: nothing sent", #sent == n and row() == "a,b,x|c", row())

-- W7
local auto = stripBudgetPx()
local settings = { max_width = 123, workspace_separators = false }
noctalia.getConfig = function(k) return settings[k] end
onConfigChanged()
check("W7: the settings are read", stripBudgetPx() == 123 and workspaceLines == false)
settings = { max_width = 0, icon_size = 16, item_spacing = 16 }
onConfigChanged()
check("W7: 0 works it out", stripBudgetPx() == auto and auto > 123)
''')
