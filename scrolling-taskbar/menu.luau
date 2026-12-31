--!nonstrict
-- The right-click menu, and the list behind "+N": the plugin's panel "menu" (plugin.toml).
-- The host opens it at the click, attached to the bar or floating, draws the card around
-- it, and closes it on Esc or a click elsewhere. This script fills in the rows.
--
-- The widget (toggleMenu in taskbar.luau) puts what was clicked into the state value
-- "menuTarget" and toggles the panel; onOpen reads it. The script lives on after a close,
-- so onOpen resets everything. "menuOpen" tells the widget whether the panel is open.
--
-- The rows are those of the built-in taskbar's menu, Forget Position and Plugin Settings.

-- tr() exists only as noctalia.tr. The tests define a bare one; without either, the key
-- itself is shown.
local _stubTr = tr
local function tr(key, subst)
  if type(noctalia) == "table" and type(noctalia.tr) == "function" then
    return noctalia.tr(key, subst)
  end
  if _stubTr ~= nil then
    return _stubTr(key, subst)
  end
  return key
end

local function setMenuOpen(open)
  if type(noctalia) == "table" and type(noctalia.state) == "table"
      and type(noctalia.state.set) == "function" then
    noctalia.state.set("menuOpen", open)
  end
end

-- What the widget published, nil when it is unusable: a window { id = }, a pinned app
-- that is not running { pin = }, or the hidden tiles { hidden = }.
local function validTarget(t)
  if type(t) ~= "table" then
    return nil
  end
  if type(t.id) == "string" and t.id ~= "" then
    return t
  end
  if type(t.hidden) == "table" and #t.hidden > 0 then
    return t
  end
  if type(t.pin) == "string" and t.pin ~= "" then
    return t
  end
  return nil
end

local target = nil

-- A window action from the menu. The widget runs it (taskbar.luau watches
-- "menuPick"), because only the widget can show a rejection on the bar. A target
-- without an owner falls back to a direct call.
local function windowAction(actionName, ids)
  if type(target.owner) == "string" then
    noctalia.state.set("menuPick", { owner = target.owner, action = actionName, ids = ids })
    return
  end
  if type(noctalia) ~= "table" or type(noctalia.umbriel) ~= "table"
      or type(noctalia.umbriel.action) ~= "function" then
    return
  end
  for _, id in ipairs(ids) do
    noctalia.umbriel.action({ action = actionName, window = id }, function() end)
  end
end

-- The same form of an app id as normalizeAppId in taskbar.luau.
local function normalizeAppId(value)
  local s = string.lower(value)
  s = string.gsub(s, "^%.", "")
  s = string.gsub(s, "%-wrapped$", "")
  return s
end

-- The pin list as a TOML array, which is what config-set takes.
local function pinsTomlArray(list)
  local parts = {}
  for _, id in ipairs(list) do
    local s = string.gsub(id, "\\", "\\\\")
    s = string.gsub(s, '"', '\\"')
    parts[#parts + 1] = '"' .. s .. '"'
  end
  return "[" .. table.concat(parts, ", ") .. "]"
end

-- Pins or unpins the app in the built-in taskbar's list, widget.taskbar.pinned. The only
-- way a plugin can write the config is Noctalia's command line. The widget hears about
-- the change and updates its own order file.
local function togglePin(appId)
  if type(noctalia) ~= "table" or type(noctalia.runAsync) ~= "function" then
    return
  end
  local ok, list = pcall(noctalia.getSetting, "widget.taskbar.pinned")
  local out = {}
  if not ok or type(list) ~= "table" then
    list = target.pins -- no config key: the widget's own list is the pin set
  end
  if type(list) == "table" then
    for _, id in ipairs(list) do
      if type(id) == "string" and id ~= "" then
        out[#out + 1] = id
      end
    end
  end
  local app = normalizeAppId(appId)
  local found = nil
  for i, id in ipairs(out) do
    if normalizeAppId(id) == app then
      found = i
      break
    end
  end
  if found ~= nil then
    table.remove(out, found) -- unpin: drop the matching membership id
  else
    out[#out + 1] = appId -- pin: append; the widget reconciles the order
  end
  noctalia.runAsync({ "noctalia", "msg", "config-set", "widget.taskbar.pinned",
    pinsTomlArray(out) })
end

-- A desktop action such as "New Window". The widget has read its command from the app's
-- desktop file and filled in the placeholders.
local function launchAction(action)
  if type(noctalia) ~= "table" then
    return
  end
  if action.terminal == true and type(noctalia.runInTerminal) == "function" then
    noctalia.runInTerminal(action.exec)
  elseif type(noctalia.runAsync) == "function" then
    noctalia.runAsync(action.exec)
  end
end

-- The rows for the target. Minimise/Restore has one row per window that can do it, with
-- the title when there are several. Close All needs more than one window.
local function targetRows()
  local rows = {}
  local function add(key, text, run)
    rows[#rows + 1] = { key = key, text = text, run = run }
  end
  if type(target.hidden) == "table" then
    for i, entry in ipairs(target.hidden) do
      add("hidden" .. i, entry.title, function()
        windowAction(entry.pin and "launch" or "window-focus", { entry.pin or entry.id })
      end)
      rows[#rows].icon = entry.icon
      rows[#rows].iconSlot = true
    end
    return rows
  end
  if type(target.appId) == "string" and target.appId ~= "" then
    add("pin", target.pinned == true and tr("menu.unpin") or tr("menu.pin"),
      function() togglePin(target.appId) end)
    if target.positioned == true then
      add("forget", tr("menu.forget_position"), function() -- positions.luau watches it
        noctalia.state.set("forgetPosition", normalizeAppId(target.appId))
      end)
    end
  end
  for i, action in ipairs(type(target.actions) == "table" and target.actions or {}) do
    add("action" .. i, action.name, function() launchAction(action) end)
  end
  if type(target.pin) == "string" and target.pin ~= "" then
    return rows
  end
  local windows = type(target.windows) == "table" and target.windows or { target }
  for i, w in ipairs(windows) do
    local key = i == 1 and "min" or "min" .. i
    if w.minimized == true then
      add(key, #windows > 1 and tr("menu.restore_window", { title = w.title }) or tr("menu.restore"),
        function() windowAction("window-focus", { w.id }) end)
    elseif w.minimizable == true then
      add(key, #windows > 1 and tr("menu.minimise_window", { title = w.title }) or tr("menu.minimise"),
        function() windowAction("window-minimize", { w.id }) end)
    end
  end
  if #rows > 0 then
    rows[#rows + 1] = { separator = true }
  end
  add("close", tr("menu.close"), function() windowAction("window-close", { target.id }) end)
  local ids = type(target.appWindowIds) == "table" and target.appWindowIds or {}
  if #ids > 1 then
    add("closeall", tr("menu.close_all"), function() windowAction("window-close", ids) end)
  end
  return rows
end

-- The rows, and below them the way to the plugin's settings. The "+N" list has only windows.
local function buildRows()
  local rows = targetRows()
  if type(target.hidden) == "table" then
    return rows
  end
  if #rows > 0 then
    rows[#rows + 1] = { separator = true }
  end
  rows[#rows + 1] = { key = "settings", text = tr("menu.settings"),
    run = function() noctalia.openSettings() end }
  return rows
end

-- Sizes of the built-in context menu.
local ROW_HEIGHT = 32
local ROW_PADDING = 8
local SEPARATOR_HEIGHT = 10
local FONT_SIZE = 13
local ROW_RADIUS = 9
-- plugin.toml width 270 - the host's 14px card padding and the row padding.
local TEXT_WIDTH = 270 - 2 * (14 + ROW_PADDING)

local ICON_SIZE = 16
local ICON_GAP = 8
local MAX_ROWS = 18 -- what plugin.toml's max_height holds; a longer list scrolls

local function rowRadius()
  local ok, scale = pcall(noctalia.getSetting, "shell.corner_radius_scale")
  if not ok or type(scale) ~= "number" then
    scale = 1
  end
  return math.min(ROW_HEIGHT / 2, ROW_RADIUS * math.max(0, scale))
end

local rows = {}
local hoveredKey = nil

local function render()
  local children = {}
  local radius = rowRadius()
  for i, row in ipairs(rows) do
    if row.separator then
      children[i] = ui.column({
        ["key"] = "separator" .. i,
        ["height"] = SEPARATOR_HEIGHT,
        ["justify"] = "center",
        ["align"] = "stretch",
      }, {
        ui.box({ ["height"] = 1, ["fill"] = "outline_variant" }),
      })
    else
      local hovered = row.key == hoveredKey
      local color = hovered and "on_hover" or "on_surface"
      local content = {}
      if row.iconSlot then
        content[1] = row.icon
          and ui.image({ ["path"] = row.icon, ["width"] = ICON_SIZE, ["height"] = ICON_SIZE,
            ["fit"] = "contain" })
          or ui.glyph({ ["name"] = "app-window", ["size"] = ICON_SIZE, ["color"] = color })
      end
      content[#content + 1] = ui.label({
        ["text"] = row.text,
        ["fontSize"] = FONT_SIZE,
        ["color"] = color,
        ["maxWidth"] = TEXT_WIDTH - (row.iconSlot and ICON_SIZE + ICON_GAP or 0),
        ["maxLines"] = 1,
      })
      children[i] = ui.row({
        ["key"] = row.key,
        ["height"] = ROW_HEIGHT,
        ["paddingH"] = ROW_PADDING,
        ["align"] = "center",
        ["gap"] = ICON_GAP,
        ["radius"] = radius,
        ["fill"] = hovered and "hover" or nil,
        ["onHover"] = "onMenuHover",
        ["onClick"] = function()
          row.run()
          panel.close()
        end,
      }, content)
    end
  end
  local list = ui.column({ ["align"] = "stretch" }, children)
  if #rows > MAX_ROWS then
    list = ui.scroll({ ["height"] = MAX_ROWS * ROW_HEIGHT }, { list })
  end
  panel.render(list)
end

function onMenuHover(state, key)
  if state == "true" then
    hoveredKey = key
  elseif hoveredKey == key then
    hoveredKey = nil
  end
  render()
end

-- Opened with `noctalia msg panel-toggle`, so for no icon: all open windows, in the
-- order of the taskbar.
local function windowList()
  local list = {}
  local windows = noctalia.state.get("lastWindows")
  for _, w in ipairs(type(windows) == "table" and windows or {}) do
    local appId = type(w.app_id) == "string" and w.app_id or ""
    local icon = nil
    if appId ~= "" and not string.find(appId, "/", 1, true) then
      icon = noctalia.appIconPath(appId, ICON_SIZE)
    end
    list[#list + 1] = {
      id = w.id,
      title = type(w.title) == "string" and w.title ~= "" and w.title or appId,
      icon = icon,
    }
  end
  return #list > 0 and { hidden = list } or nil
end

function onOpen()
  hoveredKey = nil
  -- The widget sets "menuOpen" before it toggles the panel.
  if noctalia.state.get("menuOpen") == true then
    target = validTarget(noctalia.state.get("menuTarget"))
  else
    target = windowList()
  end
  if target == nil then
    panel.close()
    return
  end
  setMenuOpen(true)
  rows = buildRows()
  render()
end

function onClose()
  setMenuOpen(false)
end
