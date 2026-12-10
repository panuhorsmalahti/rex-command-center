-- snapshot.lua: print every session, tab and pane of the Rex server as one
-- line of JSON. command-center.js runs this with `rex do`, so that one process
-- reads everything, not one `rex` command for each pane.
--
-- For each terminal pane it prints the folder and process ID of the program
-- in front, the agent that runs there (if any), its title, its width in
-- columns, and its place in the tab.

local TERMINAL = "com.superlogical.terminal"

-- Program names that count as agents.
local AGENTS = {
  claude = true, codex = true, gemini = true, opencode = true, aider = true,
  amp = true, goose = true, ["cursor-agent"] = true, copilot = true,
  crush = true, qwen = true, droid = true, ["kiro-cli"] = true,
}

-- Names of apps in Program Status records (OSC 7501), as agent names.
local AGENT_APPS = { ["claude-code"] = "claude", ["codex-cli"] = "codex", ["gemini-cli"] = "gemini" }

local function base_name(p)
  local last = ""
  for part in tostring(p or ""):gmatch("[^/\\]+") do last = part end
  return last
end

local function call(session_id, block_id, method)
  return rex.block.call(TERMINAL, method, { session_id = session_id, block_id = block_id })
end

-- The agent of a pane: from its Program Status record, or else from the name
-- of the program in front.
local function agent_of(fg, status)
  local best
  for _, rec in ipairs(type(status) == "table" and status.records or {}) do
    local app = rec.effective_app or rec.app
    local name = AGENT_APPS[app] or app
    if AGENTS[name] and (not best or tostring(rec.updated_at or "") > tostring(best.rec.updated_at or "")) then
      best = { rec = rec, name = name }
    end
  end
  if best then return best.name, best.rec.owner and best.rec.owner.pid end
  if type(fg) == "table" then
    for _, n in ipairs({ (base_name(fg.argv0):gsub("^%-", "")), base_name(fg.invoked_path), fg.name or "" }) do
      if AGENTS[n] then return n, fg.pid end
    end
  end
  return "", nil
end

-- The rectangle of each block in a layout tree, as fractions of the tab.
local function rects(node, out)
  if type(node) ~= "table" then return out end
  if node.block_id then out[node.block_id] = node.rect end
  if node.split then
    rects(node.split.before, out)
    rects(node.split.after, out)
  end
  return out
end

local out = { sessions = {} }
local list = rex.call("session.list", {}) or { sessions = {} }
for _, s in ipairs(list.sessions or {}) do
  local view = rex.session.view({ session_id = s.session_id })
  if view then
    local so = {
      session_id = s.session_id,
      label = s.label or "",
      active_window_id = view.active_window_id,
      windows = {},
    }
    for i, w in ipairs(view.windows or {}) do
      local wo = {
        window_id = w.window_id,
        label = w.label or "",
        number = i,
        focused_block_id = w.focused_block_id,
        zoomed_block_id = w.zoomed_block_id,
        blocks = {},
      }
      for _, layer in ipairs(w.layers or {}) do
        local where = rects(layer.layout, {})
        for _, b in ipairs(layer.blocks or {}) do
          local bo = {
            block_id = b.block_id,
            label = b.label or "",
            layer = layer.kind,
            rect = where[b.block_id],
            terminal = b.creator_name == TERMINAL,
            host_id = b.host_id,
          }
          if bo.terminal then
            local p = call(s.session_id, b.block_id, "process")
            local fg = p and p.foreground
            local st = call(s.session_id, b.block_id, "program_status")
            local t = call(s.session_id, b.block_id, "title")
            local size = call(s.session_id, b.block_id, "size")
            bo.cwd = type(fg) == "table" and fg.cwd or ""
            bo.pid = type(fg) == "table" and fg.pid or nil
            bo.agent, bo.agent_pid = agent_of(fg, st)
            bo.title = t and t.title or ""
            bo.columns = size and size.columns or nil
          end
          wo.blocks[#wo.blocks + 1] = bo
        end
      end
      so.windows[#so.windows + 1] = wo
    end
    out.sessions[#out.sessions + 1] = so
  end
end

local status = rex.call("server.status", {})
out.host_id = type(status) == "table" and status.host_id or nil
print(rex.json.encode(out))
