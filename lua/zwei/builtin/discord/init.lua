local K = require "zwei.kit"
local dc = K.discord

local ICON <const> = "symbol:bubble.left.and.bubble.right"

local saved = zwei.store("discord")

local function links()
  saved.links = saved.links or {}
  return saved.links
end

local function guard(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then zwei.toast(tostring(err), { kind = "error", icon = ICON }) end
  end
end

local function items()
  local out = {}
  for i, l in ipairs(links()) do
    out[#out + 1] = {
      title = l.title, subtitle = l.url, icon = ICON, url = l.url,
      run = guard(function() dc.go(l.url) end),
      actions = { { "Remove", key = "cmd+backspace", icon = "symbol:trash", run = function()
        table.remove(links(), i)
        zwei.store.save(saved)
        zwei.refresh()
      end } },
    }
  end
  return out
end

local function add()
  local clip = zwei.clip.get() or ""
  local url = zwei.ask("Discord link", { default = clip:find("discord") and clip or nil,
                                         placeholder = "https://discord.com/channels/…", icon = ICON })
  if not url or url == "" then return end
  if not url:find("discord") then return zwei.toast("Not a Discord link", { kind = "error" }) end
  local title = zwei.ask("Name", { placeholder = "#general on My Server", icon = ICON })
  if not title or title == "" then return end
  local list = links()
  list[#list + 1] = { title = title, url = url }
  zwei.store.save(saved)
  zwei.refresh()
  zwei.toast("Saved " .. title, { icon = ICON })
end

return {
  name = "discord", title = "Discord", icon = ICON, order = 64, needs = "kit:discord",
  hotkeys = {
    { "mute", "", title = "Toggle Mute", run = function() zwei.go(guard(dc.mute)) end },
    { "deafen", "", title = "Toggle Deafen", run = function() zwei.go(guard(dc.deafen)) end },
  },
  commands = {
    { "Discord: Toggle Mute", icon = "symbol:mic.slash", needs = "perm:accessibility", keywords = { "microphone" },
      run = guard(dc.mute) },
    { "Discord: Toggle Deafen", icon = "symbol:speaker.slash", needs = "perm:accessibility", keywords = { "audio" },
      run = guard(dc.deafen) },
    { "Discord: Direct Messages", icon = ICON, keywords = { "dm" }, run = guard(dc.dms) },
    { "Discord: Channels", icon = ICON, keywords = { "server" },
      view = { title = "Discord Channels", icon = ICON, placeholder = "Saved servers and channels", items = items,
               empty = { icon = "bubble.left.and.bubble.right", title = "No Saved Channels",
                         subtitle = "Copy a channel link in Discord, then save it here.", action = { "Save Channel Link", run = add } } } },
    { "Discord: Save Channel Link", icon = "symbol:plus", keywords = { "bookmark", "favorite" }, run = add },
    { "Discord: Open Link…", icon = ICON, run = guard(function()
      local clip = zwei.clip.get() or ""
      local url = zwei.ask("Discord link or invite", { default = clip:find("discord") and clip or nil, icon = ICON })
      if url and url ~= "" then dc.go(url) end
    end) },
  },
  sources = {
    { name = "discord.channels", title = "Discord Channels", icon = ICON, ttl = 30, weight = 0.9, items = items },
  },
}
