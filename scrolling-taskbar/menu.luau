--!nonstrict
-- Step 24: the right-click menu layer (plugin.toml [[layer]] id = "menu").
-- The taskbar widget's showMenuLayer publishes the target window through the
-- plugin state channel ("menuTarget", a plain table) and shows this layer.
-- A layer runtime is created on show and destroyed on hide (entries.mdx
-- "Layer entries": one runtime per output while shown), so the top level
-- reads the target here once: the layer host's show is a NO-OP while the
-- layer is already shown (plugin_layer_host.cpp show()), so a second
-- right-click never re-runs the top level. Toggle-close fix (2026-12-23):
-- the re-right-click toggle moved to the widget - taskbar.luau's
-- showMenuLayer reads the "menuOpen" state flag and hides from its own
-- thread; the old state.watch("menuTarget") hide raced the widget's show
-- (PLAN-notes.md Problems). This runtime only clears "menuOpen" on its
-- hide paths below.
--
-- Entries mirror the built-in taskbar's per-window menu (openTaskContextMenu,
-- taskbar_widget.cpp:3133-3200; labels from assets/translations/en.json):
-- Pin/Unpin, Minimise/Restore, separator, Close, Close All (only when the
-- app has >1 window). Desktop-entry actions are skipped: plugins cannot read
-- the desktop-entry database (step 13). The window actions are the tile
-- actions themselves - the same noctalia.umbriel.action calls (window-focus
-- / window-minimize / window-close). Pin/Unpin writes the membership set
-- (widget.taskbar.pinned) through `noctalia msg config-set`; the widget's
-- onConfigChanged then reconciles the order file - the built-in's own path
-- (setEntryPinned), with its known bar-reload side effect. The config write
-- is the only persistent route: the order file alone would be re-filtered by
-- the config membership set at the next load (taskbar.luau loadPinOrder).
--
-- v5.8.0 constraints (PLAN-notes.md §Phase 2 research "Right-click menu
-- re-investigation"): no pointer coords reach the widget script. Follow-up
-- step 5 works around that: the widget computes the hovered tile's in-strip
-- offset itself and sets the layer's left margin with noctalia.layer.configure
-- BEFORE show (plugin_layer.cpp births the surface AT the configured margins,
-- script runs after - no jump frame), so the menu opens under the clicked
-- tile; the manifest margins are the base/fallback. No script key path, so
-- Esc cannot reach this script (keyboard = "none" stays: an on-demand layer
-- would take seat focus and darken the bar's active dot). Step 25 dismiss
-- paths: any re-right-click while shown hides (the widget's showMenuLayer
-- toggle), and the "dismiss" catcher layer (menu-dismiss.luau) closes on
-- any left click outside the menu. Limits: the catcher covers everything below the bar
-- strip, and containers accept BTN_LEFT only - right-clicks there are
-- swallowed; Esc stays a documented gap. Follow-up step 6: a right-click on
-- a pinned-not-open end tile targets the pin (the widget publishes it as
-- { pin = id }) and the menu offers the pin toggle alone.
-- The host exposes tr() only as noctalia.tr (luau_host.cpp kNoctaliaBaseLib)
-- - there is no bare global; the usability pass (2b71396) called bare tr()
-- here and every menu render died on it (journal 2026-12-23). The replica
-- harnesses stub `tr` as a local in the shared chunk before this source is
-- appended: capture it before shadowing so those checks keep working; in a
-- bare `luau` run the key itself is the label.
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

local function hide()
  -- Toggle-close fix (2026-12-23): clear the widget's open flag BEFORE the
  -- hides, so the next right-click opens instead of toggling closed.
  if type(noctalia) == "table" and type(noctalia.state) == "table"
      and type(noctalia.state.set) == "function" then
    noctalia.state.set("menuOpen", false)
  end
  if type(noctalia) == "table" and type(noctalia.layer) == "table"
      and type(noctalia.layer.hide) == "function" then
    noctalia.layer.hide("menu")
    noctalia.layer.hide("dismiss") -- the outside-click catcher goes down with it
  end
end

-- Test escape hatch (step 23 live check): if the pointer test ever leaves
-- the menu up, this brings it down without a click on the entry.
function onIpc(event, payload)
  if event == "ping" and payload == "hide" then
    hide()
  end
end

-- The target window published by the widget right before layer.show. A
-- right-click on a gap (or no target published) yields an empty/invalid
-- table - one informational entry only. Follow-up step 6: a pinned-not-open
-- end tile publishes { pin = <id> } (no window id - there is no window);
-- validTarget accepts that shape and render builds the pin-toggle-only menu.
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
do
  if type(noctalia) == "table" and type(noctalia.state) == "table"
      and type(noctalia.state.get) == "function" then
    local ok, t = pcall(noctalia.state.get, "menuTarget")
    if ok then
      target = validTarget(t)
    end
  end
end

-- The tile action itself (taskbar.luau windowAction): a typed Umbriel action
-- on the window id. Guarded like the widget's so a bare `luau` run loads.
local function windowAction(actionName, id)
  if type(noctalia) ~= "table" or type(noctalia.umbriel) ~= "table"
      or type(noctalia.umbriel.action) ~= "function" then
    return
  end
  local sent = noctalia.umbriel.action({ action = actionName, window = id }, function(ok, err)
    if not ok and type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: menu " .. actionName .. " " .. id
        .. " rejected: " .. tostring(err))
    end
  end)
  if not sent and type(noctalia.log) == "function" then
    noctalia.log("scrolling-taskbar: menu " .. actionName .. " " .. id
      .. " not sent: no umbriel socket")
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
  if ok and type(list) == "table" then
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

local function render()
  if target == nil then
    -- Right-click on a gap (no window tile under the pointer): the built-in
    -- opens no menu there (its dead zone opens the control center); ours
    -- opened at the fixed spot, so say so instead of showing dead entries.
    layer.render(ui.column({
      ["fill"] = "surface_container",
      ["radius"] = 8,
      ["border"] = "primary",
      ["borderWidth"] = 1,
      ["padding"] = 4,
      ["minWidth"] = 200,
    }, {
      ui.button({
        ["key"] = "none",
        ["text"] = tr("menu.no_window"),
        ["onClick"] = function() hide() end,
      }),
    }))
    return
  end
  -- Built-in order (taskbar_widget.cpp:3133-3200): pin/unpin first, then the
  -- window minimize/restore row (skipped when the window can neither be
  -- minimised nor restored - umbriel minimises floating windows only), a
  -- separator, Close, and Close All when the app has more than one window.
  -- Follow-up step 6: a pinned-not-open end-tile target gets the pin toggle
  -- ALONE - no window exists, so there is nothing to minimise/close.
  -- Step 4: every label goes through tr() (menu.* keys, translations/en.json).
  local rows = {}
  if type(target.pin) == "string" and target.pin ~= "" then
    rows[#rows + 1] = {
      key = "pin",
      text = target.pinned == true and tr("menu.unpin") or tr("menu.pin"),
      run = function() togglePin(target.appId) end,
    }
  else
    if type(target.appId) == "string" and target.appId ~= "" then
      rows[#rows + 1] = {
        key = "pin",
        text = target.pinned == true and tr("menu.unpin") or tr("menu.pin"),
        run = function() togglePin(target.appId) end,
      }
    end
    if target.minimized == true then
      rows[#rows + 1] = {
        key = "min",
        text = tr("menu.restore"),
        run = function() windowAction("window-focus", target.id) end,
      }
    elseif target.minimizable == true then
      rows[#rows + 1] = {
        key = "min",
        text = tr("menu.minimise"),
        run = function() windowAction("window-minimize", target.id) end,
      }
    end
    rows[#rows + 1] = {
      key = "close",
      text = tr("menu.close"),
      separator = #rows > 0,
      run = function() windowAction("window-close", target.id) end,
    }
    local ids = type(target.appWindowIds) == "table" and target.appWindowIds or {}
    if #ids > 1 then
      rows[#rows + 1] = {
        key = "closeall",
        text = tr("menu.close_all"),
        run = function()
          for _, id in ipairs(ids) do
            windowAction("window-close", id)
          end
        end,
      }
    end
  end
  local children = {}
  for _, row in ipairs(rows) do
    if row.separator then
      children[#children + 1] = ui.separator({ ["thickness"] = 1, ["spacing"] = 4 })
    end
    children[#children + 1] = ui.button({
      ["key"] = row.key,
      ["text"] = row.text,
      ["contentAlign"] = "start",
      ["onClick"] = function()
        -- Pick = act, then close: the guarded calls are queued before the
        -- layer hide is processed, and the menu is down either way.
        row.run()
        hide()
      end,
    })
  end
  layer.render(ui.column({
    ["fill"] = "surface_container",
    ["radius"] = 8,
    ["border"] = "primary",
    ["borderWidth"] = 1,
    ["padding"] = 4,
    ["minWidth"] = 200,
  }, children))
end

-- Toggle-close fix (2026-12-23): this spot used to hold the step-25
-- state.watch("menuTarget") that hid on any publish (a re-right-click
-- while shown). Its "no hide-then-reshow race" claim was PROVEN FALSE
-- (PLAN-notes.md Problems, journal 2026-12-23): the store notifies
-- watchers asynchronously via the runtime mailbox (plugin_state_store.cpp),
-- so the hide could land AFTER the widget's next layer.show - flaky
-- "stays open / reappears". The toggle now lives in the widget
-- (taskbar.luau showMenuLayer, the "menuOpen" flag): the close decision
-- and both hides ride the widget's ordered side-effect queue.

-- Guarded so a plain `luau` run (no host globals) loads, like taskbar.luau.
if type(layer) == "table" and type(ui) == "table"
    and type(layer.render) == "function" then
  render()
end