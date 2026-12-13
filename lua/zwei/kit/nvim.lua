local u = require("zwei.kit").util

local function servers()
  local out, seen = {}, {}
  local user = os.getenv("USER") or ""
  local tmp = (os.getenv("TMPDIR") or "/tmp/"):gsub("/?$", "/")
  for _, pattern in ipairs { tmp .. "nvim." .. user .. "/*/nvim.*", "/tmp/nvim." .. user .. "/*/nvim.*", "/tmp/nvim*.sock" } do
    for _, s in ipairs(zwei.fs.glob(pattern)) do
      if not seen[s] then
        seen[s] = true
        out[#out + 1] = { path = s, pid = tonumber(s:match("nvim%.(%d+)")) }
      end
    end
  end
  return out
end

local function server(want)
  if want then return want end
  local s = servers()[1]
  return s and s.path or nil
end

return {
  name = "nvim", title = "Neovim", cli = "nvim", icon = "symbol:chevron.left.forwardslash.chevron.right", url = "https://neovim.io",
  summary = "Open files in a running Neovim or a new terminal",
  actions = {
    { "open", "Open File", params = { { "path", "file" }, { "line", "number", opt = true }, { "server", "string", opt = true } },
      summary = "Uses a running Neovim server when one exists",
      run = function(p)
        local s = server(p.server)
        if s then
          u.exec { "nvim", "--server", s, "--remote", p.path }
          if p.line then u.exec { "nvim", "--server", s, "--remote-send", "<C-\\><C-N>:" .. math.floor(p.line) .. "<CR>" } end
          return
        end
        u.term("nvim " .. (p.line and ("+" .. math.floor(p.line) .. " ") or "") .. zwei.str.shell(p.path), zwei.path.dir(p.path))
      end },
    { "send", "Send Keys", params = { { "keys", "string" }, { "server", "string", opt = true } },
      run = function(p) u.exec { "nvim", "--server", u.need(server(p.server), "no running Neovim server"), "--remote-send", p.keys } end },
    { "expr", "Evaluate Expression", params = { { "expr", "string" }, { "server", "string", opt = true } }, returns = "result",
      run = function(p) return u.exec { "nvim", "--server", u.need(server(p.server), "no running Neovim server"), "--remote-expr", p.expr } end },
  },
  sources = {
    { "servers", "Running Servers", returns = "{path, pid}", ttl = 5, run = servers,
      item = function(s) return { title = zwei.path.base(s.path), subtitle = s.path, icon = "symbol:dot.radiowaves.left.and.right", text = s.path } end },
  },
}
