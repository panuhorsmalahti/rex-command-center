-- follow.lua: keep the list in the tab that you are in.
--
-- command-center.js runs this script while the list runs:
--
--   rex do -s BLOCK lib/follow.lua block=BLOCK width_file=PATH follow=true
--
-- The script stays connected to the Rex server. So it moves the list some
-- milliseconds after a tab switch, and it does not start a new process for
-- each API call. For each tab switch, it prints one line of JSON, so that the
-- list can select the PR of the new tab.
--
-- With tab=WINDOW, the script moves the list into that tab first, then shows
-- the tab, and exits. A click on a PR uses this, so that you never see the
-- tab without the list.

local TERMINAL = "com.superlogical.terminal"
local OWN = rex.args.block or rex.block_id
-- rex do gives follow=false to Lua as the boolean false.
local FOLLOW = rex.args.follow ~= false and rex.args.follow ~= "false"
local WIDTH_FILE = rex.args.width_file
-- The share of the target pane that your work keeps when the width of the
-- list is not known. The list gets the other 38%.
local DEFAULT_RATIO = 0.62
-- After the list takes you out of a tab where it is alone, it waits this long
-- before it does that again.
local LEAVE_COOLDOWN = 1.0

local function emit(t)
  print(rex.json.encode(t))
end

-- All blocks of the layers of a tab.
local function blocks_of(w)
  local out = {}
  for _, layer in ipairs(w and w.layers or {}) do
    for _, b in ipairs(layer.blocks or {}) do out[#out + 1] = b.block_id end
  end
  return out
end

local function has(list, x)
  for _, v in ipairs(list) do if v == x then return true end end
  return false
end

-- The tab of the list, the active tab, and the session view.
local function where(session_id)
  local view = rex.session.view({ session_id = session_id })
  if not view then return nil end
  local mine, active
  for _, w in ipairs(view.windows or {}) do
    if has(blocks_of(w), OWN) then mine = w end
    if w.window_id == view.active_window_id then active = w end
  end
  return view, mine, active
end

-- The block at the right edge of a tab (the top one, if more than one touches
-- it). Only the tiled layout counts.
local function right_edge(w, except)
  local tiled
  for _, layer in ipairs(w and w.layers or {}) do
    if layer.kind == "tiled" then tiled = layer end
  end
  local best, best_right, best_top
  local function walk(node)
    if type(node) ~= "table" then return end
    if node.block_id and node.block_id ~= except then
      local r = node.rect or { 0, 0, 0, 0 }
      local right = r[1] + r[3]
      if not best or right > best_right + 1e-9 or (math.abs(right - best_right) < 1e-9 and r[2] < best_top) then
        best, best_right, best_top = node.block_id, right, r[2]
      end
    end
    if node.split then
      walk(node.split.before)
      walk(node.split.after)
    end
  end
  walk(tiled and tiled.layout)
  return best
end

-- The width that you gave the list, in columns, or nil.
local function remembered_width()
  if not WIDTH_FILE then return nil end
  local f = io.open(WIDTH_FILE, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  local ok, v = pcall(rex.json.decode, text or "")
  return ok and type(v) == "table" and tonumber(v.width) or nil
end

-- The split ratio that gives the list its width. Your work keeps from 25% to
-- 80% of the pane.
local function split_ratio(list_cols, target_cols)
  if not list_cols or not target_cols or target_cols <= 0 then return DEFAULT_RATIO end
  local r = 1 - list_cols / target_cols
  if r < 0.25 then r = 0.25 elseif r > 0.8 then r = 0.8 end
  return tonumber(string.format("%.3f", r))
end

-- Move the list to the right edge of the tab `target`. Then give the focus to
-- the pane that had it in that tab: when the list had the focus, the move
-- takes the focus with the list.
local function move_into(session_id, mine, target)
  local anchor = right_edge(target, OWN)
  if not anchor then return false end
  local size = rex.block.call(TERMINAL, "size", { session_id = session_id, block_id = anchor })
  local moved = rex.call("session.move_block", {
    session_id = session_id,
    block_id = OWN,
    anchor_block_id = anchor,
    direction = "horizontal",
    side = "after",
    ratio = split_ratio(remembered_width(), size and size.columns),
  })
  if not moved then return false end
  local back = target.focused_block_id
  if mine.focused_block_id == OWN and back and back ~= OWN then
    rex.call("session.focus_block", { session_id = session_id, block_id = back })
  end
  return true
end

-- The block keeps its ID when its tab moves to another session, so ask for
-- its session each time.
local function own_session()
  local list = rex.call("session.list", {}) or {}
  for _, s in ipairs(list.sessions or {}) do
    local view = rex.session.view({ session_id = s.session_id })
    for _, w in ipairs(view and view.windows or {}) do
      if has(blocks_of(w), OWN) then return s.session_id end
    end
  end
  return nil
end

-- tab=WINDOW: move the list into the tab, show the tab, and exit.
if rex.args.tab then
  local session_id = own_session()
  local target_id = rex.args.tab
  if not session_id then rex.stop(1) return end
  local view, mine = where(session_id)
  local target
  for _, w in ipairs(view and view.windows or {}) do
    if w.window_id == target_id then target = w end
  end
  if not target then rex.stop(1) return end
  if FOLLOW and mine and mine ~= target then move_into(session_id, mine, target) end
  -- The move can make the tab active already. This makes sure of it.
  rex.call("session.focus_window", { session_id = session_id, window_id = target_id })
  return
end

-- The tabs you were in, most recent last.
local visited = {}

local function note_visit(id)
  for i = #visited, 1, -1 do
    if visited[i] == id then table.remove(visited, i) end
  end
  visited[#visited + 1] = id
end

rex.on("active_window_changed", function(ctx, ev)
  note_visit(ev.window_id)
  if FOLLOW then
    local view, mine, active = where(ctx.session_id)
    if view and mine and active and mine ~= active then move_into(ctx.session_id, mine, active) end
  end
  emit({ type = "tab", window_id = ev.window_id })
end)

-- When the last of your panes in a tab exits, the list is alone in the tab,
-- and it keeps the tab open. Without the list, Rex closes the tab. So the
-- list takes you to the tab you were in before, or else to the tab beside it.
-- The list follows you, and Rex closes the empty tab. This happens only when
-- you are in that tab. In other cases, the list follows you already.
local pending
local leaving = false

local function leave_if_alone(session_id)
  if leaving then return end
  local view, mine = where(session_id)
  if not view or not mine or #blocks_of(mine) ~= 1 or view.active_window_id ~= mine.window_id then return end
  local others, at = {}, nil
  for i, w in ipairs(view.windows or {}) do
    if w == mine then at = i else others[w.window_id] = true end
  end
  local next_id
  for i = #visited, 1, -1 do
    if others[visited[i]] then next_id = visited[i] break end
  end
  local before, after = view.windows[at - 1], view.windows[at + 1]
  next_id = next_id or (before and before.window_id) or (after and after.window_id)
  if not next_id then return end
  leaving = true
  rex.after(LEAVE_COOLDOWN, function() leaving = false end)
  rex.call("session.focus_window", { session_id = session_id, window_id = next_id })
end

if FOLLOW then
  rex.on("session_view_changed", function(ctx)
    -- A burst of changes: look one time, after the burst.
    if pending then pending:cancel() end
    local session_id = ctx.session_id
    pending = rex.after(0.2, function() leave_if_alone(session_id) end)
  end)
end

emit({ type = "ready" })
