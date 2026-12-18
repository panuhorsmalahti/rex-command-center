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
-- When you resize the list, the script saves its width in width_file, and
-- each move gives the list that width again.
--
-- With tab=WINDOW, the script moves the list into that tab first, then shows
-- the tab, and exits. A click on a PR uses this, so that you never see the
-- tab without the list.

local OWN = rex.args.block or rex.block_id
-- rex do gives follow=false to Lua as the boolean false.
local FOLLOW = rex.args.follow ~= false and rex.args.follow ~= "false"
local WIDTH_FILE = rex.args.width_file
-- The share of the target pane that your work keeps when the width of the
-- list is not known. The list gets the other 38%.
local DEFAULT_RATIO = 0.62
-- A change of the width of the list smaller than this (a share of the tab)
-- is not a resize.
local MIN_RESIZE = 1e-4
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
-- it), and its rectangle. Only the tiled layout counts.
local function right_edge(w, except)
  local tiled
  for _, layer in ipairs(w and w.layers or {}) do
    if layer.kind == "tiled" then tiled = layer end
  end
  local best, best_rect, best_right, best_top
  local function walk(node)
    if type(node) ~= "table" then return end
    if node.block_id and node.block_id ~= except then
      local r = node.rect or { 0, 0, 0, 0 }
      local right = r[1] + r[3]
      if not best or right > best_right + 1e-9 or (math.abs(right - best_right) < 1e-9 and r[2] < best_top) then
        best, best_rect, best_right, best_top = node.block_id, r, right, r[2]
      end
    end
    if node.split then
      walk(node.split.before)
      walk(node.split.after)
    end
  end
  walk(tiled and tiled.layout)
  return best, best_rect
end

-- The rectangle of a block in the tiled layout of a tab, as fractions of the
-- tab, or nil.
local function rect_of(w, id)
  local found
  local function walk(node)
    if type(node) ~= "table" or found then return end
    if node.block_id == id then found = node.rect return end
    if node.split then
      walk(node.split.before)
      walk(node.split.after)
    end
  end
  for _, layer in ipairs(w and w.layers or {}) do
    if layer.kind == "tiled" then walk(layer.layout) end
  end
  return found
end

-- The width of the list as a share of the width of its tab, or nil when the
-- list does not share the width of its tab with a pane, or its tab is zoomed.
--
-- The width is a share and not columns because Rex keeps the last size of a
-- terminal that no app shows. A pane of a tab that you do not see often has
-- the columns that it had beside the list. The rectangles of the layout are
-- always right, and the tabs of a session all have the same size.
local function share_of(w)
  if not w or w.zoomed_block_id then return nil end
  local r = rect_of(w, OWN)
  local share = r and tonumber(r[3])
  if not share or share <= 0 or share >= 0.999 then return nil end
  return share
end

-- The width that you gave the list, as a share of its tab, or nil.
local function remembered_share()
  if not WIDTH_FILE then return nil end
  local f = io.open(WIDTH_FILE, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  local ok, v = pcall(rex.json.decode, text or "")
  local share = ok and type(v) == "table" and tonumber(v.share) or nil
  if share and share > 0 and share < 1 then return share end
  return nil
end

local function remember_share(share)
  if not WIDTH_FILE then return end
  local f = io.open(WIDTH_FILE, "w")
  if not f then return end
  f:write(rex.json.encode({ share = tonumber(string.format("%.4f", share)) }))
  f:close()
end

-- The split ratio that gives the list `share` of the tab, beside a pane that
-- has `anchor_share` of the tab. Your work keeps from 25% to 90% of the pane.
local function split_ratio(share, anchor_share)
  if not share or not anchor_share or anchor_share <= 0 then return DEFAULT_RATIO end
  local r = 1 - share / anchor_share
  if r < 0.25 then r = 0.25 elseif r > 0.9 then r = 0.9 end
  return tonumber(string.format("%.3f", r))
end

-- The blocks of a tab, in one string. When it is the same, nobody opened or
-- closed a pane in the tab.
local function shape_of(w)
  local ids = blocks_of(w)
  table.sort(ids)
  return table.concat(ids, " ")
end

-- The tab of the list, the blocks of that tab, and the width of the list, at
-- the last look. When only the width changed since then, you resized the
-- list. A move to another tab, a new pane or a closed pane is not a resize.
local seen = {}

local function note_width(mine)
  if not mine then return end
  local share, shape = share_of(mine), shape_of(mine)
  if seen.window_id == mine.window_id and seen.shape == shape and share and seen.share
    and math.abs(share - seen.share) > MIN_RESIZE then
    remember_share(share)
  end
  seen = { window_id = mine.window_id, shape = shape, share = share }
end

-- Move the list to the right edge of the tab `target`. Then give the focus to
-- the pane that had it in that tab: when the list had the focus, the move
-- takes the focus with the list.
local function move_into(session_id, mine, target)
  local anchor, anchor_rect = right_edge(target, OWN)
  if not anchor then return false end
  local moved = rex.call("session.move_block", {
    session_id = session_id,
    block_id = OWN,
    anchor_block_id = anchor,
    direction = "horizontal",
    side = "after",
    ratio = split_ratio(remembered_share() or share_of(mine), anchor_rect and tonumber(anchor_rect[3])),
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
  local view, mine, active = where(ctx.session_id)
  -- A resize just before the switch, that session_view_changed did not
  -- look at yet, counts.
  note_width(mine)
  if FOLLOW and view and mine and active and mine ~= active then move_into(ctx.session_id, mine, active) end
  emit({ type = "tab", window_id = ev.window_id })
end)

-- When the last of your panes in a tab exits, the list is alone in the tab,
-- and it keeps the tab open. Without the list, Rex closes the tab. So the
-- list takes you to the tab you were in before, or else to the tab beside it.
-- The list follows you, and Rex closes the empty tab. This happens only when
-- you are in that tab. In other cases, the list follows you already.
local pending
local leaving = false

local function leave_if_alone(session_id, view, mine)
  if leaving then return end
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

rex.on("session_view_changed", function(ctx)
  -- A burst of changes, such as a drag of the border of the list: look one
  -- time, after the burst.
  if pending then pending:cancel() end
  local session_id = ctx.session_id
  pending = rex.after(0.2, function()
    local view, mine = where(session_id)
    note_width(mine)
    if FOLLOW then leave_if_alone(session_id, view, mine) end
  end)
end)

-- The list as it is now. A resize after this is a change from it. With no
-- saved width (a new install, or the file of an older version, which saved
-- columns), the width that the list has now is the width to keep.
do
  local session_id = own_session()
  if session_id then
    local _, mine = where(session_id)
    note_width(mine)
    if not remembered_share() and seen.share then remember_share(seen.share) end
  end
end

emit({ type = "ready" })
