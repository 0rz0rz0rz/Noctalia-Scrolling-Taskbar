--!nonstrict
-- Remembers which app was left of which, and moves a newly opened window back to its
-- place: the setting remember_positions. A service, so it runs once for all bars.
--
-- What is kept is one fact per pair of apps, "a was left of b", as last seen on a common
-- workspace. A place among the windows that happen to be open follows from that, and a
-- move on one workspace says nothing about apps that are not there.
--
--   learning   onSnapshot() compares each window list with the one before: a window that
--              was moved updates the pairs of its app. Apps that meet for the first time
--              are noted as they stand; opening and closing change nothing else.
--   placing    a new window goes into `queue`; work() moves its column step by step and
--              looks at the next window list after each step
--
-- Umbriel only moves the focused column. A window that opens in the background therefore
-- stays where it is: it would have to take the focus first.
if type(noctalia) ~= "table" then
  return
end
if noctalia.getConfig("remember_positions") ~= true then
  noctalia.state.set("positionApps", false) -- no "Forget position" in the menu
  return
end

local FILE = "positions.json"
local MAX_APPS = 80 -- the app that has not been opened for the longest time goes first
-- In ticks of update(), 250 ms each.
local NEW_TICKS = 8 -- how long a window counts as just opened
local STEP_TICKS = 6 -- how long to wait for one step

local before = {} -- app -> { other app = true }: seen left of it
local apps = {} -- every app in `before`, the last opened one at the end
local forgotten = {} -- app -> true until it opens again: "Forget position"

local current = {} -- the latest window list
local last = nil -- the layout learnMoves() compares with, nil = start over
local seen = nil -- window id -> true, nil before the first list
local newWindows = {} -- window id -> ticks left
local undecided = {} -- new windows, until it is clear who got the focus
local queue = {} -- ids of windows to move to their place
local job = nil -- the one being moved: { id, ticks, from, focusing }
local returnTo = nil -- the window to focus again after the queue

local function log(text)
  noctalia.log("scrolling-taskbar: positions: " .. text)
end

-- The same form of an app id as normalizeAppId in taskbar.luau.
local function appOf(w)
  if type(w.app_id) ~= "string" or w.app_id == "" then
    return nil
  end
  local s = string.lower(w.app_id)
  s = string.gsub(s, "^%.", "")
  s = string.gsub(s, "%-wrapped$", "")
  return s
end

-- In a column of the scrolling layout. Floating and minimized windows are not.
local function hasColumn(w)
  return w.floating ~= true and w.minimized ~= true and type(w.column) == "number"
    and type(w.row) == "number" and w.column >= 0 and w.row >= 0
end

-- The file ------------------------------------------------------------------------------

local function filePath()
  local ok, dir = pcall(noctalia.pluginDataDir)
  return ok and type(dir) == "string" and dir ~= "" and dir .. "/" .. FILE or nil
end

local function publish()
  local known = {}
  for _, app in ipairs(apps) do
    known[app] = true
  end
  noctalia.state.set("positionApps", known)
end

local function save()
  publish()
  local path = filePath()
  if path == nil then
    return
  end
  local data = { apps = apps, before = {}, forgotten = {} }
  for app, others in pairs(before) do
    local list = {}
    for other in pairs(others) do
      list[#list + 1] = other
    end
    if #list > 0 then
      table.sort(list)
      data.before[app] = list
    end
  end
  for app in pairs(forgotten) do
    data.forgotten[#data.forgotten + 1] = app
  end
  local ok, encoded = pcall(noctalia.json.encode, data)
  if not ok or type(encoded) ~= "string" or noctalia.writeFile(path, encoded) ~= true then
    log("could not write " .. FILE)
  end
end

local function strings(list)
  local out = {}
  for _, s in ipairs(type(list) == "table" and list or {}) do
    if type(s) == "string" and s ~= "" then
      out[#out + 1] = s
    end
  end
  return out
end

local function load()
  local path = filePath()
  local raw = path ~= nil and noctalia.readFile(path) or nil
  if type(raw) ~= "string" or raw == "" then
    return
  end
  local ok, data = pcall(noctalia.json.decode, raw)
  if not ok or type(data) ~= "table" then
    log(FILE .. " is not readable, starting over")
    return
  end
  apps = strings(data.apps)
  for _, app in ipairs(apps) do
    before[app] = {}
  end
  for app, others in pairs(type(data.before) == "table" and data.before or {}) do
    for _, other in ipairs(strings(others)) do
      if before[app] ~= nil and before[other] ~= nil then
        before[app][other] = true
      end
    end
  end
  for _, app in ipairs(strings(data.forgotten)) do
    forgotten[app] = true
  end
end

-- What is remembered --------------------------------------------------------------------

local function dropApp(app)
  before[app] = nil
  for _, others in pairs(before) do
    others[app] = nil
  end
  local i = table.find(apps, app)
  if i ~= nil then
    table.remove(apps, i)
  end
end

local function addApp(app)
  if before[app] == nil then
    before[app] = {}
    apps[#apps + 1] = app
    if #apps > MAX_APPS then
      dropApp(apps[1])
    end
  end
end

-- Notes the pairs of a workspace, `order` being its apps from left to right. With `moved`
-- the pairs of these apps, else only pairs that are not known yet. True when it changed
-- something.
local function learn(order, moved)
  local changed = false
  for i, a in ipairs(order) do
    for j = i + 1, #order do
      local b = order[j]
      if not forgotten[a] and not forgotten[b] then
        addApp(a)
        addApp(b)
        local kept = before[a] ~= nil and before[b] ~= nil -- not dropped by MAX_APPS
        local known = kept and (before[a][b] or before[b][a])
        if kept and not before[a][b] and (not known or moved ~= nil and (moved[a] or moved[b])) then
          before[a][b] = true
          before[b][a] = nil
          changed = true
        end
      end
    end
  end
  return changed
end

-- The layout ----------------------------------------------------------------------------

-- The workspaces of a window list: { windows, columns, order, ids }. `columns` is a list
-- of lists of windows, `order` has each app once, at its leftmost window.
local function readLayout(list)
  local spaces = {}
  for _, w in ipairs(list) do
    if hasColumn(w) and appOf(w) ~= nil then
      local key = tostring(w.output) .. "\n" .. tostring(w.workspace)
      spaces[key] = spaces[key] or { windows = {}, columns = {}, order = {}, ids = {} }
      table.insert(spaces[key].windows, w)
      spaces[key].ids[w.id] = true
    end
  end
  for _, space in pairs(spaces) do
    table.sort(space.windows, function(a, b)
      if a.column ~= b.column then
        return a.column < b.column
      end
      return a.row < b.row
    end)
    local column = nil
    for _, w in ipairs(space.windows) do
      if w.column ~= column then
        column = w.column
        table.insert(space.columns, {})
      end
      table.insert(space.columns[#space.columns], w)
      if table.find(space.order, appOf(w)) == nil then
        table.insert(space.order, appOf(w))
      end
    end
  end
  return spaces
end

local function activeWindow(list)
  for _, w in ipairs(list) do
    if w.active == true then
      return w
    end
  end
  return nil
end

-- The workspace a window is in and the number of its column there.
local function findColumn(spaces, id)
  for _, space in pairs(spaces) do
    if space.ids[id] then
      for i, column in ipairs(space.columns) do
        for _, w in ipairs(column) do
          if w.id == id then
            return space, i
          end
        end
      end
    end
  end
  return nil, nil
end

local function without(order, app)
  local out = {}
  for _, a in ipairs(order) do
    if a ~= app then
      out[#out + 1] = a
    end
  end
  return table.concat(out, "\n")
end

local function isWithin(a, b)
  for id in pairs(a) do
    if not b[id] then
      return false
    end
  end
  return true
end

-- The apps that were moved since the layout before: in a workspace with the same windows,
-- or together with the active window from another workspace.
local function movedApps(old, spaces, key, active)
  local space, was = spaces[key], old[key]
  if was ~= nil and isWithin(was.ids, space.ids) and isWithin(space.ids, was.ids) then
    if table.concat(was.order, "\n") == table.concat(space.order, "\n") then
      return nil
    end
    -- The moved column has the focus. If that does not explain it, take all as they are.
    local app = active ~= nil and space.ids[active.id] and appOf(active)
    if app and without(was.order, app) == without(space.order, app) then
      return { [app] = true }
    end
    local all = {}
    for _, a in ipairs(space.order) do
      all[a] = true
    end
    return all
  end
  if active == nil or not space.ids[active.id] or (was ~= nil and was.ids[active.id])
      or findColumn(old, active.id) == nil then
    return nil
  end
  local moved = {}
  local _, own = findColumn(spaces, active.id)
  for i, column in ipairs(space.columns) do
    for _, w in ipairs(column) do
      if i == own then
        moved[appOf(w)] = true
      elseif was == nil or not was.ids[w.id] then
        return nil -- more came along: a monitor was unplugged, for example
      end
    end
  end
  return moved
end

local function learnMoves(old, spaces)
  local changed = false
  local active = activeWindow(current)
  for key, space in pairs(spaces) do
    local moved = movedApps(old, spaces, key, active)
    if moved ~= nil then
      local count = 0
      for _ in pairs(moved) do
        count = count + 1
      end
      if count == 1 and forgotten[next(moved)] then
        forgotten[next(moved)] = nil -- moved by hand: remember it again
        changed = true
      end
      changed = learn(space.order, moved) or changed
    end
  end
  return changed
end

-- Placing -------------------------------------------------------------------------------

-- The column number a window should have: the one that agrees with the most pairs, and of
-- these the nearest to where it is.
local function bestColumn(space, own, app)
  local others, counted = {}, { [app] = true }
  for i, column in ipairs(space.columns) do
    if i ~= own then
      local list = {}
      for _, w in ipairs(column) do
        local other = appOf(w)
        if not counted[other] then
          counted[other] = true -- an app is where its leftmost window is
          list[#list + 1] = other
        end
      end
      others[#others + 1] = list
    end
  end
  local best, bestCost = own, math.huge
  for k = 1, #others + 1 do
    local cost = 0
    for i, list in ipairs(others) do
      for _, other in ipairs(list) do
        local wrong
        if i < k then
          wrong = before[app] ~= nil and before[app][other]
        else
          wrong = before[other] ~= nil and before[other][app]
        end
        cost = cost + (wrong and 1 or 0)
      end
    end
    if cost < bestCost or cost == bestCost and math.abs(k - own) < math.abs(best - own) then
      best, bestCost = k, cost
    end
  end
  return best
end

local function send(request)
  local sender = job
  local function failed(why)
    log(request.action .. " " .. why)
    if job == sender then
      job = nil
    end
  end
  local sent = noctalia.umbriel.action(request, function(ok, err)
    if not ok then
      failed("rejected: " .. tostring(err))
    end
  end)
  if not sent then
    failed("not sent: no umbriel socket")
  end
end

-- Takes the next step of the queue. Called for every window list, so nothing here may
-- count on a step having arrived.
local function work()
  while true do
    local active = activeWindow(current)
    if job == nil then
      local id = table.remove(queue, 1)
      if id == nil then
        if returnTo ~= nil and active ~= nil and active.id ~= returnTo and newWindows[active.id] then
          send({ action = "window-focus", window = returnTo })
        end
        returnTo = nil
        return
      end
      job = { id = id, ticks = STEP_TICKS }
    end

    local space, own = findColumn(readLayout(current), job.id)
    if space == nil or #space.columns[own] > 1 then
      job = nil -- closed, or stacked by now
      continue
    end
    if active == nil or active.id ~= job.id then
      if job.from ~= nil or active == nil or not newWindows[active.id] then
        job = nil -- the user went on to another window
        continue
      end
      if job.focusing then
        return
      end
    end
    if job.from == own then
      return -- the last step has not arrived yet
    end
    local app = appOf(space.columns[own][1])
    local to = bestColumn(space, own, app)
    if to == own then
      job = nil
      continue
    end
    if active.id ~= job.id then
      -- It lost the focus to a window that opened right after it.
      returnTo = returnTo or active.id
      job.focusing = true
      send({ action = "window-focus", window = job.id })
      return
    end
    job.from, job.ticks = own, STEP_TICKS
    if to == 1 then
      send({ action = "column-move-to-first" })
    elseif to == #space.columns then
      send({ action = "column-move-to-last" })
    else
      send({ action = to < own and "column-move-left" or "column-move-right" })
    end
    return
  end
end

-- A window opened: it goes to the place of its app, unless the app had a window already.
-- `wasOpen` has the apps of the windows that are not new.
local function onOpened(w, wasOpen)
  local app = appOf(w)
  if w.floating == true or w.fullscreen == true or not hasColumn(w)
      or type(w.parent) == "string" and w.parent ~= "" then
    return
  end
  if wasOpen[app] then
    return
  end
  wasOpen[app] = true
  if forgotten[app] then
    forgotten[app] = nil
    save()
    return
  end
  local i = table.find(apps, app)
  if i == nil then
    return -- never seen: it stays, and is noted there
  end
  table.remove(apps, i)
  apps[#apps + 1] = app
  undecided[w.id] = true
end

local function onSnapshot(list)
  current = {}
  local present = {}
  for _, w in ipairs(list) do
    if type(w) == "table" and type(w.id) == "string" then
      current[#current + 1] = w
      present[w.id] = true
    end
  end
  local first = seen == nil
  seen = seen or {}
  local opened = {}
  for id in pairs(seen) do
    seen[id] = present[id]
  end
  for _, w in ipairs(current) do
    if not seen[w.id] and (first or appOf(w) ~= nil) then
      seen[w.id] = true
      if not first then
        newWindows[w.id] = NEW_TICKS
        opened[#opened + 1] = w
      end
    end
  end
  local wasOpen = {}
  for _, w in ipairs(current) do
    if appOf(w) ~= nil and table.find(opened, w) == nil then
      wasOpen[appOf(w)] = true
    end
  end
  for _, w in ipairs(opened) do
    onOpened(w, wasOpen)
  end
  local active = activeWindow(current)
  if active ~= nil then
    -- The focus is on a new window: they all opened in front. Else in the background.
    for _, w in ipairs(current) do
      if undecided[w.id] and newWindows[active.id] then
        queue[#queue + 1] = w.id
      end
    end
    undecided = {}
  end
  if job ~= nil or #queue > 0 then
    last = nil -- our own steps are not moves of the user
    work()
    if job ~= nil then
      return
    end
  end
  local spaces = readLayout(current)
  local changed = last ~= nil and learnMoves(last, spaces)
  if next(undecided) == nil then
    for _, space in pairs(spaces) do
      changed = learn(space.order) or changed
    end
  end
  last = spaces
  if changed then
    save()
  end
end

-- Host callback, every 250 ms.
function update()
  for id, ticks in pairs(newWindows) do
    newWindows[id] = ticks > 1 and ticks - 1 or nil
    if newWindows[id] == nil then
      undecided[id] = nil
    end
  end
  if job ~= nil then
    job.ticks = job.ticks - 1
    if job.ticks <= 0 then
      job = nil
    end
  end
  if job == nil and (#queue > 0 or returnTo ~= nil) then
    work()
  end
  if job == nil and last == nil and seen ~= nil then
    onSnapshot(current) -- a step got lost or was refused
  end
end

load()
publish()
noctalia.state.watch("forgetPosition", function(app)
  if type(app) == "string" and app ~= "" then
    dropApp(app)
    forgotten[app] = true
    save()
    noctalia.state.set("forgetPosition", false)
  end
end)
noctalia.compositor.subscribe({ events = { "windows" } }, function(event, data)
  if event == "windows" and type(data) == "table" then
    onSnapshot(data)
  elseif event == "reset" then
    -- The connection was lost: what is open afterwards is not new.
    seen, last, job, returnTo = nil, nil, nil, nil
    queue, undecided, newWindows = {}, {}, {}
  end
end)
