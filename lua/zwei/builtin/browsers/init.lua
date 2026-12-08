local N <const> = _zwei_native
local K <const> = require "zwei.kit"
local B <const> = require "zwei.kit.browser"
local pkg <const> = require "zwei.pkg"

local ICON <const> = "symbol:safari"
local CAPS <const> = { history = "history", bookmarks = "bookmarks", profiles = "profiles",
                       private = "private windows", url = "tab scripting" }

-- Every kit in the Browsers group, with the actions it offers in `can`.
local providers, app_ids = {}, {}
for _, m in ipairs(K.meta()) do
  if m.group == "Browsers" then
    local can = {}
    for _, a in ipairs(m.actions) do can[a.name] = true end
    can.private = can.private or can.window
    providers[#providers + 1] = { name = m.name, title = m.title, icon = m.icon, apps = m.apps, can = can }
    for _, id in ipairs(m.apps) do app_ids[id] = true end
  end
end

local enabled = {}
local epoch, cache, read, closed = 0, nil, 0, 0

local function on(p) return enabled[p.name] == true end
local function with(cap) return zwei.tbl.filter(providers, function(p) return on(p) and (cap == "any" or p.can[cap]) end) end
local function tabs_enabled() return #with("tabs") > 0 and zwei.opt.browsers.search_tabs end
local function profile() return zwei.opt.chrome.profile end

zwei.has.define("browser", function(name)
  if name == "any" then return #with("any") > 0, "Enable an installed browser in Browsers settings" end
  if name == "tabs" then return tabs_enabled(), "Enable an installed browser with tab search in Browsers settings" end
  if CAPS[name] then return #with(name) > 0, "Enable an installed browser with " .. CAPS[name] .. " in Browsers settings" end
  local p = zwei.tbl.find(providers, function(x) return x.name == name end)
  return enabled[name] == true, "Enable " .. (p and p.title or name) .. " in Browsers settings"
end)

zwei._rpc["browsers.scripting"] = B.scripting

-- Enabled providers that are running, most recently used first.
local function running(cap)
  local out, seen, list = {}, {}, with(cap)
  for _, id in ipairs(B.recent()) do
    for _, p in ipairs(list) do
      if not seen[p] and zwei.tbl.index(p.apps, id) then seen[p], out[#out + 1] = true, p end
    end
  end
  return out
end

-- The browser to act on: the most recently used running one, else the first enabled.
local function current(cap) return running(cap)[1] or with(cap)[1] end

local function invalidate()
  epoch, cache = epoch + 1, nil
  zwei.refresh("kits.tabs")
  zwei.refresh("browsers.tabs")
end

local function rebuild(apps_changed)
  if apps_changed then
    zwei.has.reset("app")
    zwei.has.reset("kit")
  end
  local master, changed = pkg.feature_enabled("browsers"), false
  for _, p in ipairs(providers) do
    local v = master and zwei.opt.browsers[p.name] and (p.name ~= "chrome" or pkg.feature_enabled("chrome"))
              and K.available(p.name) or false
    changed = changed or enabled[p.name] ~= v
    enabled[p.name] = v
  end
  local group = pkg.get("browsers")
  if group then group.reason = #with("any") == 0 and "Enable or install a supported browser" or nil end
  zwei.has.reset("browser")
  zwei.has.reset("pkg")
  invalidate()
  if changed then
    zwei.refresh("browsers.actions")
    zwei.refresh("chrome.bookmarks")
  end
  zwei.refresh("browsers:commands")
  zwei.refresh("kits:commands")
end

-- Items from one source of several browsers, run side by side; a browser that fails gives one row.
local function gather(list, src, params)
  local rows = zwei.all(zwei.tbl.map(list, function(p) return function() return K.items(p.name, src, params) end end))
  local out = {}
  for i, items in ipairs(rows) do
    for _, it in ipairs(items or {}) do
      it.badge = it.badge or (#list > 1 and list[i].title or nil)
      it.section = list[i].title .. ((it.tab and it.tab.window_title ~= "") and (" › " .. it.tab.window_title) or "")
      out[#out + 1] = B.fixable(it)
    end
  end
  return out
end

local function working(items) return zwei.tbl.filter(items, function(it) return not it.disabled end) end

local function tabs()
  if not tabs_enabled() then return {} end
  if cache and N.now() - read < 4 and closed == B.closed then return cache end
  local at = epoch
  local out = gather(running("tabs"), "tabs")
  if at ~= epoch then return {} end
  cache, read, closed = out, N.now(), B.closed
  return out
end

local function bookmarks()
  if not zwei.opt.chrome.bookmarks then return {} end
  return working(gather(with("bookmarks"), "bookmarks", { profile = profile() }))
end

local function history(text)
  zwei.wait(0.15)
  local out = gather(with("history"), "history", { query = text ~= "" and text or nil, profile = profile() })
  table.sort(out, function(a, b) return (a.time or 0) > (b.time or 0) end)
  local seen = {}
  return zwei.tbl.filter(out, function(it)
    local fresh = not it.url or not seen[it.url]
    if it.url then seen[it.url], it.section = true, nil end
    return fresh
  end)
end

-- Runs a command body; a failure becomes a toast instead of an error report.
local function try(fn)
  return function()
    local ok, err = pcall(fn)
    if not ok then zwei.toast(tostring(err):gsub("^[^\n]-:%d+: ", ""), { kind = "error", icon = ICON }) end
  end
end

local function copy(fmt)
  return try(function()
    local p = current("url")
    local t = p and { url = K.run(p.name, "url"), title = K.run(p.name, "title") }
    if not (t and t.url) then return zwei.toast("No browser tab is open", { kind = "warn", icon = ICON }) end
    local text = fmt(t)
    zwei.clip.set(text)
    zwei.toast("Copied " .. zwei.str.truncate(text, 60), { icon = ICON })
  end)
end

local function elsewhere()
  local p = current("url")
  local url = p and K.run(p.name, "url")
  if not url then return zwei.toast("No browser tab is open", { kind = "warn", icon = ICON }) end
  local items = {}
  for _, q in ipairs(with("any")) do
    if q ~= p then
      items[#items + 1] = { title = q.title, icon = q.icon, run = function() K.run(q.name, "open", { url = url }) end }
    end
  end
  zwei.push { title = "Open in", icon = ICON, placeholder = "Search browsers", items = items }
end

local function private()
  local p = current("private")
  if not p then return end
  if p.can.window then K.run(p.name, "window", { incognito = true }) else K.run(p.name, "private") end
end

local function setup()
  rebuild()
  zwei.on("apps.changed", function() rebuild(true) end)
  zwei.on("app.launch", function(a)
    if a and app_ids[a.id] then rebuild(true) end
  end)
  zwei.on("app.quit", function(a)
    if a and app_ids[a.id] then invalidate() end
  end)
  zwei.option.watch("browsers", function() rebuild() end)
  zwei.option.watch("packages.disabled", function() rebuild() end)
  zwei.option.watch("chrome", function() zwei.refresh("chrome.bookmarks") end)
end

local function tabs_default()
  local path = N.paths.store .. "/browsers-tabs-default"
  local value = N.fs_read(path)
  if value == "on" or value == "off" then return value == "on" end
  -- Existing disabled App Kits also disabled the combined tab search.
  local v = pkg.feature_enabled("kits")
  local ok, err = N.fs_write(path, v and "on" or "off")
  if not ok then N.report("browsers", err) end
  return v
end

local function cmd(title, cap, icon, keywords, o)
  o[1], o.icon, o.keywords, o.needs = title, "symbol:" .. icon, keywords, "browser:" .. cap
  o.when = o.when or function() return #with(cap) > 0 end
  return o
end

local function list(title, items) return { title = title, icon = ICON, placeholder = "Search " .. title:lower(), items = items } end

local actions <const> = K._view { title = "Browser Actions", icon = ICON, placeholder = "Search browsers",
                                 filter = function(name) return enabled[name] == true end }

local options = {
  { "search_tabs", tabs_default(), title = "Search Open Tabs", tab = "Providers", group = "Tab Search" },
  { key = "chrome.bookmarks", default = true, page = "browsers", title = "Bookmarks in Main Search", tab = "Providers",
    group = "History & Bookmarks" },
  { key = "chrome.profile", default = "", page = "browsers", title = "Chromium Profile", tab = "Providers",
    group = "History & Bookmarks" },
}
for _, p in ipairs(providers) do
  options[#options + 1] = { p.name, true, title = p.title, tab = "Providers", group = "Browsers" }
end

return {
  name = "browsers", title = "Browsers", icon = ICON, order = 62,
  summary = "Search tabs, history and bookmarks, and use actions for installed browsers",
  options = options,
  setup = setup,
  sources = {
    { name = "kits.tabs", title = "Browser Tabs", icon = ICON, ttl = 4, weight = 0.9,
      items = function() return working(tabs()) end },
    { name = "browsers.tabs", title = "Search Open Tabs", icon = ICON, root = false, frecency = false, ttl = 4, items = tabs },
    { name = "chrome.bookmarks", title = "Bookmarks", icon = "symbol:bookmark", ttl = 300, weight = 0.8, items = bookmarks },
    { name = "browsers.actions", title = actions.title, icon = ICON, root = false, items = actions.items },
  },
  commands = {
    cmd("Browser Actions", "any", "safari", { "browser", "automation", "integrations" },
        { view = { title = actions.title, icon = ICON, placeholder = actions.placeholder, source = "browsers.actions" } }),
    cmd("Search Tabs", "tabs", "rectangle.stack", { "browser", "safari", "chrome", "arc" },
        { _namespace = "kits", when = tabs_enabled,
          view = { title = "Browser Tabs", placeholder = "Search open tabs", source = "browsers.tabs" } }),
    cmd("Search Browser History", "history", "clock", { "browser", "visited", "chrome", "firefox" },
        { view = function() return { title = "Browser History", icon = ICON, placeholder = "Search history", query = history } end }),
    cmd("Search Bookmarks", "bookmarks", "bookmark", { "browser", "favorites" },
        { view = function()
          return list("Bookmarks", function() return gather(with("bookmarks"), "bookmarks", { profile = profile() }) end)
        end }),
    cmd("Switch Browser Profile", "profiles", "person.crop.circle", { "browser", "person", "account" },
        { view = function() return list("Browser Profiles", function() return gather(with("profiles"), "profiles") end) end }),
    cmd("New Private Window", "private", "eyeglasses", { "browser", "incognito" }, { run = try(private) }),
    cmd("Copy Tab URL", "url", "link", { "browser", "current", "address" }, { run = copy(function(t) return t.url end) }),
    cmd("Copy Tab as Markdown Link", "url", "link", { "browser", "md" },
        { run = copy(function(t) return "[" .. (t.title or t.url):gsub("[%[%]]", "") .. "](" .. t.url .. ")" end) }),
    cmd("Open Tab in Another Browser", "url", "arrow.up.forward.app", { "browser", "safari", "chrome" },
        { run = try(elsewhere), when = function() return #with("url") > 0 and #with("any") > 1 end }),
  },
}
