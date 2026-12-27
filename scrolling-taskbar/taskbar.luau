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
-- padding, and the drop slots are invisibly thin - the old 4px slot widened the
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
-- Drag rework (0.24.0): a pinned-not-open tile drags by its whole icon, see
-- pinTileNode. Step 26 (2026-12-21): a 1px hairline between the window
-- group and the pin group (user: separator between active and inactive
-- apps), drawn only when BOTH groups exist (separatorWidth).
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
local pingShown = false   -- that text is on the bar: the next update() takes it down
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
-- Marks this runtime as the one a menu pick belongs to: with one widget per
-- output, every instance sees the pick on the shared state channel.
local ownerToken = tostring({}) .. "/" .. tostring(math.random())
-- The pinned-not-open tile under the pointer: the right-click target, and the one
-- tile whose drag source is switched on (pinTileNode).
local hoveredPinId = nil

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

-- Column numbers restart on every workspace, so the workspace orders first:
-- this bar's own output, then the other outputs by name, then the workspace
-- index from the `workspaces` event. Until that event arrives the number in
-- the id ("ws-2") stands in for the index.
local workspaceIndex = {} -- workspace id -> 1-based index on its output

local function workspaceRank(w)
  local ws = type(w.workspace) == "string" and w.workspace or ""
  local output = type(w.output) == "string" and w.output or ""
  local own = nil
  if type(barWidget) == "table" and type(barWidget.outputName) == "function" then
    own = barWidget.outputName()
  end
  local index = workspaceIndex[ws] or tonumber(string.match(ws, "(%d+)$")) or math.huge
  return (own == nil or output == own) and 0 or 1, output, index, ws
end

-- Luau's table.sort is unstable, so the snapshot index rides along as the
-- tie-break: equal keys keep snapshot order, and the result never depends
-- on the sort algorithm. Slotted windows come first by (output, workspace,
-- column, row); the unslotted tail follows by (x, y); windows without even an
-- x keep their snapshot order at the end.
local function sortForLayout(list)
  local decorated = {}
  for i, w in ipairs(list) do
    local col, row = layoutSlot(w)
    local x, y = fallbackPos(w)
    local far, output, wsIndex, ws = workspaceRank(w)
    decorated[#decorated + 1] = {
      w = w, i = i, col = col, row = row, x = x, y = y,
      far = far, output = output, wsIndex = wsIndex, ws = ws,
    }
  end
  table.sort(decorated, function(a, b)
    if a.col ~= nil and b.col ~= nil then
      if a.far ~= b.far then return a.far < b.far end
      if a.output ~= b.output then return a.output < b.output end
      if a.wsIndex ~= b.wsIndex then return a.wsIndex < b.wsIndex end
      if a.ws ~= b.ws then return a.ws < b.ws end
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
        local activeId = nil
        local minimized, urgent = true, false
        for _, v in ipairs(windows) do
          if type(v.app_id) == "string" and normalizeAppId(v.app_id) == app then
            members = members + 1
            titles[#titles + 1] = displayName(v)
            if v.active == true then
              activeId = v.id
            end
            minimized = minimized and v.minimized == true
            urgent = urgent or v.urgent == true
          end
        end
        tiles[#tiles + 1] = { w = w, count = members, titles = titles, activeId = activeId,
          minimized = minimized, urgent = urgent }
      end
      -- the app's other windows are represented by the merged tile
    else
      tiles[#tiles + 1] = { w = w, count = 1,
        minimized = w.minimized == true, urgent = w.urgent == true }
    end
  end
  return tiles
end

-- A tile stands for its window, a merged tile for ALL of its windows: it is the
-- active tile when any of them has the focus, not only the leftmost one.
local function tileIsActive(t)
  return t.activeId ~= nil or (type(t.w) == "table" and t.w.active == true)
end

-- The window a click on a tile acts on. A merged tile's key names its leftmost
-- window (a stable position); the action goes to the focused member when there
-- is one - the stock taskbar's representative (applyPinnedMerge).
local function tileWindowId(id)
  for _, t in ipairs(displayTiles()) do
    if t.count >= 2 and t.w.id == id then
      return t.activeId or id
    end
  end
  return id
end

-- The menu is the plugin's "menu" panel (menu.luau). Scripts can only TOGGLE a
-- panel, so "menuOpen" says which way the toggle goes: set on opening (here, and
-- by the panel) and cleared by the panel when it closes, whatever closed it.
local MENU_PANEL = "local/scrolling-taskbar:menu"
local function menuIsOpen()
  return type(noctalia) == "table" and type(noctalia.state) == "table"
    and type(noctalia.state.get) == "function" and noctalia.state.get("menuOpen") == true
end
local function closeMenu()
  if menuIsOpen() then
    noctalia.state.set("menuOpen", false)
    noctalia.togglePanel(MENU_PANEL)
  end
end

-- Usability step 5: launch/action failures get a visible status label instead
-- of log-only. Callers pass tr(key, subst) (dynamic parts ride as tr()
-- substitutions, never concatenated into the label); the label follows the
-- existing status lifecycle - the next windows event puts status back to
-- "ready" and the strip returns. A failed launch causes no windows event, so
-- update() also takes the label down after FAILURE_TICKS.
local FAILURE_TICKS = 16 -- update() runs every 250 ms: 4 s
local failureTicks = 0
local statusBeforeFailure = "ready"
local function showFailure(text)
  if status ~= "failed" then
    statusBeforeFailure = status
  end
  status = "failed"
  failureTicks = FAILURE_TICKS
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
-- core/apps.luau:142). runAsync's own return value only says that a thread was
-- started, so the exit code decides (gtk-launch exits 2 for an unknown app).
-- setsid -w puts the app in its own process group: the host kills the whole
-- group on a timeout, and a slow start must not take the app down with it.
-- The redirect keeps the app from holding the host's output pipes open. The id
-- rides as "$1", never as shell text.
local LAUNCH_SCRIPT = 'exec setsid -w gtk-launch "$1" >/dev/null 2>&1'
local LAUNCH_TIMEOUT_MS = 30000
local function launchPin(id)
  if type(noctalia) ~= "table" or type(noctalia.runAsync) ~= "function" then
    return
  end
  local function report(outcome, failed)
    if type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: launch " .. id .. " -> " .. outcome)
    end
    if failed then
      showFailure(tr("status.launch_failed", { app = id }))
    end
  end
  local started = noctalia.runAsync({ "sh", "-c", LAUNCH_SCRIPT, "sh", id }, function(result)
    if result.timedOut then
      report("still starting", false)
    else
      report("exit " .. tostring(result.exitCode), result.exitCode ~= 0)
    end
  end, LAUNCH_TIMEOUT_MS)
  if not started then
    report("not started", true)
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
-- The slots take no visible room, so every tile gap stays item_spacing. The width
-- must not be 0 though: the host opens a slot along its thin side (expandOnDrag)
-- only when that side is larger than 0, and the gap that opens under a dragged pin
-- is what shows where it will land.
local DROP_ZONE_W = 0.01
-- The nearest slot within this distance wins, so a wide one leaves no dead spots:
-- a pin dragged over the windows lands first. 128 is the host's maximum.
local DROP_HIT_SLOP = 128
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
local function windowAction(actionName, id, noReply)
  if type(noctalia) ~= "table" or type(noctalia.umbriel) ~= "table"
      or type(noctalia.umbriel.action) ~= "function" then
    return
  end
  local function onReply(ok, err)
    if not ok then
      if type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: " .. actionName .. " " .. id .. " rejected: " .. tostring(err))
      end
      showFailure(tr("status.action_rejected",
        { action = actionName, app = windowLabel(id) }))
    end
  end
  local request = { action = actionName, window = id }
  local sent
  if noReply then
    sent = noctalia.umbriel.action(request)
  else
    sent = noctalia.umbriel.action(request, onReply)
  end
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
-- stable across re-renders. The key rides the tile ("win:<id>", "pin:<id>").
--
-- A pin keeps its hover when it reports "false": switching its drag source on
-- covers the tile, which ends the tile's own hover while the pointer is still on
-- it. The next thing the pointer reaches clears it - a window tile or another pin
-- here, the space between tiles in onHover().
local function setHoveredPin(id)
  if hoveredPinId ~= id then
    hoveredPinId = id
    render()
  end
end

function onTileHover(state, key)
  if type(key) ~= "string" then
    return
  end
  local kind, id = string.match(key, "^(%a+):(.+)$")
  if kind == "win" then
    if state == "true" then
      hoveredWindowId = id
      setHoveredPin(nil)
    elseif hoveredWindowId == id then
      hoveredWindowId = nil
    end
  elseif kind == "pin" and state == "true" then
    hoveredWindowId = nil
    setHoveredPin(id)
  end
end

-- Host callback: the pointer is on the widget itself, so on no tile.
function onHover(inside)
  if inside == true then
    hoveredWindowId = nil
    setHoveredPin(nil)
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
-- A minimized tile gets the stock taskbar's minus badge in the same slot (a
-- minimized window is never the active one), and a window asking for attention
-- lights the dot in the palette's error color.
local function minimizedBadge()
  local w = math.min(iconSize, math.max(10, math.min(14, math.floor(iconSize * 0.6 + 0.5))))
  return ui.row({
    ["width"] = w,
    ["height"] = dotSize,
    ["radius"] = dotSize / 2,
    ["fill"] = "surface",
    ["border"] = "tertiary",
    ["borderWidth"] = 1,
    ["align"] = "center",
    ["justify"] = "center",
  }, {
    ui.box({ ["width"] = w - 6, ["height"] = 1, ["fill"] = "on_surface" }),
  })
end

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
  local active = tileIsActive(t)
  local marker
  if not active and t.minimized then
    marker = minimizedBadge()
  elseif not active and t.urgent then
    marker = dotNode(true, "error")
  else
    marker = dotNode(active, dotColor)
  end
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
      -- A merged tile shows the dot when ANY of its windows is focused.
      -- Step 22: the negative column gap is the dot-over-icon overlap (see
      -- DOT_UNDERLAP_PX).
      marker,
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
    -- minimize, built-in semantics) - on a merged tile the focused member's,
    -- else the leftmost window's; hover feeds the middle-click and scroll targets
    -- (onMiddleClick closes, onScroll cycles the app).
    ["onClick"] = function()
      closeMenu()
      activateOrMinimize(tileWindowId(w.id))
    end,
    ["onHover"] = "onTileHover",
  }, children)
end

-- Pinned-not-running tile: the icon column of a window tile, dimmed; click
-- launches, dragging the icon reorders.
--
-- The whole tile is one ui.dragSource. An enabled drag source covers its tile and
-- has no hover callback, and without hover a right-click could not tell which pin
-- it is on. A disabled one lets the pointer through to the tile, so the tile
-- reports the hover first and that switches its drag source on.
--
-- While a pin is dragged the host hides the drag source by its opacity. It must
-- not carry an opacity of its own: every render would bring the icon back at the
-- old place. The dimming sits on the icon column instead.
local function pinTileNode(id, dotColor, vertical)
  -- Step 15: show_tooltips = false drops the hint like every other tooltip.
  local tooltip = nil
  if showTooltips then
    tooltip = tr("tooltip.pin_not_running", { app = id })
  end
  local launch = function()
    closeMenu()
    launchPin(id)
  end
  local tile = vertical and ui.column or ui.row
  return tile({
    ["key"] = "pin:" .. id,
    ["align"] = "center",
    ["tooltip"] = tooltip,
    ["onHover"] = "onTileHover",
    ["onClick"] = launch,
  }, {
    ui.dragSource({
      ["key"] = "pindrag:" .. id,
      ["enabled"] = hoveredPinId == id,
      ["dragType"] = DRAG_TYPE,
      ["payload"] = id,
      ["liftFromLayout"] = true,
      ["grabCursor"] = false, -- a click launches: keep the pointer cursor until it drags
      ["align"] = "center",
      [vertical and "paddingV" or "paddingH"] = itemSpacing / 2,
      ["tooltip"] = tooltip,
      ["onClick"] = launch,
    }, {
      ui.column({
        ["gap"] = DOT_UNDERLAP_PX - dotSize,
        ["align"] = "center",
        ["opacity"] = pinOpacity,
      }, {
        iconNodeFor(id),
        dotNode(false, dotColor),
      }),
    }),
  })
end

-- Step 12/21: one insertion slot (see DROP_ZONE_W), tile-tall. value rides to
-- onPinDrop; the key stays index-unique even if the pin list ever holds a
-- duplicate id. Every drop starts a new generation of slots: a reused one would
-- still be closing its gap next to the pin that just filled it.
local dropGeneration = 0
local function dropZoneNode(index, value, vertical)
  local w, h = DROP_ZONE_W, TAIL_TILE_H
  if vertical then
    w, h = TAIL_TILE_H, DROP_ZONE_W
  end
  return ui.dropZone({
    ["key"] = "dz:" .. dropGeneration .. ":" .. tostring(index) .. ":" .. value,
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
-- a kept sep always has its boundary on both sides). The fill is the active-dot
-- color at low opacity, so it reads as a mark, not a tile. The tiles on both sides
-- bring half a gap each, so half a gap more is enough room.
local function separatorWidth()
  return math.max(1, itemSpacing / 2)
end

local function separatorNode(dotColor, vertical)
  local along, across = separatorWidth(), TAIL_TILE_H
  return ui.row({
    ["key"] = "sep",
    ["width"] = vertical and across or along,
    ["height"] = vertical and along or across,
    ["align"] = "center",
    ["justify"] = "center",
  }, {
    ui.box({
      ["width"] = vertical and across or 1,
      ["height"] = vertical and 1 or across,
      ["radius"] = 0.5,
      ["fill"] = dotColor,
      ["opacity"] = 0.35,
    }),
  })
end

-- Step 14/21: the gap between strip tiles is the item_spacing setting (top of
-- file), not a constant; step 21 carries it as half-gap padding on each tile
-- (the strip container itself has no gap), so the invisibly thin drop slots keep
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
  [OWN_WIDGET_TYPE] = 0, -- our own share is what the budget solves for
}
local DEFAULT_SPACER_PX = 20 -- a spacer without a length (spacer_widget.h)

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

local function readNumber(path, default)
  local v = readSetting(path)
  return type(v) == "number" and v or default
end

-- The lane (start/center/end) of a bar that lists our own widget, directly or
-- inside a capsule group; nil = not on this bar.
local function ownLane(barBase)
  local function hasOwn(entries)
    for _, entry in ipairs(type(entries) == "table" and entries or {}) do
      local gid = type(entry) == "string" and entry:match("^group:(.+)$")
      if gid then
        local groups = readSetting(barBase .. ".capsule_group")
        for _, g in ipairs(type(groups) == "table" and groups or {}) do
          if type(g) == "table" and g.id == gid and hasOwn(g.members) then
            return true
          end
        end
      elseif type(entry) == "string" and widgetTypeOf(entry) == OWN_WIDGET_TYPE then
        return true
      end
    end
    return false
  end
  for _, lane in ipairs({ "start", "center", "end" }) do
    if hasOwn(readSetting(barBase .. "." .. lane)) then
      return lane
    end
  end
  return nil
end

-- The bar this widget is on. The host does not tell a widget its bar, so it is
-- the first ENABLED bar that lists our widget; between two of them the one
-- with this instance's orientation wins. Two enabled bars with the same
-- orientation and this widget on both stay ambiguous: the first one counts.
local function ownBar()
  local order = readSetting("bar.order")
  if type(order) ~= "table" or type(order[1]) ~= "string" then
    order = { "default" }
  end
  local vertical = type(barWidget) == "table" and type(barWidget.isVertical) == "function"
    and barWidget.isVertical() == true
  local fallback, listed = nil, nil
  for _, name in ipairs(order) do
    if type(name) == "string" and name ~= "" then
      local base = "bar." .. name
      if readSetting(base .. ".enabled") ~= false then
        fallback = fallback or base
        local lane = ownLane(base)
        if lane ~= nil then
          local pos = readSetting(base .. ".position")
          if (pos == "left" or pos == "right") == vertical then
            return base, lane
          end
          listed = listed or { base, lane }
        end
      end
    end
  end
  if listed ~= nil then
    return listed[1], listed[2]
  end
  return fallback or "bar.default", nil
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
    return len or DEFAULT_SPACER_PX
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

-- This instance's output: own name -> focused -> first with a numeric length
-- on the bar axis.
local function ownOutput(vertical)
  if type(noctalia) ~= "table" or type(noctalia.outputs) ~= "function" then
    return nil
  end
  local ok, outs = pcall(noctalia.outputs)
  if not ok or type(outs) ~= "table" then
    return nil
  end
  local wanted = nil
  if type(barWidget) == "table" and type(barWidget.outputName) == "function" then
    wanted = barWidget.outputName()
  end
  local focusedOut, first = nil, nil
  for _, o in ipairs(outs) do
    if type(o) == "table" and type(vertical and o.height or o.width) == "number" then
      if wanted ~= nil and o.name == wanted then
        return o
      end
      first = first or o
      if o.focused == true then
        focusedOut = focusedOut or o
      end
    end
  end
  return focusedOut or first
end

-- Everything the budget needs to know about our bar; nil without an output length to derive from.
local function barGeometry()
  local base, lane = ownBar()
  local pos = readSetting(base .. ".position")
  local vertical = pos == "left" or pos == "right"
  local output = ownOutput(vertical)
  local axisLen = output and (vertical and output.height or output.width)
  if type(axisLen) ~= "number" or axisLen <= 0 then
    return nil
  end
  local marginEnds = settingLengthPx(readSetting(base .. ".margin_ends"), axisLen)
    or DEFAULT_MARGIN_ENDS_PX
  local padding = readNumber(base .. ".padding", DEFAULT_PADDING_PX)
  return {
    base = base, lane = lane or "start", axisLen = axisLen,
    marginEnds = marginEnds, padding = padding,
    spacing = readNumber(base .. ".widget_spacing", DEFAULT_WIDGET_SPACING_PX),
    -- margin_ends insets the bar surface from each screen end
    -- (computeBarSurfaceSpec :626-627).
    barArea = math.max(0, axisLen - 2 * marginEnds),
  }
end

-- Natural width of a list of entries, and how many of them are visible: entry widths + inter-widget spacing; our own widget counts as 0 px wide.
local function laneNatural(g, entries)
  local total, n = 0, 0
  for _, e in ipairs(type(entries) == "table" and entries or {}) do
    local w = laneEntryWidth(e, g.base, g.axisLen, g.spacing)
    if w then
      total = total + w
      n = n + 1
    end
  end
  return total + math.max(0, n - 1) * g.spacing, n
end

local function stripBudgetPx()
  local g = barGeometry()
  if g == nil then
    return 0 -- no geometry to derive from
  end
  if type(noctalia) ~= "table" or type(noctalia.getSetting) ~= "function" then
    return math.max(0, math.floor(g.axisLen * FALLBACK_LANE_RATIO))
  end
  -- padding insets the content - unless the bar touches the screen edge
  -- (screenEdgeClick, bar.cpp:1139), which moves padding INSIDE the sections:
  -- the span keeps it and our section eats it.
  local screenEdgeClick = g.marginEnds <= 0 and g.padding > 0
  local span = screenEdgeClick and g.barArea or math.max(0, g.barArea - 2 * g.padding)

  local lane = g.lane
  local startNatural = laneNatural(g, readSetting(g.base .. ".start"))
  local centerNatural, centerCount = laneNatural(g, readSetting(g.base .. ".center"))
  local endNatural = laneNatural(g, readSetting(g.base .. ".end"))
  local laneSpace
  if lane == "center" then
    -- The center lane is centred: the wider side lane limits both sides.
    laneSpace = span - 2 * math.max(startNatural, endNatural)
  elseif centerCount > 0 then
    -- A side slot = half of what the center lane does not take (:1229-1233);
    -- floor biases narrow.
    laneSpace = math.floor((span - math.min(span, centerNatural)) / 2)
  elseif lane == "end" then
    laneSpace = span -- without a center lane the end lane goes first (:1245)
  else
    laneSpace = span - endNatural
  end
  -- widget_spacing between the visible widgets of our lane (own included -
  -- generous), the section's edge padding when it lives inside the section,
  -- and the safety margin.
  local others, count = 0, 0
  local laneEntries = readSetting(g.base .. "." .. lane)
  for _, e in ipairs(type(laneEntries) == "table" and laneEntries or {}) do
    local w = laneEntryWidth(e, g.base, g.axisLen, g.spacing)
    if w then
      others = others + w
      count = count + 1
    end
  end
  local edgePad = screenEdgeClick and g.padding or 0
  return math.max(0, math.floor(math.max(0, laneSpace) - others - count * g.spacing
    - LANE_SAFETY_PX - edgePad))
end

-- Our bar's thickness in this tree's units (the host multiplies them by the
-- bar's scale); nil when the bar is unknown.
local DEFAULT_THICKNESS_PX = 34 -- BarConfig thickness default
local function barThickness()
  local g = barGeometry()
  if g == nil then
    return nil
  end
  local scale = readNumber(g.base .. ".scale", 1)
  local thickness = readNumber(g.base .. ".thickness", DEFAULT_THICKNESS_PX)
    / (scale > 0 and scale or 1)
  -- An even rest around the tiles, so the icons stay on the pixel they were on.
  return TAIL_TILE_H + 2 * math.max(0, math.floor((thickness - TAIL_TILE_H) / 2))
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
-- brings its invisibly thin insertion slot as one atomic item, plus one trailing
-- end slot; a hidden tile hides its slot with it.
local function layoutStrip(budget, tiles, notRunning)
  local items = {}
  for _, t in ipairs(tiles) do
    items[#items + 1] = { kind = "win", ref = t, width = windowTileWidth(t) }
  end
  -- Step 26: the separator only exists when BOTH groups are present, and it
  -- the budget must count its width or the strip would run past the edge.
  if #tiles > 0 and #notRunning > 0 then
    items[#items + 1] = { kind = "sep", ref = nil, width = separatorWidth() }
  end
  for _, id in ipairs(notRunning) do
    items[#items + 1] = {
      kind = "pin",
      ref = id,
      width = iconSize + itemSpacing, -- its drop slot takes no visible room
    }
  end
  if #notRunning > 0 then
    items[#items + 1] = { kind = "endzone", ref = nil, width = 0 }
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
    -- A separator whose first pin did not fit has nothing to separate.
    if #kept > 0 and kept[#kept].kind == "sep" then
      used = used - kept[#kept].width
      kept[#kept] = nil
    end
    return kept, used
  end
  local function hasActiveTile(list)
    for _, it in ipairs(list) do
      if it.kind == "win" then
        if it.ref and tileIsActive(it.ref) then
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
        if activeWin == 0 and it.ref and tileIsActive(it.ref) then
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
  -- A dragged pin finds its slot only while the pointer is inside the strip. So
  -- the strip is as thick as the bar, and it keeps its length when the pin is
  -- lifted out (its neighbours on the bar stay where they are, too).
  local minAlong, minAcross = nil, nil
  if debugText ~= nil then
    -- Transient ping-hook line; consumed here, the next update() restores
    -- the real strip (same semantics as the old setText overwrite).
    children = { ui.label({ ["text"] = debugText }) }
    debugText = nil
    pingShown = true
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
      if #notRunning > 0 then
        minAlong = RING_FILL_PX
        for _, it in ipairs(layout.kept) do
          -- Without the count labels: their width is only an estimate.
          local tile = it.kind == "win" or it.kind == "pin"
          minAlong = minAlong + (tile and iconSize + itemSpacing or it.width)
        end
        minAcross = barThickness()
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
  -- uniformly (windows, pins alike) and the drop slots add nothing to the
  -- distance. Step 26: the running->pin boundary is the exception, a sep item
  -- carries the hairline there (separatorNode).
  barWidget.render(container({
    ["gap"] = 0,
    ["align"] = "center",
    [vertical and "minHeight" or "minWidth"] = minAlong,
    [vertical and "minWidth" or "minHeight"] = minAcross,
  }, children))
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
    -- The open menu holds the keyboard focus, so the compositor reports no
    -- active window: keep the last one, or its dot would go out under the menu.
    if menuIsOpen() then
      local focused, before = false, nil
      for _, w in ipairs(fresh) do
        focused = focused or w.active == true
      end
      for _, w in ipairs(windows) do
        before = w.active == true and w.id or before
      end
      for _, w in ipairs(focused and {} or fresh) do
        w.active = w.id == before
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
    -- The tile under a resting pointer goes away without a hover event when its
    -- window closes; a second middle-click would then act on the closed window.
    if hoveredWindowId ~= nil and windowById(hoveredWindowId) == nil then
      hoveredWindowId = nil
    end
    status = "ready"
    render()
  elseif event == "workspaces" then
    -- Only the id -> index map matters here; this event also fires on every
    -- focus change, so an unchanged map costs no re-sort and no render.
    if type(data) ~= "table" then
      return
    end
    local fresh, changed = {}, false
    for _, ws in ipairs(data) do
      if type(ws) == "table" and type(ws.id) == "string" and type(ws.index) == "number" then
        fresh[ws.id] = ws.index
        changed = changed or workspaceIndex[ws.id] ~= ws.index
      end
    end
    workspaceIndex = fresh
    if changed and autoSort and #windows > 0 then
      windows = sortForLayout(windows)
      render()
    end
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
  subscriptionId = noctalia.compositor.subscribe({ events = { "windows", "workspaces" } }, onCompositorEvent)
  if subscriptionId == nil then
    -- Not an Umbriel/niri/Hyprland session (or the host refused us).
    status = "unsupported"
  end
else
  status = "unsupported"
end
-- Window picks from the menu run here, not in the menu: only the widget can show
-- a rejection on the bar.
if type(noctalia) == "table" and type(noctalia.state) == "table"
    and type(noctalia.state.watch) == "function" then
  noctalia.state.watch("menuPick", function(pick)
    if type(pick) == "table" and pick.owner == ownerToken and type(pick.ids) == "table" then
      for i, id in ipairs(pick.ids) do
        -- The host refuses an action while 16 replies are pending, so "Close
        -- All" on a crowd of windows asks only the first ones for a reply.
        windowAction(pick.action, id, i > 8)
      end
    end
  end)
end
-- A bar on every monitor means several of these widgets. A drop reaches only the
-- one it happened on; the others would keep the old order and write it back with
-- their own next drop.
if type(noctalia) == "table" and type(noctalia.state) == "table"
    and type(noctalia.state.watch) == "function" then
  noctalia.state.watch("pinOrder", function(order)
    if type(order) == "table" and not sameIdList(order, pinnedIds) then
      pinnedIds = reconcilePinOrder(order, pinnedIds)
      render()
    end
  end)
end
-- The previous runtime's panel may be gone without its onClose (plugin reload):
-- a stale flag would turn the next close into an open.
if type(noctalia) == "table" and type(noctalia.state) == "table"
    and type(noctalia.state.set) == "function" then
  noctalia.state.set("menuOpen", false)
end
-- Draw the first frame now (seeded strip, or the waiting label) instead of
-- leaving the widget area empty until the snapshot or the 250ms update tick.
render()

-- Every change this widget is told about renders by itself. The tick is for the
-- rest: the ping line and the failure label running out, and what nobody reports
-- (an output that changed its size, the palette, the bar's orientation).
local function polledState()
  local vertical = type(barWidget) == "table" and type(barWidget.isVertical) == "function"
    and barWidget.isVertical()
  return tostring(stripBudgetPx()) .. "/" .. dotColorToken() .. "/" .. tostring(vertical)
end
local lastPolledState = nil

function update()
  local due = pingShown
  pingShown = false
  if status == "failed" then
    failureTicks = failureTicks - 1
    if failureTicks <= 0 then
      status = statusBeforeFailure
      due = true
    end
  end
  local polled = polledState()
  if due or polled ~= lastPolledState then
    lastPolledState = polled
    render()
  end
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
    closeMenu()
    windowAction("window-close", tileWindowId(hoveredWindowId))
  end
end

function onRightClick()
  -- Widget-level on purpose: containers carry no onRightClick prop (the
  -- reconciler's kFlex whitelist has onClick/onHover only), so the hovered tile
  -- is the target - a window tile or a pinned-not-open end tile.
  toggleMenu("onRightClick")
end

-- The app's desktop actions ("New Window", ...) for the menu. Plugins get no
-- desktop-entry API, so this reads <id>.desktop from the XDG data dirs, first
-- match wins. Names stay untranslated, like this plugin's own labels.
local function parseDesktopActions(raw)
  local order, byId, section = {}, {}, nil
  local entry = {}
  for line in string.gmatch(raw, "[^\r\n]+") do
    local head = string.match(line, "^%[(.+)%]%s*$")
    if head ~= nil then
      section = head
    else
      -- A localized key ("Name[de]") does not match: the bracket stops it.
      local key, value = string.match(line, "^([%w%-]+)%s*=%s*(.-)%s*$")
      if key ~= nil and section == "Desktop Entry" then
        entry[key] = value
      elseif key ~= nil and section ~= nil then
        local id = string.match(section, "^Desktop Action (.+)$")
        if id ~= nil then
          byId[id] = byId[id] or {}
          byId[id][key] = value
        end
      end
    end
  end
  if entry.Hidden == "true" or entry.NoDisplay == "true" then
    return {}
  end
  for id in string.gmatch(entry.Actions or "", "[^;]+") do
    local a = byId[id]
    if a ~= nil and (a.Name or "") ~= "" and (a.Exec or "") ~= "" then
      -- Exec is shell-quoted; only the field codes (%u, %F, ...) and the
      -- file format's own backslash escape need resolving.
      local exec = string.gsub(a.Exec, "\\\\", "\\")
      exec = string.gsub(exec, "%%(.)", function(c)
        return c == "%" and "%" or ""
      end)
      order[#order + 1] = { name = a.Name, exec = exec, terminal = entry.Terminal == "true" }
    end
  end
  return order
end

local function desktopActions(appId)
  if type(noctalia) ~= "table" or type(noctalia.getenv) ~= "function"
      or type(noctalia.readFile) ~= "function"
      or appId == "" or string.find(appId, "/", 1, true) then
    return {}
  end
  local home = noctalia.getenv("XDG_DATA_HOME")
  if type(home) ~= "string" or home == "" then
    home = (noctalia.getenv("HOME") or "") .. "/.local/share"
  end
  local dirs = noctalia.getenv("XDG_DATA_DIRS")
  if type(dirs) ~= "string" or dirs == "" then
    dirs = "/usr/local/share:/usr/share"
  end
  for dir in string.gmatch(home .. ":" .. dirs, "[^:]+") do
    for _, id in ipairs({ appId, string.lower(appId), normalizeAppId(appId) }) do
      local raw = noctalia.readFile(dir .. "/applications/" .. id .. ".desktop")
      if type(raw) == "string" then
        return parseDesktopActions(raw)
      end
    end
  end
  return {}
end

-- Step 24: the window the menu acts on, as a plain table for the state
-- channel (JSON-encodable values only). The target is the window tile under
-- the pointer when the menu opened; a right-click on a gap (or a stale
-- hover) yields nil and opens nothing, like the stock taskbar. appWindowIds carries the target's app peers so
-- the menu's Close All needs no second query; an id can go stale between
-- show and pick (Umbriel rejects it, the callback logs). Follow-up step 6:
-- a pinned-not-open end tile under the pointer publishes { pin = <id> } -
-- no window rows exist there.
local function menuTargetSnapshot(windowId, pinId)
  if windowId == nil and pinId ~= nil then
    -- End tiles exist only for members of pinnedIds (pinsNotRunning), so the
    -- entry reads Unpin; togglePin still checks the live config list.
    return { pin = pinId, appId = pinId, title = pinId, pinned = true,
      actions = desktopActions(pinId) }
  end
  local w = windowId ~= nil and windowById(tileWindowId(windowId)) or nil
  if w == nil then
    return nil
  end
  local appId = type(w.app_id) == "string" and w.app_id or ""
  local app = appId ~= "" and normalizeAppId(appId) or nil
  local ids = {}
  local peers = {}
  local pinned = false
  if app ~= nil then
    for _, v in ipairs(windows) do
      if type(v.app_id) == "string" and normalizeAppId(v.app_id) == app then
        ids[#ids + 1] = v.id
        peers[#peers + 1] = {
          id = v.id, title = displayName(v),
          minimized = v.minimized == true, minimizable = v.minimizable == true,
        }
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
    -- A merged tile offers a minimise/restore row per window, like the stock
    -- menu; a single-window tile only its own.
    windows = (pinned and mergeMultiWindow and #peers > 1) and peers or nil,
    actions = desktopActions(appId),
  }
end

local openMenuKey = nil -- the tile the menu was opened on

-- Right-click like the stock menu: the same tile again closes it, another tile
-- moves it there, a gap only closes it. The host places the panel at the click
-- (plugin.toml open_near_click) and attaches or floats it per its own setting.
-- The ping hook ("ping menu") has no pointer, so it falls back to the first tile.
function toggleMenu(source)
  if type(noctalia) ~= "table" or type(noctalia.togglePanel) ~= "function"
      or type(noctalia.state) ~= "table" then
    return
  end
  local windowId, pinId = hoveredWindowId, hoveredPinId
  if windowId ~= nil then
    pinId = nil
  elseif pinId == nil and source == "ping" then
    windowId = windows[1] and windows[1].id
    pinId = windowId == nil and pinsNotRunning()[1] or nil
  end
  local key = windowId or (pinId and "pin:" .. pinId) or nil
  local wasOpen = menuIsOpen()
  closeMenu()
  if wasOpen and (key == nil or key == openMenuKey) then
    noctalia.log("scrolling-taskbar: menu close via " .. tostring(source))
    return
  end
  local target = menuTargetSnapshot(windowId, pinId)
  if target == nil then
    return
  end
  target.owner = ownerToken
  target.pins = pinnedIds
  noctalia.state.set("menuTarget", target) -- before the toggle: onOpen reads it
  openMenuKey = key
  noctalia.state.set("menuOpen", true)
  noctalia.togglePanel(MENU_PANEL)
  noctalia.log("scrolling-taskbar: menu open via " .. tostring(source) .. " on " .. key)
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
  -- Step from the app's focused window: the hovered tile never changes while
  -- the pointer rests on it, so stepping from there reached its neighbours
  -- only. The hovered window is the start when the app has no focus yet.
  local index = 1
  for i, id in ipairs(peers) do
    local peer = windowById(id)
    if peer ~= nil and peer.active == true then
      index = i
      break
    elseif id == hoveredWindowId then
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
  dropGeneration = dropGeneration + 1
  if newPins == nil then
    render() -- a no-op or stale drop writes nothing, only the gap closes
    return
  end
  local old = pinnedIds
  pinnedIds = newPins
  render()
  if not persistPinOrder(newPins) then
    pinnedIds = old
    render()
  elseif type(noctalia) == "table" and type(noctalia.state) == "table"
      and type(noctalia.state.set) == "function" then
    noctalia.state.set("pinOrder", newPins)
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
      -- Test hook: open/close the menu without a pointer gesture (the journal
      -- line is the readout).
      toggleMenu("ping")
      extra = " menu=toggle"
    elseif payload == "hover" then
      -- Step 24a test hook: the script-side hover target (hoveredWindowId,
      -- fed by the tiles' onHover enter/leave - the same dispatcher enter
      -- event the tooltip rides). Logged journal-readable so a pointer
      -- probe can be read as text instead of pixels. Read-only.
      local w = hoveredWindowId ~= nil and windowById(hoveredWindowId) or nil
      if type(noctalia) == "table" and type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: hover="
          .. (w and (tostring(w.id) .. " " .. tostring(w.app_id) .. " " .. tostring(displayName(w)))
            or hoveredPinId and "pin " .. hoveredPinId or "-"))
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