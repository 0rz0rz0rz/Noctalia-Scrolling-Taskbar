#!/usr/bin/env python3
"""The "+N" tile and its list (mock host: harness.py).
  O1  it is drawn only when something is hidden, counts all of it, and fits.
  O2  a click or right-click on it opens the list, a second one closes it.
  O3  the list names hidden windows and hidden pins, and picks reach them.
  O4  with room for one tile only, the tile wins.
"""
from harness import build

build("overflow", r'''
local MENU = "0rz0rz0rz/scrolling-taskbar:menu"
local function many(count)
  local list = {}
  for i = 1, count do list[i] = W("w" .. i, "app" .. i, i, { active = i == 1 }) end
  return list
end
local function label()
  local more = key("more:hidden")
  return more and find(more, function(x) return x.k == "label" end).p.text or nil
end
noctalia.getenv = function(name) return name == "HOME" and "/home/x" or nil end
noctalia.readFile = function(path)
  return path == "/usr/share/applications/steam.desktop"
    and "[Desktop Entry]\nName[de]=Dampf\nName=Steam\n" or nil
end
CFG["widget.taskbar.pinned"] = { "steam" }
CFG[T .. ".margin_ends"] = 1000
onConfigChanged()

evcb("windows", many(3))
check("O1: nothing hidden, no tile", label() == nil and #hiddenEntries == 0)
evcb("windows", many(40))
local shownCount = select(2, string.gsub(drawn(), "w%d+", ""))
check("O1: the count is what is not drawn", label() == "+" .. (41 - shownCount), label())
local ok, detail = true, ""
for budget = 60, 900 do
  local l = layoutWithMore(budget, displayTiles(), pinsNotRunning())
  if l.used > budget or l.shown + l.hidden ~= 41 or (l.more and #l.more ~= l.hidden) then
    ok, detail = false, budget .. ": used " .. l.used
  end
end
check("O1: it fits every budget", ok, detail)
check("O1: it is as wide as asked for", key("more:hidden").p.paddingH == itemSpacing / 2
  and layoutWithMore(stripBudgetPx(), displayTiles(), pinsNotRunning()).used <= stripBudgetPx())

onTileHover("true", "more:hidden")
key("more:hidden").p.onClick()
local list = STATE["menuTarget"].hidden
check("O3: a pin has its app's name", STATE["menuTarget"].hidden[#hiddenEntries].title == "Steam")
check("O2: a click opens the list", shown[MENU] == true and #list == #hiddenEntries)
check("O3: windows first, in strip order", list[1].id == "w" .. (shownCount + 1) and list[1].pin == nil, list[1].id)
check("O3: then the pin", list[#list].pin == "steam" and list[#list].id == nil)
onRightClick()
check("O2: the second one closes it", not shown[MENU])
onTileHover("false", "more:hidden")
onRightClick()
check("O2: off the tile nothing opens", not shown[MENU])

local n, r = #sent, #runs
noctalia.state.set("menuPick", { owner = ownerToken, action = "window-focus", ids = { "w40" } })
check("O3: a picked window gets the focus", #sent == n + 1 and sent[#sent][1] == "window-focus w40")
noctalia.state.set("menuPick", { owner = ownerToken, action = "launch", ids = { "steam" } })
check("O3: a picked pin starts", #runs == r + 1 and runs[#runs][1][5] == "steam")

local tiny = layoutWithMore(iconSize + itemSpacing, displayTiles(), {})
check("O4: one tile and no label", tiny.shown == 1 and tiny.more == nil)
''')
