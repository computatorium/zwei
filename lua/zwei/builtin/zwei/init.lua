local N <const> = _zwei_native

local INTERVAL <const> = 6 * 3600

-- Shows why the last update failed, as `zwei update --report` left it.
local function report()
  local note = zwei.paths.data .. "/update-error"
  local why = zwei.fs.read(note)
  if not why then return false end
  zwei.fs.rm(note)
  zwei.notify { title = "Zwei could not update", body = zwei.str.trim(why) }
  return true
end

local function check(manual, install)
  local bin = zwei.sys.cli()
  if not bin then
    if manual then zwei.toast("Updates need the zwei command", { kind = "warn" }) end
    return
  end
  local seen = zwei.store("zwei.updates")
  if not manual and os.time() - (seen.checked or 0) < INTERVAL - 600 then return end
  local info = zwei.proc.json({ bin, "update", "--check", "--json" }, { timeout = 30 })
  if type(info) ~= "table" then
    if manual then zwei.toast("Could not check for updates", { kind = "warn" }) end
    return
  end
  if not manual then seen.checked = os.time() end
  if not info.available then
    if manual then zwei.toast("Zwei " .. tostring(info.current or zwei.version) .. " is up to date") end
    return
  end
  local unavailable <const> = info.brew and "Run brew upgrade --cask zwei to update." or info.unavailable
  local auto <const> = not manual and zwei.opt.updates.auto and not unavailable
  -- Tell about a version once; an automatic install that fails tries again at the next check.
  if not manual and not install and not auto then
    if seen.notified == info.latest then return end
    seen.notified = info.latest
  end
  if type(unavailable) == "string" then
    return zwei.notify { title = "Zwei " .. info.latest .. " is available", body = unavailable }
  end
  local built = type(info.source_url) == "string" and info.source_url ~= ""
  local function update()
    -- Detached, so it outlives the quit that installing needs; a failure after that is reported by the next launch.
    zwei.proc.spawn({ bin, "update", "--report" }, { detach = true, on_exit = function(code)
      if code ~= 0 and not report() then zwei.notify { title = "Zwei could not update", body = "Run zwei update in Terminal to see why." } end
    end })
    if built then
      zwei.notify { title = "Updating Zwei to " .. info.latest, body = "Building takes a few minutes. Zwei restarts when it's done." }
    end
  end
  if install or auto then return update() end
  zwei.notify { title = "Zwei " .. info.latest .. " is available", body = "Click to update", click = update }
end

local function packages()
  local out = {}
  for _, p in ipairs(require("zwei.pkg").list()) do
    if p.name ~= "user" and p.name ~= "zwei" then
      local name = p.install_name or p.name
      local state = p.load_error and p.reason or (not p.enabled and "Off" or p.reason)
      out[#out + 1] = {
        title = p.title, subtitle = state or p.summary, icon = p.icon, id = "pkg." .. name,
        badge = p.plugin and "Installed" or nil, mark = p.enabled and not p.reason and "on" or nil,
        action = p.enabled and "Disable" or "Enable", keep_open = true,
        run = function() zwei.call(p.enabled and "packages.disable" or "packages.enable", { name = name }) end,
        actions = {
          { "Settings", key = "cmd+,", icon = "symbol:gearshape", disabled = p.load_error and p.reason,
            keep_open = true, run = function() zwei.settings.open(p.name) end },
          { "Uninstall", icon = "symbol:trash", disabled = not p.plugin and "Builtin package",
            run = function()
              if zwei.confirm("Uninstall " .. p.title .. "?", { ok = "Uninstall", danger = true }) then
                zwei.pkg.remove(name)
              end
            end },
        },
      }
    end
  end
  return out
end

-- Typed Lua runs on Return. While typing, only side-effect-free code previews, with a step limit.
local S <const> = string
local PURE <const> = { math = math, table = table, utf8 = utf8,
                       string = { format = S.format, sub = S.sub, upper = S.upper, lower = S.lower, len = S.len,
                                  byte = S.byte, char = S.char, reverse = S.reverse }, tostring = tostring,
                       tonumber = tonumber, type = type, pairs = pairs, ipairs = ipairs, select = select,
                       os = { date = os.date, time = os.time, clock = os.clock } }

local function compile(text, env)
  env = env or _ENV
  return load("return " .. text, "=console", "t", env) or load(text, "=console", "t", env)
end

local function shown(ok, v)
  local s = ok and zwei.inspect(v, 3) or tostring(v)
  return s, zwei.str.truncate((s:gsub("%s+", " ")), 160)
end

-- A `launcher.keywords` word the engine kept as text, because the whole query names an item: its expansion as one row.
local function keyword(text)
  local word, rest = text:match("^(%S+)%s+(.-)%s*$")
  local to = word and rest ~= "" and zwei.opt.launcher.keywords[word:lower()]
  if type(to) ~= "string" or to == "" then return {} end
  local tight = utf8.len(to) == 1 and not to:find("^%w$")
  local q = tight and (to .. rest) or (to:gsub("%s+$", "") .. " " .. rest)
  local title = require("zwei.pkg").prefix_title(to)
  return { { title = title and ("Search " .. title .. " for “" .. rest .. "”") or ("Search “" .. q .. "”"), subtitle = q,
             icon = "symbol:magnifyingglass", id = "keyword:" .. q, action = "Search",
             run = function() zwei.query(q) return false end } }
end

local function console(text)
  if text == "" then return {} end
  if not compile(text) then return { { title = "Incomplete expression", icon = "symbol:ellipsis", subtitle = text } } end
  local pure, ok, v = compile(text, setmetatable({}, { __index = PURE })), false, nil
  if pure then
    debug.sethook(function() error("too many steps", 0) end, "", 1e5)
    ok, v = pcall(pure)
    debug.sethook()
  end
  local preview = ok and select(2, shown(ok, v)) or nil
  return { { title = preview or ("Run “" .. zwei.str.truncate(text, 120) .. "”"),
             subtitle = preview and (type(v) .. " · Return runs it") or "Return runs it",
             icon = "symbol:chevron.left.forwardslash.chevron.right", action = "Run", keep_open = true,
             run = function()
               local rok, rv = pcall(compile(text))
               local full, line = shown(rok, rv)
               zwei.push { title = "Lua", items = { {
                 title = line, subtitle = rok and type(rv) or "error", text = full,
                 icon = rok and "symbol:checkmark.circle" or "symbol:exclamationmark.triangle",
                 preview = { text = full, mono = true }, action = "Copy", run = function() zwei.clip.set(full) end } } }
               return false
             end } }
end

local function themes()
  local out = {}
  local cur = zwei.opt.appearance.theme
  local schema = zwei.option.schema()
  for _, page in ipairs(schema.pages) do
    for _, o in ipairs(page.options) do
      if o.key == "appearance.theme" then
        for _, name in ipairs(o.choices) do
          out[#out + 1] = { title = zwei.str.title(name), icon = "symbol:" .. (name == cur and "checkmark.circle.fill" or "paintpalette"),
                            keep_open = true, run = function() zwei.option.set("appearance.theme", name) end }
        end
      end
    end
  end
  return out
end

local Problems = { title = "Problems", icon = "symbol:exclamationmark.triangle", size = { w = 660 } }

local function current_problems(load)
  local list = zwei.dev.problems()
  for _, collision in ipairs(N.alias_conflicts(load)) do
    list[#list + 1] = "Alias conflict: “" .. collision.alias .. "” belongs to " .. table.concat(collision.owners, ", ")
  end
  return list
end

function Problems:ui()
  local ui = zwei.ui
  local list = current_problems()
  local body = { gap = 8 }
  if #list == 0 then
    return ui.row { align = "center", gap = 12, pad = 6,
      ui.icon { "symbol:checkmark.seal", size = 26, color = "green" },
      ui.col { gap = 3, ui.text { "No Problems", style = "headline" },
        ui.text { "Your config, packages and workflows loaded cleanly.", color = "dim" } } }
  end
  for _, e in ipairs(list) do
    local origin, msg = e:match("^([^:]+): (.*)$")
    msg = msg or e
    local head, rest = msg:match("^([^\n]*)\n?(.*)$")
    local file, line = msg:match("([%w_/%.%-]+%.lua):(%d+):")
    body[#body + 1] = ui.card { gap = 6, pad = 12, align = "fill",
      ui.row { gap = 10, align = "center",
        ui.icon { "symbol:exclamationmark.triangle.fill", size = 18, color = "orange" },
        ui.text { origin or "Error", style = "headline" },
        ui.spacer { grow = true },
        ui.button { "Copy", icon = "symbol:doc.on.doc", style = "plain", on = function() zwei.clip.set(e) end },
        file and ui.button { "Open", icon = "symbol:arrow.up.forward.square", style = "plain",
                             on = function() zwei.edit(file, tonumber(line)) end } or nil },
      ui.text { head, lines = 0, selectable = true },
      rest ~= "" and ui.text { rest, style = "mono", color = "dim", lines = 0, selectable = true } or nil }
  end
  return ui.scroll(body)
end

return {
  name = "zwei", title = "Zwei", icon = "symbol:command.square", order = 0,
  sources = {
    { name = "console", title = "Lua", prefix = "=", root = true, query = console, frecency = false },
    { name = "keyword", title = "Keywords", icon = "symbol:magnifyingglass", root = true, min_query = 3, query = keyword,
      weight = 0.6, frecency = false },
  },
  hotkeys = {
    { "selection", "", key = "zwei.hotkey.selection", title = "Selection Actions", run = zwei.drag.selection },
  },
  commands = {
    { "Selection Actions", icon = "symbol:wand.and.stars", keywords = { "universal", "selected text", "selected files" },
      needs = "host", keep_open = true, run = zwei.drag.selection },
    { "Clipboard Actions", icon = "symbol:wand.and.stars", keywords = { "universal", "pasteboard" },
      needs = "host", keep_open = true, run = function()
        local text, files, url = zwei.clip.get(), zwei.clip.files(), zwei.clip.get("url")
        if (not text or text == "") and (not files or #files == 0) and not url then
          local image = zwei.clip.image()
          if image then zwei.drag.open { image = image } else zwei.toast("The clipboard is empty") end
          return
        end
        zwei.drag.open { text = text, files = files, url = url }
      end },
    { "Settings", icon = "symbol:gearshape", keywords = { "preferences", "config" },
      keep_open = true, run = function() zwei.settings.open() end },
    { "Edit Config", icon = "symbol:doc.text", keywords = { "init.lua", "config", "lua" }, run = function() zwei.edit(zwei.paths.init) end },
    { "Reset Learned Ranking", icon = "symbol:arrow.counterclockwise", keywords = { "clear search history", "usage", "suggestions", "frecency" },
      keep_open = true, run = function()
        if not zwei.confirm("Clear learned ranking and recent usage?", { ok = "Reset Ranking", danger = true }) then return end
        N.frecency_reset()
        zwei.toast("Learned ranking cleared")
      end },
    { "Reload Config", icon = "symbol:arrow.clockwise", keywords = { "refresh", "restart" }, run = function() zwei.reload() end },
    { "Packages", icon = "symbol:shippingbox", keywords = { "plugins", "extensions" },
      run = function()
        zwei.push { title = "Packages", placeholder = "Search packages", items = packages,
                    empty = { icon = "shippingbox", title = "No Packages" } }
      end },
    { "Install Package", icon = "symbol:arrow.down.circle", keywords = { "plugin", "add" }, run = function()
      local src = zwei.ask("Package", { placeholder = "user/repo, git URL or folder" })
      if src and src ~= "" then
        zwei.toast("Installing " .. src)
        zwei.pkg.install(src)
      end
    end },
    { "Themes", icon = "symbol:paintpalette", keywords = { "appearance", "look" },
      run = function() zwei.push { title = "Themes", items = themes } end },
    { "Problems", icon = "symbol:exclamationmark.triangle", keywords = { "errors", "log" },
      state = function() local n = #current_problems(false) return n > 0 and (n .. " problem" .. (n == 1 and "" or "s")) or nil end,
      run = function() zwei.push(Problems) end },
    { "Open Log", icon = "symbol:list.bullet.rectangle", run = function() zwei.edit(zwei.paths.log) end },
    { "Check for Updates", icon = "symbol:arrow.down.circle", keywords = { "upgrade", "version" },
      run = function() check(true) end },
    { "Update Zwei", icon = "symbol:arrow.triangle.2.circlepath", keywords = { "upgrade" },
      run = function() check(true, true) end },
    { "Menu Bar Items", icon = "symbol:menubar.rectangle", keywords = { "status", "show", "hide", "battery", "cpu" },
      needs = "host", view = function()
        return { title = "Menu Bar Items", placeholder = "Search status items", items = function()
          local out = {}
          for _, b in ipairs(zwei.bar.list()) do
            if b.key then
              local on = zwei.option.get(b.key) ~= false
              out[#out + 1] = { title = b.name, icon = "symbol:menubar.rectangle", mark = on and "on" or nil,
                                action = on and "Hide" or "Show", keep_open = true,
                                run = function() zwei.option.set(b.key, not on) zwei.refresh() return false end }
            end
          end
          return out
        end }
      end },
    { "Quit Zwei", icon = "symbol:power", run = function() N.host("app.terminate", {}) end },
  },
  options = {
    { "check", true, key = "updates.check", title = "Check for Updates Automatically", group = "Updates" },
    { "auto", false, key = "updates.auto", title = "Install Updates Automatically", group = "Updates" },
    { "feed", "", key = "updates.feed", title = "Update Feed", group = "Source" },
  },
  setup = function()
    if zwei.headless then return end
    local file = zwei.paths.data .. "/update-url"
    local function sync()
      local url = zwei.str.trim(zwei.opt.updates.feed or "")
      if url ~= "" then zwei.fs.write(file, url .. "\n") elseif zwei.fs.exists(file) then zwei.fs.rm(file) end
    end
    sync()
    zwei.option.watch("updates.feed", sync)
    report()
    local function auto() if zwei.opt.updates.check then check(false) end end
    zwei.timer.every(INTERVAL, auto)
    zwei.timer.after(30, auto)
  end,
}
