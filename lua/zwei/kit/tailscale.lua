local u = require("zwei.kit").util

local function ts(args, timeout)
  table.insert(args, 1, "tailscale")
  return u.exec(args, { timeout = timeout or 20 })
end

local function status() return u.json({ "tailscale", "status", "--json" }, { timeout = 10 }) end

local function host(p)
  return {
    name = p.HostName, dns = (p.DNSName or ""):gsub("%.$", ""), ip = (p.TailscaleIPs or {})[1], os = p.OS,
    online = p.Online == true, exit = p.ExitNode == true, exitable = p.ExitNodeOption == true,
  }
end

return {
  name = "tailscale", title = "Tailscale", cli = "tailscale", app = "io.tailscale.ipn.macos", icon = "symbol:network",
  url = "https://tailscale.com/download/mac", summary = "Status, peers, exit nodes and pings",
  needs = "cli:tailscale",
  actions = {
    { "status", "Status", returns = "{state, self, tailnet, exit}",
      run = function()
        local s = status()
        local exit
        for _, p in pairs(s.Peer or {}) do if p.ExitNode then exit = p.HostName end end
        return { state = s.BackendState, self = s.Self and host(s.Self) or nil,
                 tailnet = s.CurrentTailnet and s.CurrentTailnet.Name or nil, exit = exit }
      end },
    { "ip", "My IP", returns = "Tailscale IPv4 address", run = function() return ts { "ip", "-4" } end },
    { "up", "Connect", run = function() ts({ "up" }, 60) end },
    { "down", "Disconnect", run = function() ts { "down" } end },
    { "exit", "Use Exit Node", params = { { "node", "string", opt = true, hint = "blank to stop using one" } },
      run = function(p) ts { "set", "--exit-node=" .. (p.node or "") } end },
    { "ping", "Ping", params = { { "host", "string" } }, returns = "ping output",
      run = function(p) return ts({ "ping", "-c", "3", p.host }, 30) end },
  },
  sources = {
    { "peers", "Peers", returns = "{name, dns, ip, os, online, exit, exitable}", ttl = 15,
      run = function()
        local out = {}
        for _, p in pairs(status().Peer or {}) do out[#out + 1] = host(p) end
        table.sort(out, function(a, b)
          if a.online ~= b.online then return a.online end
          return a.name:lower() < b.name:lower()
        end)
        return out
      end,
      item = function(h)
        return {
          title = h.name, subtitle = (h.ip or "") .. " · " .. (h.os or "") .. (h.online and "" or " · offline"),
          icon = h.online and "symbol:circle.fill" or "symbol:circle", badge = h.exit and "exit node" or nil,
          text = h.ip, run = function() zwei.clip.set(h.ip or h.dns) end, action = "Copy IP",
          actions = {
            { "Copy DNS Name", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(h.dns) end },
            { "SSH", key = "cmd+t", icon = "symbol:terminal", run = function()
              zwei.go(function() u.term("ssh " .. zwei.str.shell(h.dns)) end)
            end },
            { h.exit and "Stop Using Exit Node" or "Use as Exit Node", icon = "symbol:arrow.up.forward.circle",
              disabled = not h.exitable and not h.exit and "Not an exit node", run = function()
                zwei.go(function() ts { "set", "--exit-node=" .. (h.exit and "" or h.ip) } zwei.refresh() end)
              end },
          },
        }
      end },
  },
}
