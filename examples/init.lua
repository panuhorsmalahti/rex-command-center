-- rex-command-center: add these lines to ~/.config/rex/init.lua.
--
-- Change the path if you cloned the repository to another folder.
local command_center = os.getenv("HOME") .. "/.local/share/rex-command-center/bin/command-center"

-- A command for the command palette: open the list beside the pane you are
-- in, or go to the list if it is open.
rex.action{
  name  = "command_center_open",
  title = "Command Center: Open",
  run   = function(ctx)
    local args = { "/bin/sh", command_center, "open" }
    if ctx.block_id then args[#args + 1] = "block=" .. ctx.block_id end
    rex.exec.start(args, { detach = true })
  end,
}

-- Optional: a key for it. Pick a key that the Rex app does not use.
-- rex.bind("shift+cmd+u", "command_center_open")
