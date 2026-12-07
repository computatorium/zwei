local N <const> = _zwei_native
local K <const> = require "zwei.kit"
local pkg <const> = require "zwei.pkg"

local ICON <const> = "symbol:safari"
local PROVIDERS <const> = {
  { "safari", "Safari" }, { "chrome", "Google Chrome" }, { "arc", "Arc" }, { "brave", "Brave" },
  { "edge", "Microsoft Edge" }, { "orion", "Orion" }, { "firefox", "Firefox" },
}

local providers, app_ids, enabled, tab_running = {}, {}, {}, {}
local tab_epoch, tab_cache, tab_read = 0, nil, 0
local any, tab_available = false, false

local function eligible(name) return enabled[name] == true end
local function tabs_enabled() return tab_available and zwei.opt.browsers.search_tabs end

zwei.has.define("browser", function(name)
  if name == "any" then return any, "Enable an installed browser in Settings" end
  if name == "tabs" then return tabs_enabled(), "Enable an installed browser with tab search in Settings" end
  return eligible(name), "Enable " .. (providers[name] and providers[name].title or name) .. " in Browsers Settings"
end)

local function invalidate_tabs()
  tab_epoch, tab_cache = tab_epoch + 1, nil
  local live = {}
  if tabs_enabled() then
    for _, a in ipairs(zwei.app.running()) do live[a.id or ""] = true end
  end
  for _, row in ipairs(PROVIDERS) do
    local name = row[1]
    local p = providers[name]
    local active = false
    if eligible(name) and p.tabs then
      for _, id in ipairs(p.apps) do
        if live[id] then active = true break end
      end
    end
    tab_running[name] = active
  end
  zwei.refresh("kits.tabs")
  zwei.refresh("browsers.tabs")
end

local function rebuild(apps_changed)
  if apps_changed then
    zwei.has.reset("app")
    zwei.has.reset("kit")
  end
  local master = pkg.feature_enabled("browsers")
  local changed = false
  any, tab_available = false, false
  for _, row in ipairs(PROVIDERS) do
    local name = row[1]
    local p = providers[name]
    local on = master and zwei.opt.browsers[name] and (name ~= "chrome" or pkg.feature_enabled("chrome")) and K.available(name) or false
    if enabled[name] ~= on then changed = true end
    enabled[name] = on
    any = any or on
    tab_available = tab_available or (on and p.tabs)
  end
  local group = pkg.get("browsers")
  if group then group.reason = not any and "Enable or install a supported browser" or nil end
  zwei.has.reset("browser")
  zwei.has.reset("pkg")
  invalidate_tabs()
  if changed then
    zwei.refresh("browsers.actions")
    zwei.refresh("chrome.bookmarks")
  end
  for _, source in ipairs { "browsers:commands", "chrome:commands", "kits:commands" } do zwei.refresh(source) end
end

local function tabs()
  if not tabs_enabled() then return {} end
  if tab_cache and N.now() - tab_read < 4 then return tab_cache end
  local epoch, out = tab_epoch, {}
  for _, row in ipairs(PROVIDERS) do
    local name = row[1]
    if tab_running[name] then
      local items = K.items(name, "tabs")
      if tab_running[name] and tabs_enabled() then
        for _, it in ipairs(items) do
          if not it.disabled then
            it.badge = it.badge or providers[name].title
            out[#out + 1] = it
          end
        end
      end
    end
  end
  if epoch ~= tab_epoch then return {} end
  tab_cache, tab_read = out, N.now()
  return out
end

local function setup()
  for _, row in ipairs(PROVIDERS) do
    local name = row[1]
    local m = K.meta(name)
    local p = { title = m.title, apps = m.apps }
    for _, a in ipairs(m.actions) do
      if a.name == "tabs" and a.list then p.tabs = true break end
    end
    providers[name] = p
    for _, id in ipairs(m.apps) do app_ids[id] = true end
  end
  rebuild()
  zwei.on("apps.changed", function() rebuild(true) end)
  zwei.on("app.launch", function(a)
    if a and app_ids[a.id] then rebuild(true) end
  end)
  zwei.on("app.quit", function(a)
    if a and app_ids[a.id] then invalidate_tabs() end
  end)
  zwei.option.watch("browsers", function() rebuild() end)
  zwei.option.watch("packages.disabled", function() rebuild() end)
  zwei.option.watch("chrome", function() zwei.refresh("chrome.bookmarks") end)
end

local actions <const> = K._view { title = "Browser Actions", icon = ICON,
                                 placeholder = "Search browsers", filter = eligible }
local spec = require("zwei.builtin.browsers.chrome")(eligible)

local function tabs_default()
  local path = N.paths.store .. "/browsers-tabs-default"
  local value = N.fs_read(path)
  if value == "on" or value == "off" then return value == "on" end
  -- Existing disabled App Kits also disabled the combined tab search.
  local enabled = pkg.feature_enabled("kits")
  local ok, err = N.fs_write(path, enabled and "on" or "off")
  if not ok then N.report("browsers", err) end
  return enabled
end

spec.options[#spec.options + 1] = { "search_tabs", tabs_default(), title = "Search Open Tabs", tab = "Providers", group = "Tab Search" }

for _, p in ipairs(PROVIDERS) do
  spec.options[#spec.options + 1] = { p[1], true, title = p[2], tab = "Providers", group = "Browsers" }
end

spec.name, spec.title, spec.icon, spec.order = "browsers", "Browsers", ICON, 62
spec.summary = "Search tabs and use actions for installed browsers"
spec.setup = setup
spec.sources[#spec.sources + 1] = { name = "kits.tabs", title = "Browser Tabs", icon = ICON, ttl = 4, weight = 0.9, items = tabs }
spec.sources[#spec.sources + 1] = { name = "browsers.tabs", title = "Search Open Tabs", icon = ICON,
                                  root = false, frecency = false, ttl = 4, items = tabs }
spec.sources[#spec.sources + 1] = { name = "browsers.actions", title = actions.title, icon = ICON, root = false, items = actions.items }
spec.commands[#spec.commands + 1] = {
  "Browser Actions", icon = ICON, keywords = { "browser", "automation", "integrations" },
  needs = "browser:any", when = function() return any end,
  view = { title = actions.title, icon = ICON, placeholder = actions.placeholder, source = "browsers.actions" },
}
spec.commands[#spec.commands + 1] = {
  "Search Tabs", _namespace = "kits", icon = "symbol:rectangle.stack", keywords = { "browser", "safari", "chrome", "arc" },
  needs = "browser:tabs", when = tabs_enabled,
  view = { title = "Browser Tabs", placeholder = "Search open tabs", source = "browsers.tabs" },
}

return spec
