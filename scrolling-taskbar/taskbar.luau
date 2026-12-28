--!nonstrict
-- Scrolling Taskbar: the bar widget. menu.luau is its right-click menu.
--
-- noctalia.compositor.subscribe delivers a full list of the open windows on every
-- change. The widget sorts it by the place of each window in the scrolling layout and
-- draws one icon per window, then the pinned apps that are not running, dimmed.
--
--   data      windows, pinnedIds, and the settings (refreshAppearance)
--   drawing   render(): displayTiles -> layoutWithMore -> one ui.* node per tile
--   input     onTileHover / onHover say what is under the pointer; the clicks, the wheel
--             and the menu act on that; onPinDrop and onWindowDrop finish a drag
--
-- positions.luau, a service, moves new windows to their last place (remember_positions).
--
-- Outside the host every host call is skipped, so `luau taskbar.luau` checks that the
-- file loads, and the tests run it behind a mock host.
--
-- tr() and trp() exist only as noctalia.tr and noctalia.trp. The tests define bare ones;
-- without either, the key itself is shown.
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
-- Settings (plugin.toml, read in refreshAppearance). The host fills in the manifest's
-- defaults; the values here only matter without one.
local iconSize = 20                    -- icon_size: icon edge px; tile width follows
local itemSpacing = 6                  -- item_spacing: gap between strip tiles, px
local showActiveIndicator = true       -- show_active_indicator: dot under the active icon
local activeIndicatorColor = "primary" -- active_indicator_color: dot fill, role or hex
local autoSort = true         -- auto_sort: order entries by window position
local scrollCycle = true      -- scroll_cycle: wheel over a tile cycles its app
local mergeMultiWindow = true -- merge_multi_window: pinned app's windows -> one tile
local showTooltips = true     -- show_tooltips: titles/hints as hover tooltips
local workspaceLines = true -- workspace_separators: a line between two workspaces
local pinLine = true -- pin_separator: a line between the windows and the pinned apps
local onlyThisWorkspace = false -- only_this_workspace: windows on visible workspaces
local onlyThisMonitor = false -- only_this_monitor: windows on this bar's monitor
local maxWidth = 0 -- max_width: 0 = worked out from the bar
local dragWindows = true -- drag_windows: dragging a window tile moves the window
local middleClickClose = true -- middle_click_close: middle-click closes the hovered window
local debugText = nil     -- transient text set by the ping IPC hook
local pingShown = false   -- that text is on the bar: the next update() takes it down
local status = "loading"  -- loading | ready | unsupported | error | failed
local errorMessage = ""
-- The message of a failed launch or window action, shown while status == "failed".
local statusMessage = nil
-- Forward declaration: showFailure() (defined near launchPin, below) draws the
-- label immediately; render itself is assigned next to its definition.
local render
local subscriptionId = nil
local hoveredWindowId = nil -- the window tile under the pointer
-- Marks this runtime as the one a menu pick belongs to: with one widget per
-- output, every instance sees the pick on the shared state channel.
local ownerToken = tostring({}) .. "/" .. tostring(math.random())
-- The pinned-not-open tile under the pointer: the right-click target, and the one
-- tile whose drag source is switched on (pinTileNode).
local hoveredPinId = nil
local hoveredMore = false -- the "+N" tile is under the pointer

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

-- Windows without a column (floating, or another layout) come after the others, by x and
-- then y. A window without a position keeps its place at the very end.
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

local function sameWorkspace(a, b)
  return a.workspace == b.workspace and a.output == b.output
end

-- From the `workspaces` event.
local workspaceIndex = {} -- workspace id -> 1-based index on its output
local workspaceActive = {} -- workspace id -> true when it is visible on its output
local emptyWorkspaces = {} -- output -> { id, index } of its first empty workspace
local workspaceFocus = {} -- workspace id -> the window that has or last had its focus

local function ownOutputName()
  if type(barWidget) == "table" and type(barWidget.outputName) == "function" then
    return barWidget.outputName()
  end
  return nil
end

-- Reads a `workspaces` event. True when the taskbar has to be drawn again: the event
-- also fires on every focus change, which moves nothing.
local workspacesSeen = ""

local function readWorkspaces(list)
  workspaceIndex, workspaceActive, emptyWorkspaces, workspaceFocus = {}, {}, {}, {}
  local seen = {}
  for _, ws in ipairs(list) do
    if type(ws) == "table" and type(ws.id) == "string" and type(ws.index) == "number" then
      local output = type(ws.output) == "string" and ws.output or ""
      workspaceIndex[ws.id] = ws.index
      workspaceFocus[ws.id] = ws.focused_window
      workspaceActive[ws.id] = ws.active == true or nil
      local empty = emptyWorkspaces[output]
      if ws.occupied == false and (empty == nil or ws.index < empty.index) then
        emptyWorkspaces[output] = { id = ws.id, index = ws.index }
      end
      seen[#seen + 1] = table.concat({ ws.id, ws.index, output, tostring(ws.active),
        tostring(ws.occupied) }, " ")
    end
  end
  local before = workspacesSeen
  workspacesSeen = table.concat(seen, "\n")
  return workspacesSeen ~= before
end

-- The windows the taskbar shows, see only_this_workspace and only_this_monitor.
local function shownWindows()
  local own = onlyThisMonitor and ownOutputName() or nil
  local byWorkspace = onlyThisWorkspace and next(workspaceActive) ~= nil
  if own == nil and not byWorkspace then
    return windows
  end
  local shown = {}
  for _, w in ipairs(windows) do
    if (own == nil or w.output == own) and (not byWorkspace or workspaceActive[w.workspace]) then
      shown[#shown + 1] = w
    end
  end
  return shown
end

-- Column numbers restart on every workspace, so the workspace orders first:
-- this bar's own output, then the other outputs by name, then the workspace
-- index from the `workspaces` event. Until that event arrives the number in
-- the id ("ws-2") stands in for the index.
local function workspaceRank(w)
  local ws = type(w.workspace) == "string" and w.workspace or ""
  local output = type(w.output) == "string" and w.output or ""
  local own = ownOutputName()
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

-- The pin list of the built-in taskbar. It says which apps are pinned, and gives the
-- order on the first run; after that the order is in our own file (loadPinOrder).
-- getSetting watches the path, so an edit fires onConfigChanged(). nil when the key is
-- missing: then the file alone decides.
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

-- A window belongs to a pin when their ids match, ignoring case and the
-- ".name-wrapped" form of wrapper scripts. The built-in taskbar also compares desktop
-- entries, which plugins cannot read: a window that needs that gets its own tile, and
-- the pin stays dimmed.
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
  for _, w in ipairs(shownWindows()) do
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

-- The tiles for the sorted windows. Several windows of a pinned app share one tile, at
-- the place of the leftmost one; every other window has its own.
local function displayTiles()
  local shown = shownWindows()
  local pins = {}
  for _, id in ipairs(pinnedIds) do
    pins[normalizeAppId(id)] = true
  end
  local countByApp, firstAt = {}, {}
  for i, w in ipairs(shown) do
    local app = type(w.app_id) == "string" and normalizeAppId(w.app_id) or ""
    if app ~= "" and pins[app] then
      countByApp[app] = (countByApp[app] or 0) + 1
      if firstAt[app] == nil then
        firstAt[app] = i -- sorted list: the first sighting is the leftmost
      end
    end
  end
  local tiles = {}
  for i, w in ipairs(shown) do
    local app = type(w.app_id) == "string" and normalizeAppId(w.app_id) or ""
    if mergeMultiWindow and app ~= "" and pins[app] and countByApp[app] >= 2 then
      if firstAt[app] == i then
        local titles = {}
        local members = 0
        local activeId = nil
        local minimized, urgent = true, false
        for _, v in ipairs(shown) do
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
local PLUGIN_ID = "0rz0rz0rz/scrolling-taskbar"
local MENU_PANEL = PLUGIN_ID .. ":menu"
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

-- Shows a failure on the bar instead of only in the log. The next window list brings the
-- strip back, and so does update() after FAILURE_TICKS, as a failed launch changes no
-- window.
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

-- gtk-launch finds the app by its desktop entry id. Its exit code tells whether that
-- worked: runAsync itself only says that a process was started.
-- setsid -w: on a timeout the host kills the whole process group, and an app that is slow
-- to start must not go with it. The redirect keeps the app from holding the host's output
-- pipes open. The id is passed as "$1", never as shell text.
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

-- Dragging a pin. The host runs the gesture (ui.dragSource, ui.dropZone) and calls
-- onPinDrop(payload, value) once it is dropped on a slot.
local DRAG_TYPE = "pin"
-- The slots take no visible room, so every tile gap stays item_spacing. The width
-- must not be 0 though: the host opens a slot along its thin side (expandOnDrag)
-- only when that side is larger than 0, and the gap that opens under a dragged pin
-- is what shows where it will land.
local DROP_ZONE_W = 0.01
-- The nearest slot within this distance wins, so a wide one leaves no dead spots:
-- a pin dragged over the windows lands first. 128 is the host's maximum.
local DROP_HIT_SLOP = 128
-- The capsule is drawn a little wider than the widget, and that rim takes no clicks. An
-- empty strip of this width after the last tile makes the widget reach under it, so a
-- click on the edge of the last icon counts.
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

-- Moves draggedId right before the anchor, or to the end. Returns the new list, or nil
-- when nothing changes or one of the two is not in the list any more.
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

-- The pin order is kept in a file in the plugin's data folder. In the config it would
-- make Noctalia rebuild every widget of the bar, which flickers on each drop.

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

-- Loads the pin order at the start and after a config change: the file's order, with
-- pins added and removed as in the config. Writes the file when it is missing or differs.
local function loadPinOrder()
  local configPins = readConfigPins()
  local path = pinOrderFilePath()
  local fileOrder = path ~= nil and readPinOrderFile(path) or nil
  local startOrder = fileOrder
  if path ~= nil and fileOrder == nil then
    -- Up to 0.24 the plugin's id was local/scrolling-taskbar: take that order over.
    local oldPath, renamed = string.gsub(path, "/0rz0rz0rz/scrolling%-taskbar/", "/local/scrolling-taskbar/")
    startOrder = renamed == 1 and readPinOrderFile(oldPath) or nil
  end
  pinnedIds = reconcilePinOrder(startOrder or {}, configPins)
  if path ~= nil and (fileOrder == nil or not sameIdList(fileOrder, pinnedIds)) then
    if writePinOrderFile(path, pinnedIds) then
      if type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: pin order "
          .. (startOrder == nil and "seeded from config" or fileOrder == nil and "taken over" or "reconciled")
          .. " (" .. #pinnedIds .. " pins) -> " .. PIN_ORDER_FILE)
      end
    elseif type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: pin order file write failed")
    end
  end
end

-- Saves the order after a drop. False only when writing failed, so that the caller can
-- undo the drop; without a data folder the order just lives until the next start.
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

-- Sends one window action to Umbriel. A false return means that there is no Umbriel
-- socket; whether the action was accepted arrives in the callback. The host allows 16
-- open callbacks, noReply sends without one.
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

-- A click restores a minimized window, minimizes the focused one if it can be, and
-- focuses any other, like the built-in taskbar. window-focus also restores. The state is
-- looked up at the click: the table a tile was drawn from may be outdated.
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

-- The shown windows of an app, in the order of the taskbar.
local function windowsOfApp(app)
  local list = {}
  for _, w in ipairs(shownWindows()) do
    if type(w.app_id) == "string" and normalizeAppId(w.app_id) == app then
      list[#list + 1] = w
    end
  end
  return list
end

-- A window of a pinned app that this taskbar does not show, on another workspace or
-- monitor; the one with the focus or the first one.
local function windowElsewhere(id)
  local app, found = normalizeAppId(id), nil
  for _, w in ipairs(windows) do
    if type(w.app_id) == "string" and normalizeAppId(w.app_id) == app
        and (found == nil or w.active == true) then
      found = w
    end
  end
  return found
end

-- A click on a pinned app without a window here goes to its window elsewhere, or
-- launches it.
local function openPin(id)
  local w = windowElsewhere(id)
  if w ~= nil then
    windowAction("window-focus", w.id)
  else
    launchPin(id)
  end
end

-- What is under the pointer. Middle-clicks, right-clicks and the wheel reach the widget
-- without a position, so the tiles report the pointer by their key ("win:<id>",
-- "pin:<id>", "more:hidden").
--
-- A tile that can be dragged keeps its hover when it reports "false": switching its drag
-- source on covers the tile, which ends the tile's own hover while the pointer is still
-- there. The next thing the pointer reaches clears it, another tile here or the space
-- between the tiles in onHover().
local function setHovered(windowId, pinId, more)
  if hoveredWindowId ~= windowId or hoveredPinId ~= pinId or hoveredMore ~= (more == true) then
    hoveredWindowId, hoveredPinId, hoveredMore = windowId, pinId, more == true
    render()
  end
end

-- Whether a window tile can be dragged. Dragging moves the window's column, so the
-- window needs one, the tile has to stand for that one window, and the strip has to
-- follow the layout.
local WINDOW_DRAG_TYPE = "window"

local function canDragWindow(w, count)
  return dragWindows and autoSort and count == 1 and layoutSlot(w) ~= nil
    and type(w.workspace) == "string" and w.workspace ~= ""
end

function onTileHover(state, key)
  if type(key) ~= "string" then
    return
  end
  local kind, id = string.match(key, "^(%a+):(.+)$")
  if state == "true" then
    if kind == "win" then
      setHovered(id, nil)
    elseif kind == "pin" then
      setHovered(nil, id)
    elseif kind == "more" then
      setHovered(nil, nil, true)
    end
  elseif kind == "win" and hoveredWindowId == id then
    for _, t in ipairs(displayTiles()) do
      if t.w.id == id and canDragWindow(t.w, t.count) then
        return -- its own drag source took over
      end
    end
    setHovered(nil, nil)
  elseif kind == "more" and hoveredMore then
    setHovered(nil, nil)
  end
end

-- Host callback: the pointer is on the widget itself, so on no tile.
function onHover(inside)
  if inside == true then
    setHovered(nil, nil)
  end
end

-- The dot on the active window's icon scales with the icon, in the built-in taskbar's
-- proportion. It never gets wider than the icon, so the width of a tile does not depend
-- on it.
local DOT_ICON_RATIO = 0.32 -- built-in dot-to-icon proportion, above
local DOT_MIN_PX = 4        -- built-in floor: max(4.0F, ...) (cpp:1335)
local DOT_MAX_PX = 12       -- sanity cap across the 12-48 icon range
-- The dot overlaps the bottom of the icon and ends DOT_UNDERLAP_PX below it, through a
-- negative gap in the column. Below the icon it would make the tile taller than the
-- capsule.
local DOT_UNDERLAP_PX = 1   -- how far the dot bottom sits under the icon bottom edge
local dotSize = 6           -- follows icon_size (refreshAppearance)
local COUNT_FONT_SIZE = 10
local TAIL_TILE_H = 21 -- height of a tile and of the drop slots: iconSize + DOT_UNDERLAP_PX
local iconCache = {} -- app id -> resolved icon path (false = resolved to nothing)

-- Reads the settings. The limits repeat the manifest's, as the config file can be edited
-- by hand.
local function refreshAppearance()
  local oldSize = iconSize
  local size, spacing = 20, 6
  local opacity, indicator, indicatorColor = 0.5, true, "primary"
  local auto, cycle, merge, tips, midClose, drag = true, true, true, true, true, true
  local lines, pinned, width = true, true, 0
  local thisWorkspace, thisMonitor = false, false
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
    v = noctalia.getConfig("drag_windows")
    if type(v) == "boolean" then drag = v end
    v = noctalia.getConfig("workspace_separators")
    if type(v) == "boolean" then lines = v end
    v = noctalia.getConfig("pin_separator")
    if type(v) == "boolean" then pinned = v end
    v = noctalia.getConfig("only_this_workspace")
    if type(v) == "boolean" then thisWorkspace = v end
    v = noctalia.getConfig("only_this_monitor")
    if type(v) == "boolean" then thisMonitor = v end
    v = noctalia.getConfig("max_width")
    if type(v) == "number" then width = v end
  end
  iconSize = math.max(12, math.min(48, math.floor(size)))
  itemSpacing = math.max(0, math.min(48, math.floor(spacing)))
  pinOpacity = math.max(0, math.min(1, opacity))
  showActiveIndicator = indicator
  activeIndicatorColor = indicatorColor
  autoSort, scrollCycle, mergeMultiWindow, showTooltips, middleClickClose, dragWindows =
    auto, cycle, merge, tips, midClose, drag
  onlyThisWorkspace, onlyThisMonitor = thisWorkspace, thisMonitor
  workspaceLines, pinLine, maxWidth = lines, pinned, math.max(0, math.floor(width))
  dotSize = math.max(DOT_MIN_PX,
    math.min(DOT_MAX_PX, math.floor(iconSize * DOT_ICON_RATIO + 0.5)))
  TAIL_TILE_H = iconSize + DOT_UNDERLAP_PX
  -- Icon paths resolve at iconSize px: a size change invalidates the cache.
  if iconSize ~= oldSize then
    iconCache = {}
  end
end

-- The host finds the icon for an app id. That can scan the disk, so the result is kept.
-- An id that looks like a path is refused: the host would return it as it is.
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

-- The color of the dot: a palette role or "#rrggbb", which the host resolves when it
-- draws. An empty setting means the palette's primary color.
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

-- The app's icon, or the built-in taskbar's fallback for an app without one.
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

-- The dot of a tile. Without one it is drawn with opacity 0, not left out: the tile
-- would shrink, and the strip would jump on every change of focus. A minimized window
-- has a minus badge in its place, and a window asking for attention a dot in the error
-- color.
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

-- The shell of every tile. Each side has half the spacing as padding, so the icons are
-- item_spacing apart without a gap in the strip.
--
-- A tile that can be dragged holds one ui.dragSource around everything. An enabled drag
-- source covers its tile and reports no hover, and without hover a right-click could not
-- tell which tile it is on. A disabled one lets the pointer through: the tile reports the
-- hover, and that switches its drag source on.
--
-- While a tile is dragged the host hides the drag source by its opacity. It must not have
-- an opacity of its own: every render would bring the icon back at the old place.
local function tileNode(tile, vertical, children)
  local pad = vertical and "paddingV" or "paddingH"
  local container = vertical and ui.column or ui.row
  local props = {
    ["key"] = tile.key,
    ["align"] = "center",
    ["tooltip"] = tile.tooltip,
    ["onHover"] = "onTileHover",
    ["onClick"] = tile.onClick,
  }
  if tile.dragType == nil then
    props["gap"] = 2
    props[pad] = itemSpacing / 2
    return ui.row(props, children)
  end
  return container(props, {
    ui.dragSource({
      ["key"] = "drag:" .. tile.key,
      ["enabled"] = tile.hovered,
      ["dragType"] = tile.dragType,
      ["payload"] = tile.payload,
      ["liftFromLayout"] = true,
      ["grabCursor"] = false, -- a click acts too: keep the pointer cursor until it drags
      ["align"] = "center",
      [pad] = itemSpacing / 2,
      ["tooltip"] = tile.tooltip,
      ["onClick"] = tile.onClick,
    }, children),
  })
end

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
  local tooltip = nil
  if showTooltips then
    tooltip = tr("tooltip.window", { app = appLabel, title = full })
    if t.count >= 2 then
      tooltip = trp("tooltip.merged_windows", t.count,
        { app = appLabel, titles = table.concat(t.titles, " | ") })
    end
  end
  local children = {
    ui.column({ ["gap"] = DOT_UNDERLAP_PX - dotSize, ["align"] = "center" }, {
      iconNodeFor(appId),
      -- The gap lets the dot overlap the icon (DOT_UNDERLAP_PX).
      marker,
    }),
  }
  if t.count >= 2 then
    children[#children + 1] = ui.label({
      ["text"] = "×" .. tostring(t.count),
      ["fontSize"] = COUNT_FONT_SIZE,
    })
  end
  return tileNode({
    key = "win:" .. w.id,
    tooltip = tooltip,
    onClick = function()
      closeMenu()
      activateOrMinimize(tileWindowId(w.id))
    end,
    dragType = canDragWindow(t.w, t.count) and WINDOW_DRAG_TYPE or nil,
    payload = w.id,
    hovered = hoveredWindowId == w.id,
  }, vertical, children)
end

-- The app's name and its actions ("New Window", ...), from <id>.desktop in the XDG data
-- folders: plugins have no other way to get them. The first match wins. Names stay
-- untranslated, like this plugin's own texts.
local function parseDesktopEntry(raw)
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
    return { name = entry.Name, actions = {} }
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
  return { name = entry.Name, actions = order }
end

local function desktopEntry(appId)
  if type(noctalia) ~= "table" or type(noctalia.getenv) ~= "function"
      or type(noctalia.readFile) ~= "function"
      or appId == "" or string.find(appId, "/", 1, true) then
    return { actions = {} }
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
        return parseDesktopEntry(raw)
      end
    end
  end
  return { actions = {} }
end

local pinNames = {} -- pinned id -> the app's name; read once

local function pinName(id)
  if pinNames[id] == nil then
    local name = desktopEntry(id).name
    pinNames[id] = name ~= nil and name ~= "" and name or id
  end
  return pinNames[id]
end

-- A pinned app that is not running: a dimmed icon that launches it.
local function pinTileNode(id, dotColor, vertical)
  local tooltip = nil
  if showTooltips then
    tooltip = tr(windowElsewhere(id) and "tooltip.pin_elsewhere" or "tooltip.pin_not_running",
      { app = pinName(id) })
  end
  local launch = function()
    closeMenu()
    openPin(id)
  end
  return tileNode({
    key = "pin:" .. id,
    tooltip = tooltip,
    onClick = launch,
    dragType = DRAG_TYPE,
    payload = id,
    hovered = hoveredPinId == id,
  }, vertical, {
    ui.column({
      ["gap"] = DOT_UNDERLAP_PX - dotSize,
      ["align"] = "center",
      ["opacity"] = pinOpacity,
    }, {
      iconNodeFor(id),
      dotNode(false, dotColor),
    }),
  })
end

-- A slot between two tiles that takes a dropped one; "value" says which slot it is. Every
-- drop starts a new generation of slots: a reused one would still be closing its gap next
-- to the tile that just filled it.
local dropGeneration = 0
local function dropZoneNode(index, value, vertical, dragType, children)
  local w, h = DROP_ZONE_W, TAIL_TILE_H
  if vertical then
    w, h = TAIL_TILE_H, DROP_ZONE_W
  end
  return ui.dropZone({
    ["key"] = "dz:" .. dropGeneration .. ":" .. tostring(index) .. ":" .. value,
    ["accepts"] = { dragType or DRAG_TYPE },
    ["value"] = value,
    ["onDrop"] = dragType and "onWindowDrop" or "onPinDrop",
    ["direction"] = vertical and "column" or "row",
    ["width"] = w,
    ["height"] = h,
    ["expandOnDrag"] = true,
    ["hitSlop"] = DROP_HIT_SLOP,
    ["clip"] = children ~= nil,
    ["align"] = "center",
  }, children)
end

-- The empty strip after the last tile, see RING_FILL_PX.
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

-- A thin line between two workspaces, and between the windows and the pins, in the
-- dot's color. The tiles next to it
-- bring half a gap each, so half a gap more is enough room.
local function separatorWidth()
  return math.max(1, itemSpacing / 2)
end

local function separatorNode(key, dotColor, vertical)
  local along, across = separatorWidth(), TAIL_TILE_H
  return ui.row({
    ["key"] = key,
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


-- How wide the strip may get. The host does not tell a widget how much room it has, so
-- this works it out from the bar's config the way Noctalia places the three sections: with
-- a center section the start section ends where that begins, without one it gets what the
-- end section leaves over. The widths of the other widgets are estimates. Too high only
-- leaves some room unused, too low would let the strip run into them.
-- getSetting watches every path it reads, so a change of the bar gives a new result.
-- All sizes are logical pixels. Without a config it is a third of the bar.
local OWN_WIDGET_TYPE = PLUGIN_ID .. ":taskbar"
local LANE_SAFETY_PX = 32 -- slack so a bound over-estimate never clips the last tile
local FALLBACK_LANE_RATIO = 0.33
local DEFAULT_MARGIN_ENDS_PX = 100 -- BarConfig marginEnds default (config_types.h:208)
local DEFAULT_PADDING_PX = 14 -- BarConfig padding default
local DEFAULT_WIDGET_SPACING_PX = 6 -- BarConfig widgetSpacing default
local UNKNOWN_WIDGET_PX = 200 -- upper bound for a type not listed (plugins, unknowns)
-- Typical widths of the built-in widgets, in logical pixels.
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

-- Each config path is read once until the config changes: that is enough for the host to
-- watch it, and reading a missing one logs a warning every time.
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
-- window's tile: when it would be hidden, the row starts later so that it is
-- drawn. The order never changes. A "+N" tile stands for the hidden ones.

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
  local wanted = ownOutputName()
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
  if maxWidth > 0 then
    return maxWidth
  end
  local g = barGeometry()
  if g == nil then
    return 0 -- no geometry to derive from
  end
  if type(noctalia) ~= "table" or type(noctalia.getSetting) ~= "function" then
    return math.max(0, math.floor(g.axisLen * FALLBACK_LANE_RATIO))
  end
  -- A bar that touches the screen edge moves its padding into the sections: the span
  -- keeps it, and our section loses it.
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
  local w = iconSize + itemSpacing
  if t.count >= 2 then
    w = w + COUNT_LABEL_GAP_PX + countLabelWidth(t.count)
  end
  return w
end

-- Picks the tiles that fit the budget: from the front until one does not fit, and nothing
-- after it. The active window's tile must be visible, so when it would be cut off, tiles
-- are dropped from the start instead until it fits. Slots take no room.
local function layoutStrip(budget, tiles, notRunning)
  local items = {}
  for i, t in ipairs(tiles) do
    if i > 1 and workspaceLines and autoSort and not sameWorkspace(tiles[i - 1].w, t.w) then
      items[#items + 1] = { kind = "sep", ref = "sep:" .. t.w.id, width = separatorWidth() }
    end
    items[#items + 1] = { kind = "win", ref = t, width = windowTileWidth(t) }
  end
  if pinLine and #tiles > 0 and #notRunning > 0 then
    items[#items + 1] = { kind = "sep", ref = "sep", width = separatorWidth() }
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
  -- From the front, without the first winSkip windows, up to the first item that does not
  -- fit.
  local function packFrom(winSkip)
    local kept, used, winsSeen = {}, 0, 0
    for _, it in ipairs(items) do
      local hidden = false
      if it.kind == "win" then
        winsSeen = winsSeen + 1
        hidden = winsSeen <= winSkip
      elseif it.kind == "sep" then
        hidden = #kept == 0 -- everything before the line is skipped
      end
      if not hidden then
        if used + it.width > budget then
          break
        end
        used = used + it.width
        kept[#kept + 1] = it
      end
    end
    -- The tile after the line did not fit.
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
  -- Count tiles only, not the line and the slots.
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

-- layoutStrip, with room for a "+N" tile when something is hidden. Without room
-- for it next to at least one tile, the tiles win.
local function moreTileWidth(count)
  return itemSpacing + countLabelWidth(count)
end

local function layoutWithMore(budget, tiles, notRunning)
  local layout = layoutStrip(budget, tiles, notRunning)
  if layout.hidden == 0 then
    return layout
  end
  local room = moreTileWidth(#tiles + #notRunning)
  if budget - room < iconSize + itemSpacing then
    return layout
  end
  layout = layoutStrip(budget - room, tiles, notRunning)
  layout.used = layout.used + room
  layout.budget = budget
  local drawn = {}
  for _, it in ipairs(layout.kept) do
    if it.ref ~= nil then
      drawn[it.ref] = true
    end
  end
  layout.more = {}
  for _, t in ipairs(tiles) do
    if not drawn[t] then
      layout.more[#layout.more + 1] = { tile = t }
    end
  end
  for _, id in ipairs(notRunning) do
    if not drawn[id] then
      layout.more[#layout.more + 1] = { pin = id }
    end
  end
  return layout
end

local drawnTiles = {} -- the tiles as last drawn, { kind, ref }: "win" a tile, "pin" an id
local hiddenEntries = {} -- what the "+N" tile stands for, as last drawn

local function moreTileNode(count, vertical)
  return tileNode({
    key = "more:hidden",
    tooltip = showTooltips and trp("tooltip.hidden", count) or nil,
    onClick = function() toggleMenu("click") end,
  }, vertical, {
    ui.label({ ["text"] = "+" .. count, ["fontSize"] = COUNT_FONT_SIZE }),
  })
end

-- The slot that moves a window to an empty workspace. It follows the last window, and
-- its "+" only shows while a window is dragged onto it: until then the slot is as thin
-- as the others and cuts it off.
local function newWorkspaceNode(vertical)
  local empty = emptyWorkspaces[ownOutputName() or ""]
  if empty == nil or not dragWindows or not autoSort then
    return nil
  end
  local size = iconSize + itemSpacing
  return dropZoneNode("new", "new|" .. empty.id, vertical, WINDOW_DRAG_TYPE, {
    ui.row({
      ["width"] = vertical and TAIL_TILE_H or size,
      ["height"] = vertical and size or TAIL_TILE_H,
      ["align"] = "center",
      ["justify"] = "center",
    }, {
      ui.glyph({ ["name"] = "plus", ["size"] = math.floor(iconSize * 0.75), ["color"] = "primary" }),
    }),
  })
end

-- The drop slots of window tiles sit between columns: before the first tile of a
-- column and after the last column of a workspace. Where two workspaces meet there are
-- two, one on each side of the line.
local function windowSlots(kept, i)
  local w = kept[i].ref.w
  if not canDragWindow(w, 1) then
    return nil, nil
  end
  local function neighbour(k)
    local it = kept[k]
    if it == nil or it.kind ~= "win" or layoutSlot(it.ref.w) == nil
        or not sameWorkspace(it.ref.w, w) then
      return nil
    end
    return it.ref.w
  end
  local prev, nxt = neighbour(i - 1), neighbour(i + 1)
  return (prev == nil or prev.column ~= w.column) and "before|" .. w.id or nil,
    nxt == nil and "after|" .. w.id or nil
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
    -- The answer to a ping (onIpc); the next update() draws the strip again.
    children = { ui.label({ ["text"] = debugText }) }
    debugText = nil
    pingShown = true
  elseif status == "ready" then
    local notRunning = pinsNotRunning()
    local tiles = displayTiles()
    if #tiles + #notRunning == 0 and #windows > 0 then
      drawnTiles, hiddenEntries = {}, {}
      children = { ringFillNode(vertical) } -- all windows are elsewhere
    elseif #tiles + #notRunning == 0 then
      drawnTiles, hiddenEntries = {}, {}
      children = { ui.label({ ["text"] = tr("status.no_open_windows") }) }
    else
      local dotColor = dotColorToken()
      local layout = layoutWithMore(stripBudgetPx(), tiles, notRunning)
      children = {}
      local lastWin = 0
      for i, it in ipairs(layout.kept) do
        lastWin = it.kind == "win" and i or lastWin
      end
      -- After the line before the pins, so that it is apart from the last window's slot.
      local newAt = lastWin
      if lastWin > 0 and layout.kept[lastWin + 1] ~= nil and layout.kept[lastWin + 1].kind == "sep" then
        newAt = lastWin + 1
      end
      for i, it in ipairs(layout.kept) do
        if it.kind == "win" then
          local before, after = windowSlots(layout.kept, i)
          if before ~= nil then
            children[#children + 1] = dropZoneNode(#children + 1, before, vertical, WINDOW_DRAG_TYPE)
          end
          children[#children + 1] = windowTileNode(it.ref, dotColor, vertical)
          if after ~= nil then
            children[#children + 1] = dropZoneNode(#children + 1, after, vertical, WINDOW_DRAG_TYPE)
          end
        elseif it.kind == "sep" then
          children[#children + 1] = separatorNode(it.ref, dotColor, vertical)
        elseif it.kind == "pin" then
          children[#children + 1] = dropZoneNode(#children + 1, "before|" .. it.ref, vertical)
          children[#children + 1] = pinTileNode(it.ref, dotColor, vertical)
        else -- endzone
          children[#children + 1] = dropZoneNode(#children + 1, "end", vertical)
        end
        if i == newAt then
          children[#children + 1] = newWorkspaceNode(vertical)
        end
      end
      drawnTiles = {}
      for _, it in ipairs(layout.kept) do
        if it.kind == "win" or it.kind == "pin" then
          drawnTiles[#drawnTiles + 1] = it
        end
      end
      hiddenEntries = layout.more or {}
      if #hiddenEntries > 0 then
        children[#children + 1] = moreTileNode(#hiddenEntries, vertical)
      end
      if #children > 0 then
        children[#children + 1] = ringFillNode(vertical)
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
    children = { ui.label({ ["text"] = statusMessage }) }
  elseif status == "error" then
    children = { ui.row({ ["tooltip"] = errorMessage },
      { ui.label({ ["text"] = tr("status.compositor_error") }) }) }
  elseif status == "unsupported" then
    children = { ui.label({ ["text"] = tr("status.no_compositor_stream") }) }
  else
    children = { ui.label({ ["text"] = tr("status.waiting") }) }
  end
  -- No gap here: the tiles bring the spacing.
  barWidget.render(container({
    ["gap"] = 0,
    ["align"] = "center",
    [vertical and "minHeight" or "minWidth"] = minAlong,
    [vertical and "minWidth" or "minHeight"] = minAcross,
  }, children))
end

-- A window tile was dropped: its column is on the way to its new place, one
-- "column-move" per position. The strip shows the result at once and holds back the
-- snapshots of the steps in between; "ticks" gives up on it (update()).
local columnMove = nil
local COLUMN_MOVE_TICKS = 4

local function endColumnMove()
  if columnMove ~= nil then
    windows = columnMove.latest or windows
    workspaceActive = columnMove.active
    columnMove = nil
    render()
  end
end

local function sameOrder(a, b)
  if #a ~= #b then
    return false
  end
  for i, w in ipairs(a) do
    if b[i].id ~= w.id or b[i].workspace ~= w.workspace then
      return false
    end
  end
  return true
end

-- The tile under a resting pointer goes away without a hover event when its window
-- closes or is not shown any more; a middle-click would then act on that window.
local function dropStaleHover()
  if hoveredWindowId == nil then
    return
  end
  for _, w in ipairs(shownWindows()) do
    if w.id == hoveredWindowId then
      return
    end
  end
  hoveredWindowId = nil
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
    if columnMove ~= nil then
      fresh = sortForLayout(fresh)
      if not sameOrder(fresh, windows) then
        columnMove.latest = fresh -- a step on the way: the strip already shows the end
        return
      end
      columnMove = nil
    end
    -- Without the sort, the compositor's order stays: the last focused window first.
    if autoSort then
      windows = sortForLayout(fresh)
    else
      windows = fresh
    end
    -- Kept for the next start of this script, see seedWindowsFromState().
    if type(noctalia) == "table" and type(noctalia.state) == "table"
        and type(noctalia.state.set) == "function" then
      noctalia.state.set("lastWindows", windows)
    end
    dropStaleHover()
    status = "ready"
    render()
  elseif event == "workspaces" then
    if type(data) ~= "table" then
      return
    end
    local changed = readWorkspaces(data)
    if columnMove ~= nil then
      columnMove.active = workspaceActive
    end
    if type(noctalia.state) == "table" and type(noctalia.state.set) == "function" then
      noctalia.state.set("lastWorkspaces", data)
    end
    if changed and #windows > 0 then
      if autoSort then
        windows = sortForLayout(windows)
      end
      dropStaleHover()
      render()
    end
  elseif event == "reset" then
    -- The connection was lost. A new list follows by itself; the old one is outdated.
    columnMove = nil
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

-- A change of the settings or the bar starts this script again, and the first window
-- list takes a moment. The last one is kept in noctalia.state, which survives that (but
-- not a restart of Noctalia), so the bar never shows an empty strip in between.
local function seedWindowsFromState()
  if type(noctalia) ~= "table" or type(noctalia.state) ~= "table"
      or type(noctalia.state.get) ~= "function" then
    return
  end
  local workspaces = noctalia.state.get("lastWorkspaces")
  if type(workspaces) == "table" then
    readWorkspaces(workspaces)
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
        if pick.action == "launch" then
          openPin(id)
          continue
        end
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
  if columnMove ~= nil then
    columnMove.ticks = columnMove.ticks - 1
    if columnMove.ticks <= 0 then
      endColumnMove()
    end
  end
  local polled = polledState()
  if due or polled ~= lastPolledState then
    lastPolledState = polled
    render()
  end
end

function onMiddleClick()
  -- plugin.toml frees the button from the host's own middle-click action.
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

-- What the menu is about, as plain data: noctalia.state carries no functions. A window
-- comes with all windows of its app, for Close All. nil when nothing is under the
-- pointer.
local function menuTargetSnapshot(windowId, pinId)
  local positions = noctalia.state.get("positionApps") -- from positions.luau
  positions = type(positions) == "table" and positions or {}
  if windowId == nil and pinId ~= nil then
    return { pin = pinId, appId = pinId, title = pinId, pinned = true,
      positioned = positions[normalizeAppId(pinId)] == true,
      actions = desktopEntry(pinId).actions }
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
    for _, v in ipairs(windowsOfApp(app)) do
      ids[#ids + 1] = v.id
      peers[#peers + 1] = {
        id = v.id, title = displayName(v),
        minimized = v.minimized == true, minimizable = v.minimizable == true,
      }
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
    positioned = app ~= nil and positions[app] == true,
    appWindowIds = ids,
    -- A merged tile offers a minimise/restore row per window, like the stock
    -- menu; a single-window tile only its own.
    windows = (pinned and mergeMultiWindow and #peers > 1) and peers or nil,
    actions = desktopEntry(appId).actions,
  }
end

-- The menu of the "+N" tile: one row per hidden tile.
local function hiddenListTarget()
  local list = {}
  for _, entry in ipairs(hiddenEntries) do
    local w = entry.tile and entry.tile.w
    local appId = entry.pin or (type(w.app_id) == "string" and w.app_id) or ""
    list[#list + 1] = {
      id = w and tileWindowId(w.id) or nil,
      pin = entry.pin,
      title = w and displayName(w) or pinName(entry.pin),
      icon = iconPathFor(appId),
    }
  end
  return #list > 0 and { hidden = list } or nil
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
  local windowId, pinId, more = hoveredWindowId, hoveredPinId, hoveredMore
  if windowId ~= nil then
    pinId = nil
  elseif pinId == nil and not more and source == "ping" then
    windowId = windows[1] and windows[1].id
    pinId = windowId == nil and pinsNotRunning()[1] or nil
  end
  local key = windowId or (pinId and "pin:" .. pinId) or (more and "more") or nil
  local wasOpen = menuIsOpen()
  closeMenu()
  if wasOpen and (key == nil or key == openMenuKey) then
    noctalia.log("scrolling-taskbar: menu close via " .. tostring(source))
    return
  end
  local target
  if more then
    target = hiddenListTarget()
  else
    target = menuTargetSnapshot(windowId, pinId)
  end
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

-- The wheel over a window tile goes through the windows of its app, in the order they are
-- drawn, and focuses or restores the next one. One scroll gesture moves once.
function onScroll(axis, steps, startsGesture)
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
    -- In the order of the tiles; a merged one stands for all windows of its app.
    local app = normalizeAppId(appId)
    for _, tile in ipairs(displayTiles()) do
      local tw = tile.w
      if type(tw) == "table" and type(tw.app_id) == "string"
          and normalizeAppId(tw.app_id) == app then
        if tile.count >= 2 then
          for _, w in ipairs(windowsOfApp(app)) do
            peers[#peers + 1] = w.id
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
  -- A watched config path changed: pins, bar or settings.
  settingCache = {} -- the changed path may feed stripBudgetPx: re-read next render
  refreshAppearance()
  loadPinOrder()
  render()
end

-- Host callback: a pin was dropped on the slot "before|<id>" or "end". Shows the new order
-- right away, then saves it, and goes back when that fails.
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

-- Sends requests one after the other, each once the one before was accepted:
-- "column-move" acts on the focused column, so the order matters.
local function runActions(requests, onDone)
  local function send(i)
    local request = requests[i]
    if request == nil then
      onDone(true)
      return
    end
    local sent = noctalia.umbriel.action(request, function(ok, err)
      if ok then
        send(i + 1)
      else
        onDone(false, request.action, tostring(err))
      end
    end)
    if not sent then
      onDone(false, request.action, "no umbriel socket")
    end
  end
  send(1)
end

-- The columns of a window's workspace, in order.
local function columnsNextTo(w)
  local columns, seen = {}, {}
  for _, v in ipairs(windows) do
    if sameWorkspace(v, w) and layoutSlot(v) ~= nil and not seen[v.column] then
      seen[v.column] = true
      columns[#columns + 1] = v.column
    end
  end
  table.sort(columns)
  return columns
end

-- Host callback: a window tile was dropped on "before|<window>" or
-- "after|<window>". Its column moves there, to another workspace if need be.
function onWindowDrop(payload, value)
  dropGeneration = dropGeneration + 1
  local place, anchorId = parseDropValue(value)
  local w, anchor = windowById(payload), windowById(anchorId)
  if place == "new" then
    -- An empty workspace: like a window there, but without one.
    for output, empty in pairs(emptyWorkspaces) do
      if empty.id == anchorId then
        anchor = { id = "", workspace = empty.id, output = output, column = 0, row = 0 }
      end
    end
  end
  if w == nil or anchor == nil or layoutSlot(w) == nil or layoutSlot(anchor) == nil
      or columnMove ~= nil then
    render()
    return
  end
  local stays = sameWorkspace(w, anchor)
  local columns = columnsNextTo(anchor)
  local to = place == "new" and #columns + 1
    or table.find(columns, anchor.column) + (place == "after" and 1 or 0)
  local requests = {}
  if w.active ~= true then
    requests[1] = { action = "window-focus", window = w.id }
  end
  local from
  if stays then
    from = table.find(columns, w.column)
    table.remove(columns, from)
    if to > from then
      to = to - 1 -- its own column leaves the row first
    end
    if to == from then
      render()
      return
    end
  else
    local index = workspaceIndex[anchor.workspace]
    if index == nil then
      render()
      return
    end
    requests[#requests + 1] = {
      action = "column-move-to-workspace", workspace = index, output = anchor.output,
    }
    -- Umbriel puts it after the focused column over there, or at the end.
    local focused = windowById(workspaceFocus[anchor.workspace])
    if focused ~= nil and sameWorkspace(focused, anchor) and layoutSlot(focused) ~= nil then
      from = table.find(columns, focused.column) + 1
    else
      from = #columns + 1
    end
  end
  for _ = 1, math.abs(to - from) do
    requests[#requests + 1] = { action = to < from and "column-move-left" or "column-move-right" }
  end

  -- Show the result right away.
  local position = {}
  for i, column in ipairs(columns) do
    position[column] = i < to and i or i + 1
  end
  local moved = {}
  for i, v in ipairs(windows) do
    local copy = table.clone(v)
    copy.active = v.id == w.id
    if layoutSlot(v) ~= nil then
      if sameWorkspace(v, w) and v.column == w.column then
        copy.workspace, copy.output, copy.column = anchor.workspace, anchor.output, to
      elseif sameWorkspace(v, anchor) then
        copy.column = position[v.column]
      end
    end
    moved[i] = copy
  end
  columnMove = { ticks = COLUMN_MOVE_TICKS, latest = windows, active = workspaceActive }
  if not stays then
    -- Umbriel shows the workspace the column goes to.
    local active = {}
    for _, v in ipairs(windows) do
      if v.output ~= anchor.output then
        active[v.workspace] = workspaceActive[v.workspace]
      end
    end
    active[anchor.workspace] = true
    workspaceActive = active
  end
  windows = sortForLayout(moved)
  render()

  runActions(requests, function(ok, action, err)
    if ok then
      if columnMove ~= nil then
        columnMove.ticks = COLUMN_MOVE_TICKS -- the last snapshot may still be on its way
      end
      return
    end
    if type(noctalia.log) == "function" then
      noctalia.log("scrolling-taskbar: " .. action .. " for " .. w.id .. " failed: " .. err)
    end
    endColumnMove()
    showFailure(tr("status.action_rejected", { action = action, app = displayName(w) }))
  end)
end

-- "focus <n>": the n-th icon from the left, for a keybind. A window gets the focus, an
-- icon with a count goes on to its next window when it has the focus already, and a
-- pinned app opens.
local function focusTile(n)
  local it = drawnTiles[n]
  if it == nil then
    return
  end
  closeMenu()
  if it.kind == "pin" then
    openPin(it.ref)
    return
  end
  local tile = it.ref
  local id = tile.activeId or tile.w.id
  if tile.count > 1 and tile.activeId ~= nil then
    local list = windowsOfApp(normalizeAppId(tile.w.app_id))
    for i, w in ipairs(list) do
      if w.id == tile.activeId then
        id = list[i % #list + 1].id
      end
    end
  end
  windowAction("window-focus", id)
end

function onIpc(event, payload)
  if event == "focus" then
    focusTile(tonumber(payload))
    return
  end
  -- Test hook: noctalia msg plugin 0rz0rz0rz/scrolling-taskbar:taskbar all ping [text]
  if event == "ping" then
    local extra = ""
    if payload == "color" then
      -- "color": the color of the dot.
      local hex = nil
      if type(noctalia) == "table" and type(noctalia.getColor) == "function" then
        hex = noctalia.getColor("primary")
      end
      extra = " primary=" .. tostring(hex)
      if type(noctalia) == "table" and type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: palette primary=" .. tostring(hex))
      end
    elseif payload == "budget" then
      -- "budget": the width of the strip and how many tiles fit.
      local layout = layoutWithMore(stripBudgetPx(), displayTiles(), pinsNotRunning())
      if type(noctalia) == "table" and type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: budget=" .. tostring(layout.budget)
          .. " shown=" .. tostring(layout.shown) .. " hidden=" .. tostring(layout.hidden)
          .. " used=" .. tostring(layout.used))
      end
      extra = " budget=" .. tostring(layout.budget) .. " shown=" .. tostring(layout.shown)
    elseif payload == "pins" then
      -- "pins": the order of the pins.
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
      -- "hover": the tile under the pointer.
      local w = hoveredWindowId ~= nil and windowById(hoveredWindowId) or nil
      if type(noctalia) == "table" and type(noctalia.log) == "function" then
        noctalia.log("scrolling-taskbar: hover="
          .. (w and (tostring(w.id) .. " " .. tostring(w.app_id) .. " " .. tostring(displayName(w)))
            or hoveredPinId and "pin " .. hoveredPinId or hoveredMore and "more" or "-"))
      end
      extra = " hover=" .. tostring(hoveredWindowId or "-")
    else
      -- "movewindow <id> <slot>" and "drop <pin> <slot>": a drag without the pointer.
      local win, winSlot = string.match(payload or "", "^movewindow (%S+) (%S+)$")
      if win ~= nil then
        onWindowDrop(win, winSlot)
        return
      end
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
  -- The host closes it too, but later: a restarted script would overlap with it.
  if subscriptionId ~= nil and type(noctalia) == "table"
      and type(noctalia.compositor) == "table"
      and type(noctalia.compositor.unsubscribe) == "function" then
    pcall(noctalia.compositor.unsubscribe, subscriptionId)
  end
  subscriptionId = nil
end