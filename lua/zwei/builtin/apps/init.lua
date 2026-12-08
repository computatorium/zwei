local app, path = zwei.app, zwei.path
local N <const> = _zwei_native

local function open(target, opts)
  local opened, err = app.open(target, opts)
  if not opened then zwei.toast(err or "Could not open application", { kind = "error" }) end
end

local function actions(a, live)
  return {
    { "Show in Finder", key = "cmd+enter", icon = "symbol:folder", run = function() zwei.open(a.path, { reveal = true }) end },
    { "Copy Path", key = "cmd+shift+c", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(a.path) end },
    { "Open New Instance", icon = "symbol:plus.square.on.square", run = function() open(a.path, { new = true }) end },
    "-",
    { "Hide", key = "cmd+h", icon = "symbol:eye.slash", disabled = not live and "Not running",
      run = function() if live then return live:hide() end end },
    { "Quit", key = "cmd+q", icon = "symbol:xmark.circle", disabled = not live and "Not running",
      run = function() if live then return live:quit() end end },
    { "Force Quit", key = "cmd+alt+q", icon = "symbol:bolt.circle", disabled = not live and "Not running",
      run = function() if live then return live:quit(true) end end },
  }
end

local extra = {}
local swept = 0
local SKIP <const> = { "%.app/", "^/System/", "/Library/", "/%.", "/Cellar/", "/Caskroom/", "/gems/", "/node_modules/",
                       "/DerivedData/", "/build/", "/target/", "/Developer/", "/Xcode%.app/", "/%.Trash/", "/Volumes/" }

local function same(a, b)
  if #a ~= #b then return false end
  for i, x in ipairs(a) do
    if x.path ~= b[i].path or x.name ~= b[i].name then return false end
  end
  return true
end

local function sweep()
  if os.time() - swept < 300 then return end
  swept = os.time()
  zwei.proc.run({ "mdfind", "kMDItemContentType == 'com.apple.application-bundle'" }, { timeout = 8 }, function(r)
    if not r.ok then return end
    local known, found = {}, {}
    for _, a in ipairs(app.list()) do known[a.path] = true end
    for p in r.stdout:gmatch("[^\n]+") do
      local name = path.stem(p):gsub("%.localized$", "")
      local ok = not known[p]
      for _, pat in ipairs(SKIP) do if ok and p:find(pat) then ok = false end end
      if ok then
        known[p] = true
        found[#found + 1] = { name = name, path = p }
      end
    end
    if same(found, extra) then return end
    extra = found
    zwei.refresh("apps")
  end)
end

local installed_at = {}

local function listed(a, seen)
  local p = a.path
  if not p or p == "" or seen[p] or not a.id then return p end
  local key = a.id .. "\0" .. p
  if installed_at[key] == nil then installed_at[key] = N.host("app.path", { id = a.id }) or false end
  local q = installed_at[key]
  return q and seen[q] and q or p
end

local function items()
  sweep()
  local o = zwei.opt.apps
  local exclude = {}
  for _, n in ipairs(o.exclude) do exclude[n:lower()] = true end
  local paths, marks = o.paths, o.show_running
  local out = {}
  local alias = require("zwei.pkg").aliases()
  local all, seen = {}, {}
  for _, a in ipairs(app.list()) do all[#all + 1], seen[a.path] = a, true end
  for _, a in ipairs(extra) do
    if not seen[a.path] and zwei.fs.exists(a.path .. "/Contents/Info.plist") then
      all[#all + 1], seen[a.path] = a, true
    end
  end
  local live = {}
  for _, a in ipairs(app.running()) do
    local p = listed(a, seen)
    if p and p ~= "" and not live[p] then
      live[p] = a
      if not seen[p] then
        local name = a.name and a.name ~= "" and a.name or path.stem(p)
        all[#all + 1] = { name = name, path = p }
      end
    end
  end
  local counts = {}
  for _, a in ipairs(all) do counts[a.name] = (counts[a.name] or 0) + 1 end
  for _, a in ipairs(all) do
    local r = live[a.path]
    local id = a.id or (r and r.id)
    if not exclude[a.name:lower()] and not exclude[a.path:lower()] and not (id and exclude[id:lower()]) then
      out[#out + 1] = {
        title = a.name, id = a.path, icon = "app:" .. a.path, file = a.path,
        subtitle = (paths or counts[a.name] > 1) and path.short(path.dir(a.path)) or nil,
        mark = r and marks and "running" or nil, alias = alias[a.path:lower()] or (id and alias[id:lower()]) or alias[a.name:lower()],
        run = function() open(a.path) end, actions = function() return actions(a, r) end,
      }
    end
  end
  return out
end

local function menu_items()
  local front = app.front()
  if not front then return {} end
  local out = {}
  for _, m in ipairs(front:menu()) do
    if m.enabled ~= false then
      out[#out + 1] = { title = m.title, subtitle = table.concat(m.path, " › ", 1, #m.path - 1),
                        badge = m.key and zwei.key.display(m.key) or nil, icon = "app:" .. (front.path or ""),
                        run = function() front:click(m.path) end }
    end
  end
  return out
end

return {
  name = "apps", title = "Applications", icon = "symbol:square.grid.2x2", order = 10, weight = 1.2,
  options = {
    { "exclude", {}, type = "list", provider = "app_names", title = "Hidden Apps", group = "Results" },
    { "show_running", true, title = "Mark Running Apps", group = "Results" },
    { "paths", false, title = "Show Locations", group = "Results" },
  },
  sources = {
    { name = "apps", title = "Applications", icon = "symbol:app", weight = 1.25, ttl = 20, items = items },
  },
  commands = {
    { "Search Menu Items", icon = "symbol:filemenu.and.selection", keywords = { "menu", "command" },
      needs = { "perm:accessibility" },
      run = function()
        zwei.hide()
        zwei.wait(0.05)
        zwei.push { title = "Menu Items", placeholder = "Search menus", items = menu_items,
                    empty = { icon = "filemenu.and.selection", title = "No Menu Items",
                              subtitle = "The front app has no menus Zwei can read." } }
        zwei.show()
      end },
    { "Quit All Apps", icon = "symbol:xmark.rectangle", keywords = { "close" },
      run = function()
        if not zwei.confirm("Quit all apps?", { ok = "Quit All", danger = true }) then return end
        local bundle = N.host("app.bundle", {})
        for _, a in ipairs(app.running()) do
          if a.regular and a.path and a.path ~= bundle and a.id ~= "net.computatorium.zwei" and a.id ~= "com.apple.finder" then
            a:quit()
          end
        end
      end },
  },
  actions = {
    { "Open With", accepts = { "files" }, icon = "symbol:arrow.up.forward.app", run = function(p)
      local choices = {}
      for _, a in ipairs(items()) do
        choices[#choices + 1] = { id = a.id, title = a.title, subtitle = a.subtitle, icon = a.icon, value = a.file }
      end
      local choice = zwei.pick(choices, { title = "Open With", icon = "symbol:arrow.up.forward.app", placeholder = "Application" })
      if choice then open(choice.value, { files = p.files }) end
    end },
  },
  setup = function()
    local function refresh() zwei.refresh("apps") end
    zwei.option.watch("apps", refresh)
    if zwei.headless then return end
    zwei.on("app.launch", refresh)
    zwei.on("app.quit", refresh)
    local function changed(paths)
      for _, p in ipairs(paths) do
        if not p:lower():find(".app/", 1, true) then N.apps_rescan() return end
      end
    end
    local flags = { recursive = true, names = true, hidden = false }
    zwei.fs.watch("/Applications", changed, flags)
    local home_apps = path.expand("~/Applications")
    local watching
    local function watch_home_apps()
      local exists = zwei.fs.exists(home_apps)
      if exists and not watching then
        watching = zwei.fs.watch(home_apps, changed, flags)
      elseif not exists and watching then
        watching:stop()
        watching = nil
      end
    end
    watch_home_apps()
    zwei.fs.watch(path.dir(home_apps), function(paths)
      for _, p in ipairs(paths) do
        if p == home_apps then watch_home_apps() N.apps_rescan() return end
      end
    end, { names = true, hidden = false })
    zwei.timer.every(60, function() watch_home_apps() N.apps_rescan() end)
  end,
}
