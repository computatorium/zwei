local K = require "zwei.kit"
local ch = K.chrome

local ICON <const> = "symbol:globe"

local function profile() return zwei.opt.chrome.profile end

local function list(eligible, title, src, params)
  return function()
    return { title = title, icon = ICON, placeholder = "Search " .. title:lower(),
             items = function()
               if not eligible("chrome") then return {} end
               local items = K.items("chrome", src, params and params() or nil)
               return eligible("chrome") and items or {}
             end }
  end
end

local function history(eligible)
  return {
    title = "Chrome History", icon = ICON, placeholder = "Search history",
    query = function(text)
      zwei.wait(0.15)
      if not eligible("chrome") then return {} end
      local items = K.items("chrome", "history", { query = text ~= "" and text or nil, profile = profile() })
      return eligible("chrome") and items or {}
    end,
  }
end

local function current(fmt)
  return function()
    local t = { url = ch.url(), title = ch.title() }
    if not t.url then return zwei.toast("No Chrome window", { kind = "warn", icon = ICON }) end
    local text = fmt(t)
    zwei.clip.set(text)
    zwei.toast("Copied " .. zwei.str.truncate(text, 60), { icon = ICON })
  end
end

return function(eligible)
  local spec = {
    options = {
      { key = "chrome.profile", default = "Default", page = "browsers", title = "Profile Folder", tab = "Chrome",
        group = "History & Bookmarks" },
      { key = "chrome.bookmarks", default = true, page = "browsers", title = "Bookmarks in Main Search", tab = "Chrome",
        group = "History & Bookmarks" },
    },
    commands = {
      { "Chrome: Search Tabs", icon = ICON, keywords = { "browser" }, view = list(eligible, "Chrome Tabs", "tabs") },
      { "Chrome: Search History", icon = ICON, keywords = { "browser", "visited" }, view = function() return history(eligible) end },
      { "Chrome: Search Bookmarks", icon = ICON, keywords = { "browser", "favorites" },
        view = list(eligible, "Chrome Bookmarks", "bookmarks", function() return { profile = profile() } end) },
      { "Chrome: Switch Profile", icon = ICON, keywords = { "person", "account" }, view = list(eligible, "Chrome Profiles", "profiles") },
      { "Chrome: New Incognito Window", icon = ICON, keywords = { "private" },
        run = function() ch.window { incognito = true } end },
      { "Chrome: Copy URL", icon = ICON, run = current(function(t) return t.url end) },
      { "Chrome: Copy as Markdown Link", icon = ICON, keywords = { "md" },
        run = current(function(t) return "[" .. (t.title or t.url):gsub("[%[%]]", "") .. "](" .. t.url .. ")" end) },
      { "Chrome: Open Current Tab in Safari", icon = ICON, needs = { "browser:chrome", "browser:safari" }, run = function()
        local url = ch.url()
        if url and eligible("safari") then K.safari.open(url) end
      end },
    },
    sources = {
      { name = "chrome.bookmarks", title = "Chrome Bookmarks", icon = ICON, ttl = 300, weight = 0.8,
        items = function()
          if not eligible("chrome") or not zwei.opt.chrome.bookmarks then return {} end
          return K.items("chrome", "bookmarks", { profile = profile() })
        end },
    },
  }
  for _, c in ipairs(spec.commands) do
    c._namespace = "chrome"
    c.needs = c.needs or "browser:chrome"
    c.when = function() return eligible("chrome") end
  end
  return spec
end
