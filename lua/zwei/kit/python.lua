local u = require("zwei.kit").util

return {
  name = "python", title = "Python", cli = "python3", icon = "symbol:chevron.left.forwardslash.chevron.right",
  url = "https://www.python.org", summary = "Evaluate, run scripts, serve folders",
  actions = {
    { "version", "Version", returns = "python version", run = function() return u.exec { "python3", "--version" } end },
    { "eval", "Evaluate", params = { { "code", "string" } }, returns = "printed result",
      run = function(p)
        local code = p.code:find("\n") and p.code or ("import math, json, re, datetime\nprint(" .. p.code .. ")")
        return u.exec({ "python3", "-c", code }, { timeout = 60 })
      end },
    { "run", "Run Script", params = { { "file", "file" } }, returns = "output",
      run = function(p) return u.exec({ "python3", p.file }, { cwd = zwei.path.dir(p.file), timeout = 600 }) end },
    { "serve", "Serve Folder", params = { { "dir", "file", "Folder", dir = true }, { "port", "number", default = 8000 } },
      returns = "local URL; the server runs until Zwei quits or it is killed",
      run = function(p)
        local port = tostring(math.floor(p.port))
        zwei.proc.spawn({ "python3", "-m", "http.server", port, "--bind", "127.0.0.1" }, { cwd = p.dir })
        return "http://127.0.0.1:" .. port
      end },
  },
  sources = {
    { "packages", "Installed Packages", returns = "{name, version}", ttl = 300,
      run = function() return u.json({ "python3", "-m", "pip", "list", "--format", "json" }, { timeout = 30 }) end,
      item = function(x)
        return { title = x.name, subtitle = x.version, icon = "symbol:shippingbox",
                 run = function() zwei.open("https://pypi.org/project/" .. x.name) end }
      end },
  },
}
