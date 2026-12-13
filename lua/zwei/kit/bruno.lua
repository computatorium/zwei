local u = require("zwei.kit").util

local ID <const> = "com.usebruno.app"

return {
  name = "bruno", title = "Bruno", app = ID, url = "https://www.usebruno.com/downloads", summary = "API client; runs collections with bru",
  actions = {
    { "open", "Open Bruno", run = function() u.open(ID) end },
    { "run", "Run Collection", needs = "cli:bru", returns = "runner output",
      params = { { "dir", "file", "Collection", dir = true }, { "env", "string", opt = true } },
      run = function(p)
        local argv = { "bru", "run" }
        if p.env then argv[3], argv[4] = "--env", p.env end
        local r = zwei.proc.run(argv, { cwd = p.dir, timeout = 600 })
        local out = (r.stdout .. "\n" .. r.stderr):gsub("%s+$", "")
        if not r.ok then error(out, 0) end
        return out
      end },
  },
}
