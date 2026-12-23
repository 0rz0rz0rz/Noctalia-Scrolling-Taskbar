--!nonstrict
-- Scrolling Taskbar widget (steps 4-6: position sort + pinned apps).
--
-- Subscribes to the compositor's `windows` event stream
-- (noctalia.compositor.subscribe, needs plugin_api 54) and renders the open
-- window titles in the bar. Umbriel sends full snapshots: every `windows`
-- event replaces the local list (umbriel docs/user/ipc.md "Event stream").
-- Step 4 orders the snapshot by scrolling-layout column/row (left to right);
-- step 5 adds the x/y fallback for floating/unslotted windows. Step 6 renders
-- through barWidget.render (declarative ui.* tree): one tile per window plus
-- pinned apps that are not running at the end - dimmed, click launches them
-- (gtk-launch). Running pinned apps simply join the position-sorted set; the
-- built-in taskbar's pin-first order does not apply here. Step 7 adds the
-- window click actions: left-click focuses a window, middle-click closes the
-- one under the pointer, both through noctalia.umbriel.action. Step 8 turns
-- the click into the built-in state toggle (restore minimized, focus
-- unfocused, minimize the focused window) and makes a wheel scroll over a
-- tile cycle that tile's app windows. Step 9 merges a pinned app's several
-- windows into ONE tile with a count, placed at the leftmost window's
-- position. Step 10 replaces the text labels with per-window app ICONS
-- (noctalia.appIconPath, window titles as tooltips) and marks the focused
-- window with a small dot under its icon in the palette primary color, like
-- the built-in taskbar's active indicator. Step 11 budgets the strip width:
-- the tile tail that does not fit the derived lane budget is hidden, so the
-- strip is never cut off at the bar edge. Step 12 makes the dimmed pinned
-- tiles drag-reorderable: the whole tile is a ui.dragSource (bar
-- drag-and-drop, plugin_api >= 38), thin ui.dropZone insertion slots sit
-- between them. Step 21 makes EVERY adjacent tile gap equal item_spacing:
-- the strip carries no container gap, each tile carries half the gap as
-- padding, and the drop slots are zero-width - the old 4px slot widened the
-- running->pin boundary to 2*spacing+4. Step 19 retry: a completed drop
-- persists the new order to
-- pin-order.json under noctalia.pluginDataDir() - NOT through
-- `noctalia msg config-set widget.taskbar.pinned`: a config write trips the
-- bar reload gate (bar.cpp:1522-1538) that destroys+recreates EVERY bar
-- widget (the drop flicker, user 2026-12-20; the built-in takes the
-- identical config path, so the rebuild is inherent to config-based
-- persistence). widget.taskbar.pinned stays the first-run seed + the
-- membership set; the file is the restart-persistent order store.
-- Step 14 declares the appearance
-- settings as plugin settings (plugin.toml [[setting]], Settings -> Plugins):
-- icon_size, item_spacing, pinned_opacity, show_active_indicator,
-- active_indicator_color. Step 15 declares the behavior settings the same
-- way: auto_sort (position sort on/off), scroll_cycle (step 8 wheel cycling
-- on/off), merge_multi_window (step 9 pinned merge on/off), show_tooltips
-- (step 10 hover tooltips on/off). The step-11 knobs max_width and
-- bar_reserve_px were REMOVED 2026-12-21 ("Remove both knobs"): the strip
-- budget is now derived from the live bar config, see stripBudgetPx below.
-- Step 25 (2026-12-21): the pin drag band got wider - Menu fix 3's overlap
-- left only the 8px side bands grabbable; the tile is now glyph-left +
-- itemSpacing-wide drag strip right (no overlap), marked with a grip cursor
-- and three dots. Step 26 (2026-12-21): a 1px hairline between the window
-- group and the pin group (user: separator between active and inactive
-- apps), drawn only when BOTH groups exist; it costs itemSpacing, the
-- boundary gap the tiles already left, so the budget shape is unchanged.
-- Top level only defines state and guards sandbox calls, so plain
-- `luau taskbar.luau` still works as a syntax/top-level check.
-- Same tr()/trp() resolution as menu.luau: the host exposes them only as
-- noctalia.tr()/noctalia.trp() (no bare global); the replica harness stubs
-- are captured before shadowing; a bare `luau` run falls back to the key.
local _stubTr, _stubTrp = tr, trp
local function tr(key, subst)
  if type(noctalia) == "table" and type(noctalia.tr) == "function" then
    return noctalia.tr(key, subst)
  end
  if _stubTr ~= nil then
    return _stubTr(key, subst)
  end
  return key
end
local function trp(key, count, subst)
  if type(noctalia) == "table" and type(noctalia.trp) == "function" then
    return noctalia.trp(key, count, subst)
  end
  if _stubTrp ~= nil then
    return _stubTrp(key, count, subst)
  end
  return key
end

local windows = {}        -- latest `windows` snapshot, ordered by layout position
local pinnedIds = {}      -- pin list in configured order, read-only (widget.taskbar.pinned)
local pinOpacity = 0.5    -- dimming for pinned-but-not-running tiles
-- Step 14: appearance settings, declared as plugin settings in plugin.toml
-- ([[setting]], edited under Settings -> Plugins) and read via
-- noctalia.getConfig in refreshAppearance(). The locals start at hard-coded
-- fallbacks; the host seeds the plugin.toml manifest defaults into getConfig,
-- so the live bar follows the manifest (icon_size/item_spacing default 16 and
-- show_tooltips false since 2026-12-20 differ from the fallbacks on purpose).
local iconSize = 20                    -- icon_size: icon edge px; tile width follows
local itemSpacing = 6                  -- item_spacing: gap between strip tiles, px
local showActiveIndicator = true       -- show_active_indicator: dot under the active icon
local activeIndicatorColor = "primary" -- active_indicator_color: dot fill, role or hex
-- Step 15: behavior settings, same plugin.toml [[setting]] pattern. The
-- locals start at the current behavior, so a host-less load is unchanged.
local autoSort = true         -- auto_sort: order entries by window position
local scrollCycle = true      -- scroll_cycle: wheel over a tile cycles its app
local mergeMultiWindow = true -- merge_multi_window: pinned app's windows -> one tile
local showTooltips = true     -- show_tooltips: titles/hints as hover tooltips
-- Usability step 3 (2026-12-22): same pattern, gates the step-7 close.
local middleClickClose = true -- middle_click_close: middle-click closes the hovered window
local debugText = nil     -- transient text set by the ping IPC hook
local status = "loading"  -- loading | ready | unsupported | error | failed
local errorMessage = ""
-- Usability step 5: transient failure label (launch/action), shown while
-- status == "failed"; the next windows event replaces it (no timer/clearing).
local statusMessage = nil
-- Forward declaration: showFailure() (defined near launchPin, below) draws the
-- label immediately; render itself is assigned next to its definition.
local render
local subscriptionId = nil
local hoveredWindowId = nil -- step 7: window id of the tile under the pointer, for middle-click
local hoveredPinId = nil -- follow-up step 6: pin id of a pinned-not-open end tile under the pointer

local function displayName(w)
  if type(w.title) == "string" and w.title ~= "" then
    return w.title
  end
  if type(w.app_id) == "string" and w.app_id ~= "" then
    return w.app_id
  end
  return "?"
end

-- Umbriel enumerates windows in focus-recency order, NOT layout order (the
-- fixture mismatch), and x/y of a slotted window are unreliable off-screen
-- (large negative x off-screen), so slotted windows order by the stable
-- column/row slots. -1 = floating or another layout: those take the x/y
-- fallback below.
local function layoutSlot(w)
  if w.floating == true then
    return nil
  end
  local col, row = w.column, w.row
  if type(col) == "number" and type(row) == "number" and col >= 0 and row >= 0 then
    return col, row
  end
  return nil
end

-- Step 5: the unslotted tail (floating or other layout) orders by x, then y.
-- Umbriel reports x/y for every window: a slotted window its layout slot box,
-- a float its own position; the source says ordering a listing by these
-- positions then matches the strip or tile tree (umbriel
-- src/server/ipc_commands.cpp:988-1012). y breaks x ties: reading order is
-- left-to-right, top-to-bottom, and the unified-taskbar precedent sorts
-- order_x then order_y (model.luau:1049-1052). A window with no numeric x
-- keeps the snapshot order at the very end of the tail.
local function fallbackPos(w)
  if type(w.x) ~= "number" then
    return nil, nil
  end
  local y = w.y
  if type(y) ~= "number" then
    y = math.huge -- a known y beats an unknown one at the same x
  end
  return w.x, y
end

-- Luau's table.sort is unstable, so the snapshot index rides along as the
-- tie-break: equal keys keep snapshot order, and the result never depends
-- on the sort algorithm. Slotted windows come first by (column, row); the
-- unslotted tail follows by (x, y); windows without even an x keep their
-- snapshot order at the end.
local function sortForLayout(list)
  local decorated = {}
  for i, w in ipairs(list) do
    local col, row = layoutSlot(w)
    local x, y = fallbackPos(w)
    decorated[#decorated + 1] = { w = w, i = i, col = col, row = row, x = x, y = y }
  end
  table.sort(decorated, function(a, b)
    if a.col ~= nil and b.col ~= nil then
      if a.col ~= b.col then return a.col < b.col end
      if a.row ~= b.row then return a.row < b.row end
      return a.i < b.i
    elseif a.col ~= nil then
      return true
    elseif b.col ~= nil then
      return false
    end
    if a.x ~= nil and b.x ~= nil then
      if a.x ~= b.x then return a.x < b.x end
      if a.y ~= b.y then return a.y < b.y end
      return a.i < b.i
    elseif a.x ~= nil then
      return true
    elseif b.x ~= nil then
      return false
    end
    return a.i < b.i
  end)
  local sorted = {}
  for j, d in ipairs(decorated) do
    sorted[j] = d.w
  end
  return sorted
end

-- Step 6: the built-in taskbar's pin list, the MEMBERSHIP SET of pinned apps
-- and the FIRST-RUN seed. getSetting watches every path read here; an edit
-- fires onConfigChanged(). Step 19 retry: the ORDER no longer lives here -
-- it is pin-order.json under noctalia.pluginDataDir() (loadPinOrder below);
-- the config value stays at the seed and goes stale after the first drop
-- (accepted limitation: the plugin is the taskbar). An external add/remove
-- still flows through: loadPinOrder reconciles the membership set on every
-- config change. Step 14: the dimming no longer reads
-- widget.taskbar.pinned_opacity - it is the plugin's own pinned_opacity
-- setting (refreshAppearance below). Returns nil when the key is absent:
-- that imposes no membership filter (the file order then stands alone).
local function readConfigPins()
  if type(noctalia) ~= "table" or type(noctalia.getSetting) ~= "function" then
    return nil
  end
  local list = noctalia.getSetting("widget.taskbar.pinned")
  if type(list) ~= "table" then
    return nil
  end
  local out = {}
  for _, id in ipairs(list) do
    if type(id) == "string" and id ~= "" then
      out[#out + 1] = id
    end
  end
  return out
end

-- Pin -> window matching: a subset of the built-in taskbar's rules
-- (taskbar_widget.cpp:553 taskMatchesDesktopEntry): case-insensitive id
-- match plus the ".foo-wrapped" style wrapper ids the icon resolver handles
-- (runtime-api.mdx appIconPath). The StartupWMClass / display-name fallbacks
-- need the desktop-entry database, which plugins cannot read; a window whose
-- app id matches neither form keeps its own tile while its pin stays dimmed
-- at the end.
local function normalizeAppId(value)
  local s = string.lower(value)
  s = string.gsub(s, "^%.", "")
  s = string.gsub(s, "%-wrapped$", "")
  return s
end

-- Pinned ids with no matching window, in pin-list order: they render at the
-- very end, after all open windows. Running pinned apps are NOT listed here -
-- their windows already sit in the position-sorted set above.
local function pinsNotRunning()
  local tail = {}
  if #pinnedIds == 0 then
    return tail
  end
  local running = {}
  for _, w in ipairs(windows) do
    if type(w.app_id) == "string" and w.app_id ~= "" then
      running[normalizeAppId(w.app_id)] = true
    end
  end
  for _, id in ipairs(pinnedIds) do
    if not running[normalizeAppId(id)] then
      tail[#tail + 1] = id
    end
  end
  return tail
end

-- Step 9: display tiles for the sorted windows. A PINNED app with several
-- windows collapses into ONE tile at its leftmost window's position (the
-- first sighting in the sorted list), carrying the window count; non-pinned
-- apps keep one tile per window, and a pinned app with a single window stays
-- a plain tile. Built-in precedent: applyPinnedMerge (taskbar_widget.cpp
-- :671-733) merges every pinned app into one tile carrying instanceCount.
-- Divergences (recorded in PLAN-notes.md): the built-in representative is the
-- ACTIVE window and it also merges single-window pins (labelled with the
-- desktop entry name, which plugins cannot read); this plugin places the
-- merged tile at the LEFTMOST window's sorted position, labels it with that
-- window's title plus " ×N", and leaves single-window pins alone.
local function displayTiles()
  local pins = {}
  for _, id in ipairs(pinnedIds) do
    pins[normalizeAppId(id)] = true
  end
  local countByApp, firstAt = {}, {}
  for i, w in ipairs(windows) do
    local app = type(w.app_id) == "string" and normalizeAppId(w.app_id) or ""
    if app ~= "" and pins[app] then
      countByApp[app] = (countByApp[app] or 0) + 1
      if firstAt[app] == nil then
        firstAt[app] = i -- sorted list: the first sighting is the leftmost
      end
    end
  end
  local tiles = {}
  for i, w in ipairs(windows) do
    local app = type(w.app_id) == "string" and normalizeAppId(w.app_id) or ""
    -- Step 15: merge_multi_window = false keeps one tile per window even for
    -- a pinned app with several windows.
    if mergeMultiWindow and app ~= "" and pins[app] and countByApp[app] >= 2 then
      if firstAt[app] == i then
        local titles = {}
        local members = 0
        for _, v in ipairs(windows) do
          if type(v.app_id) == "string" and normalizeAppId(v.app_id) == app then
            members = members + 1
            titles[#titles + 1] = displayName(v)
          end
        end
        tiles[#tiles + 1] = { w = w, count = members, titles = titles }
      end
      -- the app's other windows are represented by the merged tile
    else
      tiles[#tiles + 1] = { w = w, count = 1 }
    end
  end
  return tiles
end

-- Usability step 5: launch/action failures get a visible status label instead
-- of log-only. Callers pass tr(key, subst) (dynamic parts ride as tr()
-- substitutions, never concatenated into the label); the label follows the
-- existing status lifecycle - the next windows event puts status back to
-- "ready" and the strip returns.
local function showFailure(text)
  status = "failed"
  statusMessage = text
  render()
end

-- Substitution value for a window action: the window's display name while it
-- is still in the snapshot, the raw id otherwise.
local function windowLabel(id)
  for _, w in ipairs(windows) do
    if w.id == id then
      return displayName(w)
    end
  end
  return id
end

-- Click-launch for a pinned-not-running tile: gtk-launch resolves the
-- desktop-entry id (the community-plugins convention, e.g. home-drawer
-- core/apps.luau:142). direct-argv form (plugin_api 24): no shell parsing.
-- runAsync returns false when the spawn failed (luau_host.cpp luau_runAsync).
local function launchPin(id)
  if type(noctalia) == "table" and type(noctalia.runAsync) == "function" then
    local launched = noctalia.runAsync({ "gtk-launch", id })
    if type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: launch " .. id .. " -> " .. tostring(launched))
    end
    if not launched then
      showFailure(tr("status.launch_failed", { app = id }))
    end
  end
end

-- Step 12: drag-to-reorder pins. The bar's drag-and-drop (plugin_api >= 38,
-- "bar-drag-and-drop"; declarative-ui.mdx "Drag and drop") gives every
-- pinned-not-running tile a ui.dragSource and thin ui.dropZone insertion
-- slots between them. The host owns the gesture (pointer capture, ghost,
-- target highlight); the plugin gets ONE callback after a completed drop:
-- onPinDrop(payload, value) - defined after render(), below. The reorder
-- math is pure and replica-tested.
local DRAG_TYPE = "pin"
-- Step 21: zero-width slots. The strip container carries no gap (the spacing
-- rides as half-gap padding on each tile), so a slot between tiles adds
-- nothing to the tile-to-tile distance and every adjacent gap stays
-- item_spacing; the old 4px slot + its two gaps widened the running->pin
-- boundary to 2*spacing+4. hitSlop keeps the drag-only hit radius unchanged;
-- expandOnDrag is inert at width 0 (a collapsed-zero zone expands along its
-- other axis), kept for the documented sortable-list recipe shape.
local DROP_ZONE_W = 0      -- insertion slot width across the strip axis
local DROP_HIT_SLOP = 16   -- drag-only hit distance around a slot
-- Step 7b: the capsule padding ring right of the last tile (dbg-56 crop:
-- 337..346) carries NO input area - the widget root area ends at the uiHost
-- width (plugin_widget.cpp sizes m_area to it) and the bar's capsule outset
-- only makes the ring hit-testable against the widget OUTER node, whose
-- ancestors accept no button (input_dispatcher walk-up) - so right-clicks
-- aimed at the dim end tile's edge died in silence. A transparent tail
-- filler widens the root so the widget area covers the ring; cost: the
-- capsule ink grows by the same px.
local RING_FILL_PX = 9

-- Parse a drop-slot value: "end" or "before|<anchor id>". Returns the place
-- and the anchor (nil for "end"). Anything else is invalid -> nil.
local function parseDropValue(value)
  if value == "end" then
    return "end", nil
  end
  if type(value) ~= "string" then
    return nil, nil
  end
  local bar = string.find(value, "|", 1, true)
  if bar == nil then
    return nil, nil
  end
  return string.sub(value, 1, bar - 1), string.sub(value, bar + 1)
end

-- Pure reorder math: move draggedId immediately before anchor (or to the end
-- of the FULL pin list) and return the new list, or nil when nothing changes
-- or the drop is stale/invalid (dragged or anchor no longer in the list,
-- invalid value). The dragged pin lands immediately before the anchor in the
-- full list, so the dimmed tail - a subsequence of it - shows the dragged
-- pin right before the anchor. No-op drops never write the order file.
local function applyPinReorder(list, draggedId, value)
  local place, anchor = parseDropValue(value)
  if place == nil then
    return nil
  end
  local from
  for i, id in ipairs(list) do
    if id == draggedId then
      from = i
      break
    end
  end
  if from == nil then
    return nil -- stale drag: the pin left the list mid-drag
  end
  local to
  if place == "end" then
    to = #list
  else
    to = nil
    for i, id in ipairs(list) do
      if id == anchor then
        to = i
        break
      end
    end
    if to == nil then
      return nil -- stale anchor: the anchor pin left the list mid-drag
    end
  end
  if place == "before" and to == from then
    return nil -- dropped on itself
  end
  -- Insertion slot in the list WITH the dragged pin removed (1-based).
  local insertAt
  if place == "end" then
    insertAt = #list
  elseif to < from then
    insertAt = to
  else
    insertAt = to - 1
  end
  if insertAt == from then
    return nil -- the pin is already exactly there: no write
  end
  local out = {}
  local k = 0
  for i, id in ipairs(list) do
    if i ~= from then
      if k == insertAt - 1 then
        out[#out + 1] = draggedId
      end
      out[#out + 1] = id
      k = k + 1
    end
  end
  if k == insertAt - 1 then
    out[#out + 1] = draggedId
  end
  return out
end

-- Step 19 retry: the pin ORDER lives in a file under noctalia.pluginDataDir()
-- (runtime-api.mdx "Persisting data across restarts": the sanctioned
-- cross-restart store; pluginDir() is a runtime copy that updates rewrite,
-- data/ survives). A config-set write instead trips the bar reload gate
-- (bar.cpp:1522-1538: cfg.widgets changed) that destroys+recreates EVERY
-- bar widget - the whole-bar flash on drop (user 2026-12-20: "it still
-- flickers"; the built-in commitDragReorder takes the identical config path,
-- taskbar_widget.cpp:391-411, so the rebuild is inherent). The file write
-- triggers no reload: a drop reorders the strip in place.

local PIN_ORDER_FILE = "pin-order.json"

local function pinOrderFilePath()
  if type(noctalia) ~= "table" or type(noctalia.pluginDataDir) ~= "function" then
    return nil
  end
  local ok, dir = pcall(noctalia.pluginDataDir)
  if not ok or type(dir) ~= "string" or dir == "" then
    return nil
  end
  return dir .. "/" .. PIN_ORDER_FILE
end

-- The saved order: a JSON array of pin ids. nil = absent, unreadable or
-- malformed (the caller falls back to the config seed).
local function readPinOrderFile(path)
  if type(noctalia.json) ~= "table" or type(noctalia.json.decode) ~= "function"
      or type(noctalia.readFile) ~= "function" then
    return nil
  end
  local ok, raw = pcall(noctalia.readFile, path)
  if not ok or type(raw) ~= "string" or raw == "" then
    return nil
  end
  local ok2, decoded = pcall(noctalia.json.decode, raw)
  if not ok2 or type(decoded) ~= "table" then
    return nil
  end
  local out = {}
  for _, id in ipairs(decoded) do
    if type(id) ~= "string" or id == "" then
      return nil -- one bad entry poisons the file: fall back to the seed
    end
    out[#out + 1] = id
  end
  return out
end

local function writePinOrderFile(path, list)
  if type(noctalia.json) ~= "table" or type(noctalia.json.encode) ~= "function"
      or type(noctalia.writeFile) ~= "function" then
    return false
  end
  local ok, encoded = pcall(noctalia.json.encode, list)
  if not ok or type(encoded) ~= "string" then
    return false
  end
  local ok2, wrote = pcall(noctalia.writeFile, path, encoded)
  return ok2 and wrote == true
end

-- The effective order from the two sources: the file order wins, filtered to
-- the config membership set (an externally removed pin drops out); config
-- pins the file does not know yet append at the end (externally added).
-- membership nil (key absent) = no filter. Duplicates collapse to the first
-- occurrence.
local function reconcilePinOrder(fileOrder, configPins)
  local out, seen = {}, {}
  local function add(id)
    if not seen[id] then
      seen[id] = true
      out[#out + 1] = id
    end
  end
  if configPins ~= nil then
    local inConfig = {}
    for _, id in ipairs(configPins) do
      inConfig[id] = true
    end
    for _, id in ipairs(fileOrder) do
      if inConfig[id] then
        add(id)
      end
    end
    for _, id in ipairs(configPins) do
      add(id)
    end
  else
    for _, id in ipairs(fileOrder) do
      add(id)
    end
  end
  return out
end

local function sameIdList(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i] ~= b[i] then
      return false
    end
  end
  return true
end

-- Step 19 retry: load the effective order (startup + every config change):
-- file order first, reconciled with the config membership set; first run (no
-- file) seeds from the config list. Ensures the file exists and matches the
-- effective order - the only writes here are to the data file, never config.
local function loadPinOrder()
  local configPins = readConfigPins()
  local path = pinOrderFilePath()
  local fileOrder = nil
  if path ~= nil then
    fileOrder = readPinOrderFile(path)
  end
  pinnedIds = reconcilePinOrder(fileOrder or {}, configPins)
  if path ~= nil and (fileOrder == nil or not sameIdList(fileOrder, pinnedIds)) then
    if writePinOrderFile(path, pinnedIds) then
      if type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: pin order "
          .. (fileOrder == nil and "seeded from config" or "reconciled")
          .. " (" .. #pinnedIds .. " pins) -> " .. PIN_ORDER_FILE)
      end
    elseif type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: pin order file write failed")
    end
  end
end

-- Step 19 retry: persist the order after a drop - the data file only, NO
-- config-set (a config write rebuilds every bar widget: the drop flicker).
-- Returns false only when the write failed, so the caller rolls back the
-- optimistic reorder. No data dir (bare luau run): the in-memory order stays,
-- nothing failed from the user's side.
local function persistPinOrder(list)
  local path = pinOrderFilePath()
  if path == nil then
    return true
  end
  if not writePinOrderFile(path, list) then
    if type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: pin order file write failed")
    end
    return false
  end
  return true
end

-- Step 7: window click actions through noctalia.umbriel.action (plugin_api 45+,
-- covered by 54). The typed request takes the window id carried by the windows
-- event (umbriel docs/user/ipc.md "Actions": {"action":"window-focus","window":
-- "<id>"}; docs/user/actions.md window-close). A false return means no Umbriel
-- socket was found and nothing was sent; the callback then reports acceptance
-- or rejection (at most 16 callbacks may be pending per runtime).
local function windowAction(actionName, id)
  if type(noctalia) ~= "table" or type(noctalia.umbriel) ~= "table"
      or type(noctalia.umbriel.action) ~= "function" then
    return
  end
  local sent = noctalia.umbriel.action({ action = actionName, window = id }, function(ok, err)
    if not ok then
      if type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: " .. actionName .. " " .. id .. " rejected: " .. tostring(err))
      end
      showFailure(tr("status.action_rejected",
        { action = actionName, app = windowLabel(id) }))
    end
  end)
  if not sent then
    if type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: " .. actionName .. " " .. id .. " not sent: no umbriel socket")
    end
    showFailure(tr("status.action_not_sent",
      { action = actionName, app = windowLabel(id) }))
  end
end

-- Step 8: the built-in click semantics for a single window (taskbar.mdx:
-- clicking restores a minimized window, focuses an unfocused one, or
-- minimizes the focused one when the compositor allows it; the exact rule is
-- CompositorPlatform::activateOrMinimizeToplevelInfo, compositor_platform.cpp
-- :1122-1134: minimize only when !minimized && minimizable && focused, else
-- activate). Umbriel restores a named minimized window with window-focus
-- (umbriel docs/user/window-states.md "Minimize"), so the three states map
-- onto two actions. State is read at CLICK time from the live list: umbriel
-- replaces the whole snapshot on every change, so a closure holding a stale
-- window table would act on outdated flags.
local function windowById(id)
  for _, w in ipairs(windows) do
    if w.id == id then
      return w
    end
  end
  return nil
end

local function activateOrMinimize(id)
  local w = windowById(id)
  if w == nil then
    return -- the window closed between render and click
  end
  if w.minimized == true then
    windowAction("window-focus", id)
  elseif w.active == true and w.minimizable == true then
    windowAction("window-minimize", id)
  else
    windowAction("window-focus", id)
  end
end

-- Step 7: hover tracking for middle-click. The declarative tree has no
-- per-tile middle-click prop, and the widget-level onMiddleClick() carries no
-- position, so the tiles report enter/leave instead: the handler name is a
-- literal (not a per-render closure), which keeps the host's hover wiring
-- stable across re-renders. The key rides the tile ("win:<id>"). Follow-up
-- step 6: the pinned-not-open end tile reports through its inner hover column
-- ("pinhv:<id>") - the dragSource itself carries no onHover (the
-- reconciler's kDragSource whitelist has onClick only, ui_tree_reconciler.cpp).
function onTileHover(state, key)
  if type(key) ~= "string" then
    return
  end
  if string.sub(key, 1, 4) == "win:" then
    local id = string.sub(key, 5)
    if state == "true" then
      hoveredWindowId = id
    elseif hoveredWindowId == id then
      hoveredWindowId = nil
    end
  elseif string.sub(key, 1, 6) == "pinhv:" then
    local id = string.sub(key, 7)
    if state == "true" then
      hoveredPinId = id
    elseif hoveredPinId == id then
      hoveredPinId = nil
    end
  end
end

-- Step 10: icon tiles replace the text line. Each tile shows the app's icon
-- (noctalia.appIconPath) with the window title in the tooltip; a small dot
-- overlapping the icon bottom marks the window the tile represents as
-- active (built-in
-- semantics: show_active_indicator, default color the primary palette role,
-- taskbar_widget.h:65). The step-4b char cap is gone with the tile text -
-- icons are fixed-size; the strip-width budget is step 11's job.
-- Step 14: the icon edge is the icon_size setting (top of file), not a
-- constant - unified-taskbar precedent was 20 (view.luau:126-131).
-- Step 20: the dot scales with the icon (user: the fixed 5px dot read tiny
-- under big icons). Built-in proportion: the indicator is
-- max(4, round(baseGlyphSize * 0.32)) (taskbar_widget.cpp:1335) and the icon
-- is baseGlyphSize * iconScale, iconScale default 1.0 (taskbar_widget.h:68,
-- taskbar_widget.cpp:877) - so dot/icon ~= 0.32 with a 4px floor. The
-- built-in needs no cap (its glyph range is narrow); 12px keeps ours sane
-- across the 12-48 icon range. The dot stays <= iconSize at every size, so
-- the tile WIDTH (and the budget math) never moves with it - only the tile
-- height does (TAIL_TILE_H, which the drop slots span).
local DOT_ICON_RATIO = 0.32 -- built-in dot-to-icon proportion, above
local DOT_MIN_PX = 4        -- built-in floor: max(4.0F, ...) (cpp:1335)
local DOT_MAX_PX = 12       -- sanity cap across the 12-48 icon range
-- Step 22: the stock tile centres the icon and paints the dot at
-- y = tileSize - d - 0.25 (taskbar_widget.cpp:1360), so the dot overlaps the
-- icon's bottom rows inside the tile. The plugin stacked the dot BELOW the
-- icon (gap 1): the column grew past the pill interior, which pushed the icon
-- ~2px high and clipped the dot's bottom rows on the pill border. The column
-- gap is now DOT_UNDERLAP_PX - dotSize, which parks the dot's bottom edge
-- DOT_UNDERLAP_PX px below the icon bottom (overlap = dotSize -
-- DOT_UNDERLAP_PX) and keeps the column exactly iconSize + DOT_UNDERLAP_PX
-- tall: the icon centre sits DOT_UNDERLAP_PX/2 off the interior centre and
-- the dot bottom is flush with the tile bottom - fully inside the pill.
local DOT_UNDERLAP_PX = 1   -- how far the dot bottom sits under the icon bottom edge
local dotSize = 6           -- step 20: from icon_size; refreshAppearance keeps it in sync
local COUNT_FONT_SIZE = 10
local TAIL_TILE_H = 21 -- step 12: pin tile height; the drop slots span it.
                       -- Step 22: = iconSize + DOT_UNDERLAP_PX; refreshAppearance keeps it in sync.
local iconCache = {} -- app id -> resolved icon path (false = resolved to nothing)

-- Step 14: read the declared plugin settings (plugin.toml [[setting]]). The
-- host seeds every declared key with its manifest default and REBUILDS
-- widgets on a settings change (entries.mdx "Reacting to settings changes"),
-- so the top-level read sees new values; the values in this function cover
-- the no-host shape (plain `luau` run, no getConfig) and match the manifest
-- defaults except where the user asked otherwise (2026-12-20).
-- The clamps mirror the manifest min/max - settings.toml can be hand-edited.
local function refreshAppearance()
  local oldSize = iconSize
  local size, spacing = 20, 6
  local opacity, indicator, indicatorColor = 0.5, true, "primary"
  -- Step 15: behavior settings; the defaults here are the current behavior.
  local auto, cycle, merge, tips, midClose = true, true, true, true, true
  if type(noctalia) == "table" and type(noctalia.getConfig) == "function" then
    local v = noctalia.getConfig("icon_size")
    if type(v) == "number" then size = v end
    v = noctalia.getConfig("item_spacing")
    if type(v) == "number" then spacing = v end
    v = noctalia.getConfig("pinned_opacity")
    if type(v) == "number" then opacity = v end
    v = noctalia.getConfig("show_active_indicator")
    if type(v) == "boolean" then indicator = v end
    v = noctalia.getConfig("active_indicator_color")
    -- An empty string means "auto": dotColorToken falls back to the live
    -- palette read; any other string (role token or hex) goes to fill.
    if type(v) == "string" then indicatorColor = v end
    v = noctalia.getConfig("auto_sort")
    if type(v) == "boolean" then auto = v end
    v = noctalia.getConfig("scroll_cycle")
    if type(v) == "boolean" then cycle = v end
    v = noctalia.getConfig("merge_multi_window")
    if type(v) == "boolean" then merge = v end
    v = noctalia.getConfig("show_tooltips")
    if type(v) == "boolean" then tips = v end
    v = noctalia.getConfig("middle_click_close")
    if type(v) == "boolean" then midClose = v end
  end
  iconSize = math.max(12, math.min(48, math.floor(size)))
  itemSpacing = math.max(0, math.min(48, math.floor(spacing)))
  pinOpacity = math.max(0, math.min(1, opacity))
  showActiveIndicator = indicator
  activeIndicatorColor = indicatorColor
  autoSort, scrollCycle, mergeMultiWindow, showTooltips, middleClickClose =
    auto, cycle, merge, tips, midClose
  -- Step 20: the dot scales with the icon (built-in proportion, see the
  -- DOT_* constants above). It stays <= iconSize, so the tile width never
  -- moves with it; only TAIL_TILE_H (which the drop slots span) does.
  dotSize = math.max(DOT_MIN_PX,
    math.min(DOT_MAX_PX, math.floor(iconSize * DOT_ICON_RATIO + 0.5)))
  TAIL_TILE_H = iconSize + DOT_UNDERLAP_PX
  -- Icon paths resolve at iconSize px: a size change invalidates the cache.
  if iconSize ~= oldSize then
    iconCache = {}
  end
end

-- The host resolver does the desktop-entry matching (runtime-api.mdx "Application
-- icons"), so the window's app id goes in as-is. Results are cached per app id:
-- resolution scans the filesystem on a cache miss (runtime-api.mdx:86). Path-shaped
-- ids are rejected anyway because appIconPath returns an absolute path as-is
-- (unified-taskbar view.luau:123-125 sanitizes the same way).
local function iconPathFor(appId)
  local cached = iconCache[appId]
  if cached ~= nil then
    return cached or nil
  end
  local path = nil
  if type(noctalia) == "table" and type(noctalia.appIconPath) == "function"
      and appId ~= "" and appId ~= "." and appId ~= ".."
      and not string.find(appId, "/", 1, true)
      and not string.find(appId, "\\", 1, true)
      and not string.find(appId, "[%z\1-\31\127]") then
    local value = noctalia.appIconPath(appId, iconSize)
    if type(value) == "string" and value ~= "" then
      path = value
    end
  end
  iconCache[appId] = path or false
  return path
end

-- Step 14: the dot color is the active_indicator_color setting. The
-- declarative tree resolves role tokens ("primary") live against the palette
-- and "#rrggbb[aa]" hex (ui_tree_reconciler.cpp parseColor), so the setting
-- string goes straight to fill. An empty setting falls back to the live
-- palette read (noctalia.getColor, plugin_api >= 31) and then to the role
-- token itself - the dot never carries a hardcoded color.
local function dotColorToken()
  if activeIndicatorColor ~= "" then
    return activeIndicatorColor
  end
  if type(noctalia) == "table" and type(noctalia.getColor) == "function" then
    local hex = noctalia.getColor("primary")
    if type(hex) == "string" and hex ~= "" then
      return hex
    end
  end
  return "primary"
end

-- Icon node: the resolved icon, or the built-in's fallback glyph for an app
-- without a resolvable icon (taskbar_widget.cpp:1247-1250 "app-window").
local function iconNodeFor(appId)
  local path = iconPathFor(appId)
  if path ~= nil then
    return ui.image({
      ["path"] = path,
      ["width"] = iconSize,
      ["height"] = iconSize,
      ["fit"] = "contain",
    })
  end
  return ui.glyph({ ["name"] = "app-window", ["size"] = iconSize })
end

-- The active-indicator dot. An inactive tile gets opacity 0 instead of
-- visible=false: the flex layout skips invisible children (flex.cpp:508), so
-- a hidden dot would shrink the tile and the strip would jump on every focus
-- change; opacity 0 keeps the layout slot and paints nothing. Step 14:
-- show_active_indicator = false keeps every slot at opacity 0 the same way.
local function dotNode(active, colorToken)
  return ui.box({
    ["fill"] = colorToken,
    ["radius"] = dotSize / 2,
    ["width"] = dotSize,
    ["height"] = dotSize,
    ["opacity"] = showActiveIndicator and (active and 1 or 0) or 0,
  })
end

-- One tile: a row wrapper carries the key and the step 6-8 handlers (the host
-- hover wiring stays as before), an icon column parks the active dot over the
-- icon's bottom rows (step 22), and a merged tile (step 9) adds its count
-- label beside them.
-- Step 21: the tile carries half the strip gap as padding on each side, so
-- adjacent tiles' icons sit item_spacing apart with no container gap.
local function windowTileNode(t, dotColor, vertical)
  local w = t.w
  local full = displayName(w)
  local appId = type(w.app_id) == "string" and w.app_id or ""
  local appLabel = appId ~= "" and appId or "?"
  -- Step 15: show_tooltips = false leaves the row's tooltip prop off, so the
  -- host shows nothing on hover. Usability step 6: the strings are tr() keys,
  -- the dynamic app/title/count/titles ride as substitutions.
  local tooltip = nil
  if showTooltips then
    tooltip = tr("tooltip.window", { app = appLabel, title = full })
    if t.count >= 2 then
      -- Step 9 merged tile: the tooltip reports the count and every window
      -- title; the count itself rides a small label beside the icon, kept
      -- whole (step 9 rule). trp picks the .one/.other plural variant (host:
      -- luau_host.cpp luau_trp; en.json carries both).
      tooltip = trp("tooltip.merged_windows", t.count,
        { app = appLabel, titles = table.concat(t.titles, " | ") })
    end
  end
  local children = {
    ui.column({ ["gap"] = DOT_UNDERLAP_PX - dotSize, ["align"] = "center" }, {
      iconNodeFor(appId),
      -- The tile represents its (for a merged tile, its LEFTMOST) window, so
      -- the dot follows THAT window's active flag. Step 22: the negative
      -- column gap is the dot-over-icon overlap (see DOT_UNDERLAP_PX).
      dotNode(w.active == true, dotColor),
    }),
  }
  if t.count >= 2 then
    children[#children + 1] = ui.label({
      ["text"] = "×" .. tostring(t.count),
      ["fontSize"] = COUNT_FONT_SIZE,
    })
  end
  return ui.row({
    ["key"] = "win:" .. tostring(w.id),
    ["tooltip"] = tooltip,
    ["gap"] = 2,
    ["align"] = "center",
    -- Step 21: half the strip gap per side; the strip container carries no
    -- gap, so adjacent tiles' icons sit item_spacing apart everywhere.
    [vertical and "paddingV" or "paddingH"] = itemSpacing / 2,
    -- Step 8: left-click toggles the window state (restore / focus /
    -- minimize, built-in semantics) - on a merged tile the leftmost
    -- window's; hover feeds the middle-click and scroll targets
    -- (onMiddleClick closes, onScroll cycles the app).
    ["onClick"] = function() activateOrMinimize(w.id) end,
    ["onHover"] = "onTileHover",
  }, children)
end

-- Pinned-not-running tile: same icon column, dimmed (step 6) and click
-- launches (step 6); never active, so its dot slot stays at opacity 0.
-- Step 12 made the whole tile a ui.dragSource; Menu fix 3 split it (a
-- dragSource area is z1 frontmost inside its node and can never carry
-- onHover - reconciler kDragSource whitelist - so a hover glyph inside one
-- is unreachable). That overlap left only the 8px side bands grabbable
-- (drag-band fix, 2026-12-21): glyph LEFT, drag strip RIGHT, no overlap -
-- each owns its half, hover/click stay on the glyph, the whole
-- itemSpacing-wide strip drags, marked with a grip cursor + three dots.
-- Vertical bars keep the old single-dragSource tile.
local function pinTileNode(id, dotColor, vertical)
  -- Step 15: show_tooltips = false drops the hint like every other tooltip.
  -- Usability step 6: tr() key, the pin id rides as a substitution.
  local tooltip = nil
  if showTooltips then
    tooltip = tr("tooltip.pin_not_running", { app = id })
  end
  -- Closure captures this pin's id; handlers belong to this render.
  local launch = function() launchPin(id) end
  -- Follow-up step 6: this column carries the hover key - the menu target
  -- and the menu position (showMenuLayer) read hoveredPinId from it.
  -- onClick also rides here (Menu fix 3): the glyph is the frontmost zone,
  -- so a left press on the icon must launch (inert on the vertical tile,
  -- whose dragSource area covers it).
  local function glyphColumn()
    return ui.column({
      ["key"] = "pinhv:" .. id,
      ["onHover"] = "onTileHover",
      ["onClick"] = launch,
      ["gap"] = DOT_UNDERLAP_PX - dotSize,
      ["align"] = "center",
    }, {
      iconNodeFor(id),
      dotNode(false, dotColor),
    })
  end
  if vertical then
    return ui.dragSource({
      ["key"] = "pin:" .. id,
      ["dragType"] = DRAG_TYPE,
      ["payload"] = id,
      ["opacity"] = pinOpacity,
      ["tooltip"] = tooltip,
      ["gap"] = 0,
      ["align"] = "center",
      ["paddingV"] = itemSpacing / 2,
      ["grabCursor"] = false,
      ["liftFromLayout"] = true,
      ["onClick"] = launch,
    }, { glyphColumn() })
  end
  local tileW = iconSize + itemSpacing
  local tileH = TAIL_TILE_H
  local stripW = itemSpacing
  local function gripDot()
    return ui.box({
      ["fill"] = dotColor,
      ["radius"] = 1.5,
      ["width"] = 3,
      ["height"] = 3,
      ["opacity"] = 0.55,
    })
  end
  return ui.row({
    ["key"] = "pin:" .. id,
    ["width"] = tileW,
    ["height"] = tileH,
    ["align"] = "center",
    ["opacity"] = pinOpacity,
    ["tooltip"] = tooltip,
  }, {
    glyphColumn(),
    ui.dragSource({
      ["key"] = "pinrail:" .. id,
      ["width"] = stripW,
      ["height"] = tileH,
      ["dragType"] = DRAG_TYPE,
      ["payload"] = id,
      ["liftFromLayout"] = true,
      ["previewAncestor"] = 1, -- the ghost is the whole tile (root), not the strip
      ["align"] = "center",
      ["justify"] = "center",
      ["grabCursor"] = true, -- grab hand over the strip = the drag affordance
      ["onClick"] = launch,
    }, {
      ui.column({ ["gap"] = 2, ["align"] = "center" }, { gripDot(), gripDot(), gripDot() }),
    }),
  })
end

-- Step 12/21: one insertion slot. Zero-width (step 21: a slot in the flow
-- must add nothing to the tile-to-tile distance or the gaps stop being
-- uniform); it stays tile-tall so its hitSlop band covers the boundary, and
-- hitSlop (drag-only, never normal clicks) preserves the drag hit radius.
-- expandOnDrag is kept for the recipe shape but is inert at width 0 (a
-- collapsed-zero zone expands along its other axis, drop_zone.cpp
-- expandsAlongWidth). value rides to onPinDrop; the key stays index-unique
-- even if the pin list ever holds a duplicate id.
local function dropZoneNode(index, value, vertical)
  local w, h = DROP_ZONE_W, TAIL_TILE_H
  if vertical then
    w, h = TAIL_TILE_H, DROP_ZONE_W
  end
  return ui.dropZone({
    ["key"] = "dz:" .. tostring(index) .. ":" .. value,
    ["accepts"] = { DRAG_TYPE },
    ["value"] = value,
    ["onDrop"] = "onPinDrop",
    ["direction"] = vertical and "column" or "row",
    ["width"] = w,
    ["height"] = h,
    ["expandOnDrag"] = true,
    ["hitSlop"] = DROP_HIT_SLOP,
  })
end

-- Step 7b: transparent tail filler - see RING_FILL_PX. Tile-tall like the
-- drop slots so its band covers the ring at glyph height.
local function ringFillNode(vertical)
  local w, h = RING_FILL_PX, TAIL_TILE_H
  if vertical then
    w, h = TAIL_TILE_H, RING_FILL_PX
  end
  return ui.box({
    ["key"] = "ringfill",
    ["width"] = w,
    ["height"] = h,
  })
end

-- Step 26: one hairline marking the window->pin boundary, drawn only when BOTH
-- groups exist (layoutStrip inserts the sep item under the same condition, so
-- a kept sep always has its boundary on both sides). It costs itemSpacing -
-- the gap the two groups already left - with the fill the active-dot color at
-- low opacity, so it reads as a mark, not a tile.
-- Step 3b: the 1px line is NOT centred in the span. The boundary gap is
-- uneven - the last win tile pads spacing/2 on its right, the pin glyph is
-- flush-left - so a centred line read 18/8 live (step 3); the offset a from
-- the leading edge balances both sides (win pad + a == span - 1 - a). Start
-- alignment on the strip axis + that axis' padding parks the box there: host
-- Flex keeps the fixed width and starts the child cursor at the pad edge
-- (kFlex whitelist has no margin props). Vertical swaps axes like the tiles.
local function separatorNode(dotColor, vertical)
  local w, h = itemSpacing, TAIL_TILE_H
  if vertical then
    w, h = TAIL_TILE_H, itemSpacing
  end
  local lineW, lineH = 1, TAIL_TILE_H
  if vertical then
    lineW, lineH = TAIL_TILE_H, 1
  end
  local a = math.max(0, (itemSpacing - 1 - itemSpacing / 2) / 2)
  return ui.row({
    ["key"] = "sep",
    ["width"] = w,
    ["height"] = h,
    ["align"] = vertical and "start" or "center",
    ["justify"] = vertical and "center" or "start",
    [vertical and "paddingV" or "paddingH"] = a,
  }, {
    ui.box({
      ["width"] = lineW,
      ["height"] = lineH,
      ["radius"] = 0.5,
      ["fill"] = dotColor,
      ["opacity"] = 0.35,
    }),
  })
end

-- Step 14/21: the gap between strip tiles is the item_spacing setting (top of
-- file), not a constant; step 21 carries it as half-gap padding on each tile
-- (the strip container itself has no gap), so the zero-width drop slots keep
-- every adjacent gap exactly item_spacing.

-- Step 11 (reworked 2026-12-21, "Remove both knobs"): strip width budget,
-- fully automatic. The bar gives a plugin widget NO lane-width readout
-- (barWidget exposes only isVertical/outputName/render), so the budget is
-- DERIVED from the live bar config via getSetting - every path read here is
-- watched, so a bar-layout edit fires onConfigChanged -> render -> new
-- budget. The geometry mirrors bar.cpp layoutBarSections (:1141-1233):
-- contentMainSpan = bar area minus padding; with a center lane the start
-- slot gets (span - centerNatural)/2; with NO center lane the end lane is
-- prioritized and the start takes the rest (:1245-1250). No API gives widget
-- widths (verified in the 5.8.0 source), so each entry costs a generous
-- UPPER-BOUND estimate: over-estimating shrinks the budget (safe),
-- under-estimating clips (unsafe). Spacers read their real length; capsule
-- groups expand members + padding + border; enabled=false costs nothing.
-- The own widget is found by its type string (hardcoded - the host exposes
-- no self flag). Units stay LOGICAL px: outputs().width and config lengths
-- are logical (plugin_api 54 has no pixelWidth/scaleFactor). Fallback
-- without a host: 0.33 x axis length - bias narrow, dead space beats a
-- clipped pill.
local OWN_WIDGET_TYPE = "local/scrolling-taskbar:taskbar"
local LANE_SAFETY_PX = 32 -- slack so a bound over-estimate never clips the last tile
local FALLBACK_LANE_RATIO = 0.33
local DEFAULT_MARGIN_ENDS_PX = 100 -- BarConfig marginEnds default (config_types.h:208)
local DEFAULT_PADDING_PX = 14 -- BarConfig padding default
local DEFAULT_WIDGET_SPACING_PX = 6 -- BarConfig widgetSpacing default
local UNKNOWN_WIDGET_PX = 200 -- upper bound for a type not listed (plugins, unknowns)
-- Main-axis widths per widget type (logical px), measured from the
-- 2026-12-21 grim shot (step 4b), NOT generous upper bounds: the old bounds
-- missed the real lane by ~10 tiles of dead space. Over-estimate still only
-- shrinks the budget (dead space beats a clipped pill); end-lane entries do
-- not feed the budget. Plugin types carry their namespaced type string.
local WIDGET_MAIN_WIDTH_PX = {
  clock = 44, date = 80, media = 240, tray = 320,
  notifications = 56, clipboard = 56, network = 56, bluetooth = 56,
  volume = 64, brightness = 56, battery = 72, ["control-center"] = 56,
  session = 56, launcher = 56, wallpaper = 56, workspaces = 200,
  ["dotnetrob/cat:cat"] = 18,
  -- printers plugin renders nothing while no printer is connected (measured
  -- 0 in the shot); a real capsule (~40px) then costs at most LANE_SAFETY_PX.
  ["andrewdems/printers:printer"] = 0,
}

-- Per-load read cache: the host records every getSetting path for the whole
-- load (script_runtime.cpp :969-978), so ONE read per path keeps onConfigChanged
-- firing on edits; re-reading every render only spammed the host log with
-- "matched no config key" warnings for absent built-in keys. onConfigChanged
-- clears the cache so the next render re-reads.
local settingCache = {}
local settingCacheNil = {}

local function readSetting(path)
  if type(noctalia) ~= "table" or type(noctalia.getSetting) ~= "function" then
    return nil
  end
  local hit = settingCache[path]
  if hit ~= nil then
    if hit == settingCacheNil then
      return nil
    end
    return hit
  end
  local ok, v = pcall(noctalia.getSetting, path)
  local value
  if ok then
    value = v -- NOT "ok and v or nil": that would turn a false setting into nil
  end
  settingCache[path] = value == nil and settingCacheNil or value
  return value
end

-- LengthSpec spelling (config_types.h formatLength): bare number = px,
-- trailing-% string = percent of the axis; anything else = nil.
local function settingLengthPx(value, axisLen)
  if type(value) == "number" then
    return value
  end
  if type(value) == "string" then
    local pct = value:match("^(%d%.?%d*)%%$")
    if pct then
      return axisLen * tonumber(pct) / 100
    end
  end
  return nil
end

-- A bar entry's widget type: plugin entries carry widget.<name>.type;
-- built-ins are named by their type (no type key in settings.toml).
local function widgetTypeOf(name)
  local t = readSetting("widget." .. name .. ".type")
  if type(t) == "string" and t ~= "" then
    return t
  end
  return name
end

-- Estimated main width of one lane entry; nil = not visible (enabled=false).
local function laneEntryWidth(entry, barBase, axisLen, spacing)
  if type(entry) ~= "string" or entry == "" then
    return nil
  end
  local gid = entry:match("^group:(.+)$")
  if gid then
    local groups = readSetting(barBase .. ".capsule_group")
    if type(groups) == "table" then
      for _, g in ipairs(groups) do
        if type(g) == "table" and g.id == gid then
          if g.enabled == false then
            return nil
          end
          local total, n = 0, 0
          if type(g.members) == "table" then
            for _, m in ipairs(g.members) do
              local w = laneEntryWidth(m, barBase, axisLen, spacing)
              if w then
                total = total + w
                n = n + 1
              end
            end
          end
          local pad = type(g.padding) == "number" and g.padding or 0
          local borderW = type(g.border_width) == "number" and g.border_width or 0
          -- member gaps + capsule padding/border on both main ends
          return total + math.max(0, n - 1) * spacing + 2 * (pad + borderW)
        end
      end
    end
    return UNKNOWN_WIDGET_PX -- group id not in config: bound it
  end
  if readSetting("widget." .. entry .. ".enabled") == false then
    return nil
  end
  local t = widgetTypeOf(entry)
  if t == "spacer" then
    local len = settingLengthPx(readSetting("widget." .. entry .. ".length"), axisLen)
    return len or 0
  end
  return WIDGET_MAIN_WIDTH_PX[t] or UNKNOWN_WIDGET_PX
end

local COUNT_LABEL_GAP_PX = 2 -- windowTileNode row gap before a count label
local PX_PER_GLYPH = 6 -- count-label width estimate at COUNT_FONT_SIZE
-- Overflow strategy: keep tiles full-size and HIDE the ones past the budget,
-- from the tail back (dimmed pinned-not-running first) - except the active
-- window's tile: when the prefix would hide it, the window start slides
-- forward so it is drawn (keep-active-visible; tiles never reorder). No
-- continuous bar-overflow scrolling - still ruled out by design decision.

local function stripBudgetPx()
  -- Bar section: [bar] order lists the bar names; the FIRST bar is this
  -- widget's bar (every bar instance renders on every output, bar.cpp
  -- syncInstances :2475-2491).
  local barName = "default"
  local order = readSetting("bar.order")
  if type(order) == "table" and type(order[1]) == "string" and order[1] ~= "" then
    barName = order[1]
  end
  local barBase = "bar." .. barName
  local isVertical = false
  local pos = readSetting(barBase .. ".position")
  if pos == "left" or pos == "right" then
    isVertical = true
  end
  -- Axis length of this instance's output (own output -> focused -> first
  -- with a numeric length on the bar axis).
  local axisLen = nil
  if type(noctalia) == "table" and type(noctalia.outputs) == "function" then
    local ok, outs = pcall(noctalia.outputs)
    if ok and type(outs) == "table" then
      local wanted = nil
      if type(barWidget) == "table" and type(barWidget.outputName) == "function" then
        wanted = barWidget.outputName()
      end
      local matched, focusedOut, first = nil, nil, nil
      for _, o in ipairs(outs) do
        if type(o) == "table" then
          local w = isVertical and o.height or o.width
          if type(w) == "number" then
            if first == nil then
              first = o
            end
            if o.focused == true and focusedOut == nil then
              focusedOut = o
            end
            if wanted ~= nil and o.name == wanted then
              matched = o
            end
          end
        end
      end
      local chosen = matched or focusedOut or first
      if chosen ~= nil then
        axisLen = isVertical and chosen.height or chosen.width
        if type(axisLen) ~= "number" then
          axisLen = isVertical and chosen.width or chosen.height
        end
      end
    end
  end
  if type(axisLen) ~= "number" or axisLen <= 0 then
    return 0 -- no geometry to derive from
  end
  if type(noctalia) ~= "table" or type(noctalia.getSetting) ~= "function" then
    return math.max(0, math.floor(axisLen * FALLBACK_LANE_RATIO))
  end
  local marginEnds = settingLengthPx(readSetting(barBase .. ".margin_ends"), axisLen)
    or DEFAULT_MARGIN_ENDS_PX
  local padding = readSetting(barBase .. ".padding")
  if type(padding) ~= "number" then
    padding = DEFAULT_PADDING_PX
  end
  local spacing = readSetting(barBase .. ".widget_spacing")
  if type(spacing) ~= "number" then
    spacing = DEFAULT_WIDGET_SPACING_PX
  end
  -- margin_ends insets the bar surface from each screen end (computeBarSurfaceSpec
  -- :626-627); padding then insets the content - unless the bar touches the
  -- screen edge (screenEdgeClick, bar.cpp:1139), which moves padding INSIDE the
  -- sections: the span keeps it and the start section eats it on the left.
  local barArea = math.max(0, axisLen - 2 * marginEnds)
  local screenEdgeClick = marginEnds <= 0 and padding > 0
  local span = screenEdgeClick and barArea or math.max(0, barArea - 2 * padding)

  -- Sum one lane's natural width (entry widths + inter-widget spacing).
  local function laneNatural(entries)
    local total, n = 0, 0
    if type(entries) == "table" then
      for _, e in ipairs(entries) do
        local w = laneEntryWidth(e, barBase, axisLen, spacing)
        if w then
          total = total + w
          n = n + 1
        end
      end
    end
    return total + math.max(0, n - 1) * spacing, n
  end

  -- Start lane: everything in the start list EXCEPT our own widget.
  local startEntries = readSetting(barBase .. ".start")
  local othersWidth, othersCount, ownCount = 0, 0, 0
  if type(startEntries) == "table" then
    for _, e in ipairs(startEntries) do
      local w = laneEntryWidth(e, barBase, axisLen, spacing)
      if w then
        if type(e) == "string" and widgetTypeOf(e) == OWN_WIDGET_TYPE then
          ownCount = ownCount + 1
        else
          othersWidth = othersWidth + w
          othersCount = othersCount + 1
        end
      end
    end
  end

  local centerNatural, centerCount = laneNatural(readSetting(barBase .. ".center"))
  local startLane
  if centerCount > 0 then
    -- start slot = half of what the center lane does not take (:1229-1233);
    -- floor biases narrow.
    startLane = math.max(0, math.floor((span - math.min(span, centerNatural)) / 2))
  else
    startLane = math.max(0, span - laneNatural(readSetting(barBase .. ".end")))
  end

  -- widget_spacing between the visible start widgets (own included -
  -- generous), the start-section edge padding when it lives inside the
  -- section, and the safety margin.
  local gaps = (othersCount + ownCount) * spacing
  local edgePad = screenEdgeClick and padding or 0
  return math.max(0, math.floor(startLane - othersWidth - gaps - LANE_SAFETY_PX - edgePad))
end

-- Tile widths for the budget math. Plugins cannot measure text, so the count
-- label ("×N") is estimated: "×" + digits at ~PX_PER_GLYPH each, plus slack.
local function countLabelWidth(count)
  local digits = tostring(count):len()
  return 2 + PX_PER_GLYPH * (1 + digits)
end

local function windowTileWidth(t)
  -- Step 21: the tile box = icon + its gap padding (itemSpacing total).
  local w = iconSize + itemSpacing
  if t.count >= 2 then
    w = w + COUNT_LABEL_GAP_PX + countLabelWidth(t.count)
  end
  return w
end

-- Pure width-budget layout (no host globals, replica-testable): keep tiles
-- front-to-back while they fit; the first tile that does not fit and everything
-- after it is hidden, so the laid-out strip never runs past the budget (and so
-- never past the bar edge) - EXCEPT the active window's tile, which must stay
-- visible: when the plain prefix would hide it, the window start slides
-- forward until the active tile is drawn (drawn order is kept, tiles are never
-- reordered). Step 21: each tile's width ALREADY carries the itemSpacing
-- padding and the strip container adds no gap, so used = sum(widths) with no
-- inter-item extra. The dimmed tail tiles are part of the list, so they count
-- against the budget and are the first to hide. Step 12/21: every tail tile
-- brings its zero-width insertion slot as one atomic item, plus one trailing
-- end slot; a hidden tile hides its slot with it.
local function layoutStrip(budget, tiles, notRunning)
  local items = {}
  for _, t in ipairs(tiles) do
    items[#items + 1] = { kind = "win", ref = t, width = windowTileWidth(t) }
  end
  -- Step 26: the separator only exists when BOTH groups are present, and it
  -- costs itemSpacing like any gap item - the budget must count it or the
  -- strip would run itemSpacing px past the edge.
  if #tiles > 0 and #notRunning > 0 then
    items[#items + 1] = { kind = "sep", ref = nil, width = itemSpacing }
  end
  for _, id in ipairs(notRunning) do
    items[#items + 1] = {
      kind = "pin",
      ref = id,
      width = DROP_ZONE_W + iconSize + itemSpacing,
    }
  end
  if #notRunning > 0 then
    items[#items + 1] = { kind = "endzone", ref = nil, width = DROP_ZONE_W }
  end
  -- Pack items front-to-back, hiding the first `winSkip` window tiles (the
  -- keep-active slide); every other item breaks at the first one past the
  -- budget, exactly as before.
  local function packFrom(winSkip)
    local kept, used, winsSeen = {}, 0, 0
    for _, it in ipairs(items) do
      local hidden = false
      if it.kind == "win" then
        winsSeen = winsSeen + 1
        hidden = winsSeen <= winSkip
      end
      if not hidden then
        if used + it.width > budget then
          break
        end
        used = used + it.width
        kept[#kept + 1] = it
      end
    end
    return kept, used
  end
  local function hasActiveTile(list)
    for _, it in ipairs(list) do
      if it.kind == "win" then
        local w = it.ref and it.ref.w
        if type(w) == "table" and w.active == true then
          return true
        end
      end
    end
    return false
  end
  -- Keep-active-visible: locate the active tile (first one in drawn order),
  -- then slide the window start forward one tile at a time until it is drawn.
  -- The loop is bounded by the active tile's position among the window tiles
  -- (skipping past it hides it for good), and an active tile wider than the
  -- budget can never be drawn - the plain prefix (draw what fits) stands.
  local activeWin = 0
  do
    local winsSeen = 0
    for _, it in ipairs(items) do
      if it.kind == "win" then
        winsSeen = winsSeen + 1
        local w = it.ref and it.ref.w
        if activeWin == 0 and type(w) == "table" and w.active == true then
          activeWin = winsSeen
        end
      end
    end
  end
  local kept, used = packFrom(0)
  if activeWin > 0 and not hasActiveTile(kept) then
    for skip = 1, activeWin do
      local slid, slidUsed = packFrom(skip)
      if hasActiveTile(slid) then
        kept, used = slid, slidUsed
        break
      end
    end
  end
  -- Step 26: sep is not a tile - shown/hidden count tiles only, like endzone.
  local shown, totalTiles = 0, 0
  for _, it in ipairs(items) do
    if it.kind ~= "endzone" and it.kind ~= "sep" then
      totalTiles = totalTiles + 1
    end
  end
  for _, it in ipairs(kept) do
    if it.kind ~= "endzone" and it.kind ~= "sep" then
      shown = shown + 1
    end
  end
  return { kept = kept, used = used, shown = shown, hidden = totalTiles - shown, budget = budget }
end

render = function()
  -- Declarative bar UI only; a host without it (or a bare `luau` run) keeps
  -- the widget empty instead of half-drawing an imperative line.
  if type(ui) ~= "table" or type(barWidget) ~= "table" or type(barWidget.render) ~= "function" then
    return
  end
  local container, vertical = ui.row, false
  if type(barWidget.isVertical) == "function" and barWidget.isVertical() then
    container, vertical = ui.column, true
  end
  local children
  if debugText ~= nil then
    -- Transient ping-hook line; consumed here, the next update() restores
    -- the real strip (same semantics as the old setText overwrite).
    children = { ui.label({ ["text"] = debugText }) }
    debugText = nil
  elseif status == "ready" then
    local notRunning = pinsNotRunning()
    local tiles = displayTiles()
    if #tiles + #notRunning == 0 then
      children = { ui.label({ ["text"] = tr("status.no_open_windows") }) }
    else
      local dotColor = dotColorToken()
      -- Step 11: width budget - lay the tiles out front-to-back and hide the
      -- tail that does not fit, so the strip never runs past the bar edge.
      -- Step 12: each kept tail tile carries its insertion slot before it,
      -- and the strip ends with the "end" slot.
      local layout = layoutStrip(stripBudgetPx(), tiles, notRunning)
      children = {}
      for _, it in ipairs(layout.kept) do
        if it.kind == "win" then
          children[#children + 1] = windowTileNode(it.ref, dotColor, vertical)
        elseif it.kind == "sep" then
          -- Step 26: layoutStrip only inserts sep when both groups exist, so a
          -- kept sep always has its boundary on both sides - emit as kept.
          children[#children + 1] = separatorNode(dotColor, vertical)
        elseif it.kind == "pin" then
          children[#children + 1] = dropZoneNode(#children + 1, "before|" .. it.ref, vertical)
          children[#children + 1] = pinTileNode(it.ref, dotColor, vertical)
        else -- endzone
          children[#children + 1] = dropZoneNode(#children + 1, "end", vertical)
        end
      end
      -- Step 7b: the ring filler trails the strip so the capsule ring right
      -- of the last tile hits the widget area (see RING_FILL_PX).
      if #children > 0 then
        children[#children + 1] = ringFillNode(vertical)
      end
    end
  elseif status == "failed" then
    -- Usability step 5: transient launch/action failure label set by
    -- showFailure(); already translated there (dynamic subst at failure time).
    children = { ui.label({ ["text"] = statusMessage }) }
  elseif status == "error" then
    children = { ui.row({ ["tooltip"] = errorMessage },
      { ui.label({ ["text"] = tr("status.compositor_error") }) }) }
  elseif status == "unsupported" then
    children = { ui.label({ ["text"] = tr("status.no_compositor_stream") }) }
  else
    children = { ui.label({ ["text"] = tr("status.waiting") }) }
  end
  -- Step 21: the strip carries NO gap; every tile holds half the item_spacing
  -- as padding on each facing side, so adjacent icons sit item_spacing apart
  -- uniformly (windows, pins alike) and the zero-width drop slots add nothing
  -- to the distance. Step 26: the running->pin boundary is the exception - a
  -- sep item of width itemSpacing carries the hairline there (separatorNode).
  barWidget.render(container({ ["gap"] = 0, ["align"] = "center" }, children))
end

local function onCompositorEvent(event, data)
  if event == "windows" then
    -- Full snapshot: replace, never merge (docs: payloads are not deltas).
    if type(data) ~= "table" then
      return
    end
    local fresh = {}
    for _, w in ipairs(data) do
      if type(w) == "table" and type(w.id) == "string" then
        fresh[#fresh + 1] = w
      end
    end
    -- Step 15: auto_sort = false keeps the order the compositor reports
    -- (Umbriel enumerates in focus-recency order), like the built-in strip.
    if autoSort then
      windows = sortForLayout(fresh)
    else
      windows = fresh
    end
    -- Step 19: keep the last good snapshot in the process-lifetime state store
    -- so a rebuilt runtime (bar reload from any cause - settings change,
    -- plugin toggle; pin drops no longer rebuild since step 19 retry) can
    -- seed its first frame; a reset/error must NOT overwrite it (the stale
    -- list is better than none until a fresh snapshot lands).
    if type(noctalia) == "table" and type(noctalia.state) == "table"
        and type(noctalia.state.set) == "function" then
      noctalia.state.set("lastWindows", windows)
    end
    status = "ready"
    render()
  elseif event == "reset" then
    -- Connection dropped or queue overrun: a fresh snapshot follows the
    -- automatic resubscribe; until then the old state is stale.
    windows = {}
    status = "loading"
    render()
  elseif event == "error" then
    status = "error"
    errorMessage = type(data) == "string" and data or "unknown error"
    if type(noctalia) == "table" and type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: compositor error: " .. errorMessage)
    end
    render()
  end
end

-- Step 19: seed the last snapshot from the process-lifetime state store. A
-- bar reload (settings change, plugin toggle - a pin drop no longer
-- rebuilds, step 19 retry) hands this entry a fresh runtime, and the
-- compositor snapshot only arrives ~10ms later (the initial snapshot follows
-- the socket handshake), so without a seed the bar commits one frame with an
-- empty strip. noctalia.state values survive a runtime rebuild (teardown
-- drops watchers, never values) but NOT a Noctalia restart (in-memory only,
-- runtime-api.mdx) - that is what the pin-order file is for; the window
-- list itself re-arrives with the next snapshot either way.
local function seedWindowsFromState()
  if type(noctalia) ~= "table" or type(noctalia.state) ~= "table"
      or type(noctalia.state.get) ~= "function" then
    return
  end
  local seeded = noctalia.state.get("lastWindows")
  if type(seeded) ~= "table" then
    return
  end
  local fresh = {}
  for _, w in ipairs(seeded) do
    if type(w) == "table" and type(w.id) == "string" then
      fresh[#fresh + 1] = w
    end
  end
  if #fresh == 0 then
    return
  end
  windows = fresh
  status = "ready"
  if type(noctalia.log) == "function" then
    noctalia.log("scrolling-taskbar: seeded " .. #fresh .. " windows from state")
  end
end

-- Top-level init, guarded so a plain `luau` run (no sandbox globals) loads.
refreshAppearance()
loadPinOrder()
seedWindowsFromState()
if type(noctalia) == "table" and type(noctalia.compositor) == "table"
    and type(noctalia.compositor.subscribe) == "function" then
  subscriptionId = noctalia.compositor.subscribe({ events = { "windows" } }, onCompositorEvent)
  if subscriptionId == nil then
    -- Not an Umbriel/niri/Hyprland session (or the host refused us).
    status = "unsupported"
  end
else
  status = "unsupported"
end
-- Draw the first frame now (seeded strip, or the waiting label) instead of
-- leaving the widget area empty until the snapshot or the 250ms update tick.
render()

function update()
  render()
end

function onMiddleClick()
  -- Step 7: closes the window tile under the pointer. The manifest's
  -- [widget.actions] middle = "none" frees the button from the built-in
  -- "open settings" binding so this fires; with no window tile hovered
  -- (gaps, dimmed pins) there is nothing to close.
  -- Usability step 3: middle_click_close = false disables the close -
  -- a silent no-op, like the other disabled behaviors.
  if not middleClickClose then
    return
  end
  if hoveredWindowId ~= nil then
    windowAction("window-close", hoveredWindowId)
  end
end

function onRightClick()
  -- Step 23: shows the menu layer (plugin.toml [[layer]] "menu").
  -- Widget-level on purpose: containers carry no onRightClick prop (the
  -- reconciler's kFlex whitelist has onClick/onHover only) and the widget
  -- sink drops pointer coords anyway (step 13), so ANY widget right-click
  -- (tile, end tile or gap) shows it. Follow-up step 5: the menu's x is no
  -- longer fixed - showMenuLayer configures the layer margin to the hovered
  -- tile's in-strip offset before show (the script never sees pointer coords;
  -- the strip layout math gives the same answer).
  -- Step 24: the entries are wired in menu.luau; the per-window target is
  -- published through the state channel inside showMenuLayer (hoveredWindowId,
  -- the same hover pattern onMiddleClick uses). Follow-up step 6: a hovered
  -- pinned-not-open end tile publishes its pin id too. Guarded so a plain
  -- `luau` run (no sandbox globals) loads.
  showMenuLayer("onRightClick")
end

-- Step 24: the window the menu acts on, as a plain table for the state
-- channel (JSON-encodable values only). The target is the window tile under
-- the pointer when the menu opened; a right-click on a gap (or a stale
-- hover) yields an empty table - the menu then shows its "no window" entry
-- instead of dead entries. appWindowIds carries the target's app peers so
-- the menu's Close All needs no second query; an id can go stale between
-- show and pick (Umbriel rejects it, the callback logs). Follow-up step 6:
-- a pinned-not-open end tile under the pointer publishes { pin = <id> } -
-- no window rows exist there, the menu offers the pin toggle only.
local function menuTargetSnapshot()
  if hoveredWindowId == nil and hoveredPinId ~= nil then
    -- End tiles exist only for members of pinnedIds (pinsNotRunning), so the
    -- entry reads Unpin; togglePin still checks the live config list.
    local id = hoveredPinId
    return { pin = id, appId = id, title = id, pinned = true }
  end
  if hoveredWindowId == nil then
    return {}
  end
  local w = windowById(hoveredWindowId)
  if w == nil then
    return {}
  end
  local appId = type(w.app_id) == "string" and w.app_id or ""
  local app = appId ~= "" and normalizeAppId(appId) or nil
  local ids = {}
  local pinned = false
  if app ~= nil then
    for _, v in ipairs(windows) do
      if type(v.app_id) == "string" and normalizeAppId(v.app_id) == app then
        ids[#ids + 1] = v.id
      end
    end
    for _, id in ipairs(pinnedIds) do
      if normalizeAppId(id) == app then
        pinned = true
        break
      end
    end
  end
  return {
    id = w.id,
    appId = appId,
    title = displayName(w),
    minimized = w.minimized == true,
    minimizable = w.minimizable == true,
    pinned = pinned,
    appWindowIds = ids,
  }
end

-- Follow-up step 5: menu placement under the clicked tile. The widget cannot
-- read its own screen x (entries.mdx barWidget: isVertical/outputName/render
-- only) and pointer coords never reach the script, but the strip layout is
-- the plugin's OWN math: the hovered tile's in-strip offset is exact. The
-- base is the strip's own left edge: the dbg-56 crop puts tile0's box at
-- x=17 (step 7a's 8 = margin_ends landed the menu 9px left of every tile).
-- Set with noctalia.layer.configure BEFORE show: the layer surface is
-- created AT the config margins and the script runs only after
-- (plugin_layer.cpp initialize -> startScript), so configuring first births
-- the surface at its final spot - no jump frame.
-- Step 7b: the top is the crop-measured capsule bottom - the taskbar capsule
-- spans y8-32 (2px borders at 8-9 and 31-32, 21px interior), so the first
-- row below it is 33. Step 7a's 40/43 read the y41-42 border, which belongs
-- to the second bar below, not to this capsule.
local MENU_BASE_LEFT = 17  -- = the strip's left edge (tile0 box) at default margins
local MENU_TOP = 33        -- capsule bottom border ends at y32; menu born at y33
local MENU_MIN_WIDTH = 200 -- the menu's minWidth; keep the popup on-screen

local function focusedOutputWidth()
  if type(noctalia) ~= "table" or type(noctalia.outputs) ~= "function" then
    return nil
  end
  local ok, outs = pcall(noctalia.outputs)
  if not ok or type(outs) ~= "table" then
    return nil
  end
  -- Prefer this instance's own output (the menu layer shows on "focused",
  -- same pairing as the strip budget's), else the first with a numeric width.
  local wanted = nil
  if type(barWidget) == "table" and type(barWidget.outputName) == "function" then
    wanted = barWidget.outputName()
  end
  local matched, first = nil, nil
  for _, o in ipairs(outs) do
    if type(o) == "table" and type(o.width) == "number" then
      if first == nil then first = o end
      if wanted ~= nil and o.name == wanted then matched = o end
    end
  end
  local chosen = matched or first
  if chosen == nil then
    return nil
  end
  return chosen.width
end

-- The in-strip x offset of the tile under the pointer (window tile by id,
-- pinned-not-open end tile by pin id); nil when neither is hovered or the
-- tile hides behind the width budget. Tile widths are whole numbers by
-- construction (iconSize + itemSpacing + count-label estimates), and
-- noctalia.layer.configure rejects fractional margins - hence the floor.
local function hoveredTileOffset()
  local matcher = nil
  if hoveredWindowId ~= nil then
    matcher = function(it)
      return it.kind == "win" and type(it.ref.w) == "table" and it.ref.w.id == hoveredWindowId
    end
  elseif hoveredPinId ~= nil then
    matcher = function(it)
      return it.kind == "pin" and it.ref == hoveredPinId
    end
  end
  if matcher == nil then
    return nil
  end
  local layout = layoutStrip(stripBudgetPx(), displayTiles(), pinsNotRunning())
  local x = 0
  for _, it in ipairs(layout.kept) do
    if matcher(it) then
      return x
    end
    x = x + it.width
  end
  return nil
end

local function menuLeftMargin()
  local offset = hoveredTileOffset()
  if offset == nil then
    return MENU_BASE_LEFT
  end
  local left = MENU_BASE_LEFT + math.floor(offset)
  local outW = focusedOutputWidth()
  if type(outW) == "number" and outW > MENU_MIN_WIDTH + MENU_BASE_LEFT then
    left = math.min(left, math.floor(outW) - MENU_MIN_WIDTH - MENU_BASE_LEFT)
  end
  return math.max(MENU_BASE_LEFT, left)
end

-- Step 23 diagnostic + test path: log that the show was requested (the
-- journal is the only readout) and drive the same guarded call. The ping
-- hook ("ping menu") exercises layer.show without a pointer gesture.
-- Step 24: the menu target rides the plugin state channel. Step 25: the
-- "dismiss" catcher layer goes up together with the menu (layer "top" =
-- under the menu's "overlay", top margin clears the bar strip) and comes
-- down with it - every hide path hides both ids. Toggle-close fix
-- (2026-12-23): the re-right-click decision lives HERE behind the
-- "menuOpen" flag - the old publish->menu.luau-watcher toggle raced the
-- host's no-op layer.show (the store's async mailbox let the hide land
-- AFTER the next show; PLAN-notes.md Problems). Follow-up step 5: the
-- menu layer's left margin follows the hovered tile (configure before
-- show; the margin patch replaces all four sides, so top is re-stated).
function showMenuLayer(source)
  if type(noctalia) ~= "table" then
    return
  end
  -- Toggle-close: the flag decides on THIS thread, so the close and both
  -- hides ride the widget's own ordered side-effect queue - no cross-thread
  -- mailbox between the decision and the hide.
  if type(noctalia.state) == "table" and type(noctalia.state.get) == "function" then
    local open = noctalia.state.get("menuOpen")
    if open == true then
      if type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: menu toggle-close via " .. tostring(source))
      end
      if type(noctalia.state.set) == "function" then
        noctalia.state.set("menuOpen", false)
      end
      if type(noctalia.layer) == "table" and type(noctalia.layer.hide) == "function" then
        noctalia.layer.hide("menu")
        noctalia.layer.hide("dismiss")
      end
      return
    end
  end
  if type(noctalia.state) == "table" and type(noctalia.state.set) == "function" then
    noctalia.state.set("menuTarget", menuTargetSnapshot())
  end
  if type(noctalia.layer) == "table" and type(noctalia.layer.show) == "function" then
    local left = menuLeftMargin()
    if type(noctalia.layer.configure) == "function" then
      noctalia.layer.configure("menu", { margins = { top = MENU_TOP, left = left } })
    end
    if type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: menu show via " .. tostring(source)
        .. " left=" .. tostring(left))
    end
    noctalia.layer.show("dismiss")
    noctalia.layer.show("menu")
    -- Set only AFTER the shows: the menu runtime reads the target on birth,
    -- and a pre-show flag would let a hide-path race mark a closed menu open.
    if type(noctalia.state) == "table" and type(noctalia.state.set) == "function" then
      noctalia.state.set("menuOpen", true)
    end
  end
end

-- Step 8: a wheel scroll over a window tile cycles that tile's app windows
-- in display order, wrapping around, and focuses (or restores) the target -
-- never minimizes, like the built-in cycleAdjacent. The built-in taskbar's
-- own scroll steps tasks around the ACTIVE task instead (widget_gesture_defaults
-- .cpp kTaskbar "taskbar-cycle"); the per-entry decision is recorded in
-- PLAN-notes.md. One gesture moves once: startsGesture gates the burst
-- (entries.mdx "Reacting to scroll" list-stepping example); a single-window
-- app focuses/restores its own window.
function onScroll(axis, steps, startsGesture)
  -- Step 15: scroll_cycle = false disables the cycling entirely.
  if not scrollCycle then
    return
  end
  if axis ~= "vertical" or not startsGesture then
    return
  end
  if hoveredWindowId == nil then
    return -- pointer over a gap or a dimmed pin
  end
  local hovered = windowById(hoveredWindowId)
  if hovered == nil then
    return -- stale hover: the window closed since the last snapshot
  end
  local peers = {}
  local appId = type(hovered.app_id) == "string" and hovered.app_id or ""
  if appId == "" then
    peers = { hoveredWindowId }
  else
    -- Usability pass step 2: peers ride the DRAWN strip order - the order
    -- displayTiles() produces (layoutStrip only slides the window start, so
    -- the relative order stands) - not the raw windows list. A merged tile
    -- stands for its whole app, so it contributes every member window in
    -- the list order (the order the tile's own titles ride), keeping the
    -- step-8 peer set.
    local app = normalizeAppId(appId)
    for _, tile in ipairs(displayTiles()) do
      local tw = tile.w
      if type(tw) == "table" and type(tw.app_id) == "string"
          and normalizeAppId(tw.app_id) == app then
        if tile.count >= 2 then
          for _, w in ipairs(windows) do
            if type(w.app_id) == "string" and normalizeAppId(w.app_id) == app then
              peers[#peers + 1] = w.id
            end
          end
        else
          peers[#peers + 1] = tw.id
        end
      end
    end
  end
  if #peers == 0 then
    return
  end
  local index = 1
  for i, id in ipairs(peers) do
    if id == hoveredWindowId then
      index = i
    end
  end
  local direction = steps > 0 and 1 or -1
  local target = ((index - 1 + direction) % #peers) + 1
  windowAction("window-focus", peers[target])
end

function onConfigChanged()
  -- A watched getSetting path changed (the pin membership set lives here);
  -- re-read, reconcile with the order file (step 19 retry: an external
  -- add/remove flows in, the file keeps the order) and re-render in place -
  -- the entry keeps its window state. Step 14 also re-reads the plugin
  -- settings here: the host rebuilds widgets on a settings change anyway
  -- (entries.mdx "Reacting to settings changes"), but the in-place path
  -- keeps one render path for every config event.
  settingCache = {} -- the changed path may feed stripBudgetPx: re-read next render
  refreshAppearance()
  loadPinOrder()
  render()
end

-- Step 12: the host calls this after a completed pin drop, with the
-- dragSource payload (the dragged pin id) and the dropZone value (the
-- insertion slot "before|<id>" or "end"). Optimistic local reorder +
-- render, then persist. Step 19 retry: the persist is a FILE write under
-- pluginDataDir - never a config-set (a config write rebuilds every bar
-- widget: the drop flicker) - so the strip reorders in place, and any later
-- runtime reads the file back (loadPinOrder). A failed file write rolls the
-- optimistic reorder back.
function onPinDrop(payload, value)
  if type(payload) ~= "string" or payload == "" then
    return
  end
  if #pinnedIds == 0 then
    return
  end
  local newPins = applyPinReorder(pinnedIds, payload, value)
  if newPins == nil then
    return -- no-op or stale drop: no write
  end
  local old = pinnedIds
  pinnedIds = newPins
  render()
  if not persistPinOrder(newPins) then
    pinnedIds = old
    render()
  end
end

function onIpc(event, payload)
  -- Test hook: noctalia msg plugin local/scrolling-taskbar:taskbar all ping [text]
  if event == "ping" then
    local extra = ""
    if payload == "color" then
      -- Step 10 live-check readout: the palette color the active dot uses.
      -- Logged (journal-readable) because the debugText render lives <=1 tick.
      local hex = nil
      if type(noctalia) == "table" and type(noctalia.getColor) == "function" then
        hex = noctalia.getColor("primary")
      end
      extra = " primary=" .. tostring(hex)
      if type(noctalia) == "table" and type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: palette primary=" .. tostring(hex))
      end
    elseif payload == "budget" then
      -- Step 11 live-check readout: the derived budget and how many tiles fit
      -- (logged, journal-readable; the debug line lives <=1 tick). Focus-free.
      local layout = layoutStrip(stripBudgetPx(), displayTiles(), pinsNotRunning())
      if type(noctalia) == "table" and type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: budget=" .. tostring(layout.budget)
          .. " shown=" .. tostring(layout.shown) .. " hidden=" .. tostring(layout.hidden)
          .. " used=" .. tostring(layout.used))
      end
      extra = " budget=" .. tostring(layout.budget) .. " shown=" .. tostring(layout.shown)
    elseif payload == "pins" then
      -- Step 19 retry live-check readout: the effective pin order (logged,
      -- journal-readable), e.g. right after a plugin reload. Read-only.
      local joined = table.concat(pinnedIds, ",")
      if type(noctalia) == "table" and type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: pins=" .. joined)
      end
      extra = " pins=" .. joined
    elseif payload == "menu" then
      -- Step 23 test hook: drive the widget's layer.show path without a
      -- pointer gesture (the journal line is the readout).
      showMenuLayer("ping")
      extra = " menu=show"
    elseif payload == "hover" then
      -- Step 24a test hook: the script-side hover target (hoveredWindowId,
      -- fed by the tiles' onHover enter/leave - the same dispatcher enter
      -- event the tooltip rides). Logged journal-readable so a pointer
      -- probe can be read as text instead of pixels. Read-only.
      local w = hoveredWindowId ~= nil and windowById(hoveredWindowId) or nil
      if type(noctalia) == "table" and type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: hover="
          .. (w and (tostring(w.id) .. " " .. tostring(w.app_id) .. " " .. tostring(displayName(w)))
            or "-"))
      end
      extra = " hover=" .. tostring(hoveredWindowId or "-")
    else
      -- Step 19 retry live-check: "drop <pin id> <slot>" replays a completed
      -- drag-drop through the real onPinDrop handler (file write, no
      -- config-set, no bar reload) without a pointer gesture.
      local dragged, slot = string.match(payload or "", "^drop (%S+) (%S+)$")
      if dragged ~= nil then
        if type(noctalia) == "table" and type(noctalia.log) == "function" then
          noctalia.log("scrolling-taskbar: drop-sim " .. dragged .. " " .. slot)
        end
        onPinDrop(dragged, slot)
      end
    end
    debugText = "feed:" .. status .. ":" .. tostring(#windows) .. " " .. tostring(payload or "") .. extra
    render()
  end
end

function onExit()
  -- The host releases subscriptions on runtime teardown too; closing early
  -- keeps a reloaded entry from racing the old connection.
  if subscriptionId ~= nil and type(noctalia) == "table"
      and type(noctalia.compositor) == "table"
      and type(noctalia.compositor.unsubscribe) == "function" then
    pcall(noctalia.compositor.unsubscribe, subscriptionId)
  end
  subscriptionId = nil
end