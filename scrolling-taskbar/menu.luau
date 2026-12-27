--!nonstrict
-- The right-click menu: the plugin's [[panel]] "menu" (plugin.toml). The host
-- does what a script cannot: it opens the panel at the real click position,
-- attaches it to the bar or floats it (Settings -> Plugins -> Placement), draws
-- the card with its shadow and animation, and closes it on Esc or an outside
-- click. This script only fills in the rows.
--
-- taskbar.luau's toggleMenu publishes the clicked tile ("menuTarget", a plain
-- table) and toggles the panel; onOpen reads it. The runtime outlives a close,
-- so everything per-menu is reset in onOpen. "menuOpen" tells the widget whether
-- the next toggle opens or closes.
--
-- Rows mirror the built-in taskbar's per-window menu (openTaskContextMenu,
-- taskbar_widget.cpp:3133-3200; labels from assets/translations/en.json):
-- Pin/Unpin, the app's desktop actions (the widget reads them from the
-- .desktop file), Minimise/Restore, separator, Close, Close All (only when the
-- app has >1 window). A pinned-not-open tile has the pin toggle and the desktop
-- actions only. Pin/Unpin writes the membership set (widget.taskbar.pinned)
-- through `noctalia msg config-set`; the widget's onConfigChanged then
-- reconciles the order file - the built-in's own path (setEntryPinned), with its
-- known bar-reload side effect. The config write is the only persistent route:
-- the order file alone would be re-filtered by the config membership set at the
-- next load (taskbar.luau loadPinOrder).

-- The host exposes tr() only as noctalia.tr (luau_host.cpp kNoctaliaBaseLib);
-- the replica harnesses stub a local `tr` before this source, so capture it
-- before shadowing. In a bare `luau` run the key itself is the label.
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

-- The target the widget published right before the toggle; nil for a
-- missing or invalid one. Follow-up step 6: a pinned-not-open end tile
-- publishes { pin = <id> } (no window id - there is no window).
local function validTarget(t)
  if type(t) ~= "table" then
    return nil
  end
  if type(t.id) == "string" and t.id ~= "" then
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

-- Pin matching mirrors taskbar.luau normalizeAppId (case + ".foo"/-wrapped
-- forms), so the toggle finds the config id matching the window's app.
local function normalizeAppId(value)
  local s = string.lower(value)
  s = string.gsub(s, "^%.", "")
  s = string.gsub(s, "%-wrapped$", "")
  return s
end

-- The membership list as a TOML array literal (double-quoted strings; the
-- config-set value is parsed as TOML - shell.mdx "config-set").
local function pinsTomlArray(list)
  local parts = {}
  for _, id in ipairs(list) do
    local s = string.gsub(id, "\\", "\\\\")
    s = string.gsub(s, '"', '\\"')
    parts[#parts + 1] = '"' .. s .. '"'
  end
  return "[" .. table.concat(parts, ", ") .. "]"
end

-- Pin/Unpin: toggle the app's membership in widget.taskbar.pinned through
-- the config-set CLI (the only config-write route plugins have). The widget
-- reacts via onConfigChanged (loadPinOrder reconciles the order file with
-- the new membership set); the menu never touches the order file itself.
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

-- A desktop action ("New Window", ...): Exec comes from the app's own desktop
-- file with the field codes already resolved (taskbar.luau desktopActions).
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

-- The stock menu's rows (taskbar_widget.cpp:3133-3200): pin/unpin, the app's
-- desktop actions, one minimise/restore row per window that supports it (with
-- the window title when there are several), a separator, Close, and Close All
-- for more than one window. A pinned-not-open tile has no window rows.
local function buildRows()
  local rows = {}
  local function add(key, text, run)
    rows[#rows + 1] = { key = key, text = text, run = run }
  end
  if type(target.appId) == "string" and target.appId ~= "" then
    add("pin", target.pinned == true and tr("menu.unpin") or tr("menu.pin"),
      function() togglePin(target.appId) end)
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

-- The stock context menu's rows (lib/ui/controls/context_menu.cpp, style.h): 32px
-- rows of 13px text, 10px separators and a "hover" fill. The card is the host's.
local ROW_HEIGHT = 32
local ROW_PADDING = 8
local SEPARATOR_HEIGHT = 10
local FONT_SIZE = 13
local ROW_RADIUS = 9
-- plugin.toml width 270 - the host's 14px card padding and the row padding.
local TEXT_WIDTH = 270 - 2 * (14 + ROW_PADDING)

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
        ["key"] = "separator",
        ["height"] = SEPARATOR_HEIGHT,
        ["justify"] = "center",
        ["align"] = "stretch",
      }, {
        ui.box({ ["height"] = 1, ["fill"] = "outline_variant" }),
      })
    else
      local hovered = row.key == hoveredKey
      children[i] = ui.row({
        ["key"] = row.key,
        ["height"] = ROW_HEIGHT,
        ["paddingH"] = ROW_PADDING,
        ["align"] = "center",
        ["radius"] = radius,
        ["fill"] = hovered and "hover" or nil,
        ["onHover"] = "onMenuHover",
        ["onClick"] = function()
          row.run()
          panel.close()
        end,
      }, {
        ui.label({
          ["text"] = row.text,
          ["fontSize"] = FONT_SIZE,
          ["color"] = hovered and "on_hover" or "on_surface",
          ["maxWidth"] = TEXT_WIDTH,
          ["maxLines"] = 1,
        }),
      })
    end
  end
  panel.render(ui.column({ ["align"] = "stretch" }, children))
end

function onMenuHover(state, key)
  if state == "true" then
    hoveredKey = key
  elseif hoveredKey == key then
    hoveredKey = nil
  end
  render()
end

function onOpen()
  hoveredKey = nil
  target = validTarget(noctalia.state.get("menuTarget"))
  if target == nil then
    panel.close() -- opened by id before any tile was right-clicked
    return
  end
  setMenuOpen(true)
  rows = buildRows()
  render()
end

function onClose()
  setMenuOpen(false)
end
