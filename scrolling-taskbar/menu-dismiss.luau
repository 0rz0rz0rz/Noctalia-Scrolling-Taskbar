--!nonstrict
-- Step 25: the outside-click dismiss catcher. A second [[layer]] entry
-- ("dismiss" in plugin.toml) shown together with the menu: a full-area
-- transparent column whose onClick hides the menu and itself, so any left
-- click outside the popup closes it. layer = "top" keeps the catcher under
-- the menu's "overlay" surface whatever the map order; its top margin
-- clears the bar strip (user thickness 25) so right-clicks on tiles still
-- reach the widget - the re-right-click toggle lives in the widget's
-- showMenuLayer (taskbar.luau, the "menuOpen" flag; toggle-close fix
-- 2026-12-23 - the old menu.luau state watcher raced the widget's show).
-- keyboard = "none": no seat focus, no darkened active dot.
-- Limits: containers accept BTN_LEFT only (ui_tree_reconciler ClickWrap), so
-- right-clicks inside the covered area are swallowed, not dismissed; Esc
-- stays a documented gap (no layer key path).
local function hideAll()
  -- Toggle-close fix (2026-12-23): clear the widget's open flag BEFORE the
  -- hides, like menu.luau's hide().
  if type(noctalia) == "table" and type(noctalia.state) == "table"
      and type(noctalia.state.set) == "function" then
    noctalia.state.set("menuOpen", false)
  end
  if type(noctalia) == "table" and type(noctalia.layer) == "table"
      and type(noctalia.layer.hide) == "function" then
    noctalia.layer.hide("menu")
    noctalia.layer.hide("dismiss")
  end
end

-- Guarded so a plain `luau` run (no host globals) loads, like menu.luau.
if type(layer) == "table" and type(ui) == "table"
    and type(layer.render) == "function" then
  layer.render(ui.column({
    ["fill"] = "#00000000",
    ["flexGrow"] = 1,
    ["onClick"] = function() hideAll() end,
  }, {}))
end
