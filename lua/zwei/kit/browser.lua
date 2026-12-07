-- Shared builders for browser kits (not a kit itself).
local u = require("zwei.kit").util

local M = {}

local function home(p) return zwei.path.expand("~/Library/Application Support/" .. p) end

function M.sql(db, sql)
  if not zwei.fs.exists(db) then return {} end
  local tmp = os.tmpname()
  local ok = pcall(function()
    u.sh { "cp", "-f", db, tmp }
    if zwei.fs.exists(db .. "-wal") then u.sh { "cp", "-f", db .. "-wal", tmp .. "-wal" } end
  end)
  local rows = ok and u.json({ "sqlite3", "-readonly", "-json", tmp, sql }, { timeout = 10 }) or {}
  os.remove(tmp)
  os.remove(tmp .. "-wal")
  return rows
end

function M.like(q)
  q = (q or ""):gsub("'", "''"):gsub("[%%_]", "")
  return "'%" .. q .. "%'"
end

function M.page(row)
  local title = (row.title and row.title ~= "") and row.title or row.url
  return {
    title = title, subtitle = row.subtitle or row.url, url = row.url, text = row.url, keywords = { row.url },
    actions = { { "Copy URL", key = "cmd+c", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(row.url) end } },
  }
end

local function walk(node, path, out)
  if node.type == "url" then
    out[#out + 1] = { title = node.name, url = node.url, folder = path }
  end
  for _, c in ipairs(node.children or {}) do
    walk(c, node.type == "folder" and (path ~= "" and (path .. " › " .. node.name) or node.name) or path, out)
  end
end

local CHROMIUM_TABS <const> = [[
var app = Application(argv[0]);
if (!app.running()) return [];
var out = [];
app.windows().forEach(function (w) {
  var id = w.id(), active = -1, mode = "";
  try { active = w.activeTabIndex(); } catch (e) {}
  try { mode = w.mode(); } catch (e) {}
  var titles = w.tabs.title(), urls = w.tabs.url();
  for (var i = 0; i < titles.length; i++) {
    out.push({ title: titles[i] || "", url: urls[i] || "", window: id, index: i + 1, active: active === i + 1,
               incognito: mode === "incognito" });
  }
});
return out;]]

local FRONT <const> = [[
var app = Application(argv[0]);
if (!app.running() || app.windows.length === 0) return null;
var t = app.windows[0].activeTab;
return { title: t.title(), url: t.url() };]]

local FOCUS <const> = [[
on run argv
  set w to (item 1 of argv) as integer
  set i to (item 2 of argv) as integer
  tell application id "APP"
    set active tab index of window id w to i
    set index of window id w to 1
    activate
  end tell
end run]]

local ARC_FOCUS <const> = [[
on run argv
  tell application id "APP"
    tell tab ((item 2 of argv) as integer) of window id ((item 1 of argv) as integer) to select
    activate
  end tell
end run]]

local CLOSE <const> = [[
on run argv
  tell application id "APP" to close tab ((item 2 of argv) as integer) of window id ((item 1 of argv) as integer)
end run]]

local NEW <const> = [[
on run argv
  tell application id "APP"
    if (item 1 of argv) is "true" then
      set w to make new window with properties {mode:"incognito"}
    else
      set w to make new window
    end if
    if (item 2 of argv) is not "" then set URL of active tab of w to item 2 of argv
    activate
  end tell
end run]]

local JS <const> = [[
on run argv
  tell application id "APP" to return execute active tab of front window javascript (item 1 of argv)
end run]]

-- Chromium-family kit: Chrome, Brave, Edge, Arc.
local function bake(script, id) return (script:gsub("APP", id)) end

function M.chromium(o)
  local id, dir = o.id, home(o.dir)
  local focus = bake(o.arc and ARC_FOCUS or FOCUS, id)
  local close, new, js = bake(CLOSE, id), bake(NEW, id), bake(JS, id)

  local function profiles()
    local raw = zwei.fs.read(dir .. "/Local State")
    local state = raw and zwei.json.decode(raw) or {}
    local out = {}
    for key, p in pairs(((state.profile or {}).info_cache) or {}) do
      out[#out + 1] = { dir = key, name = p.name or key, user = p.user_name ~= "" and p.user_name or nil }
    end
    table.sort(out, function(a, b) return a.dir < b.dir end)
    return out
  end

  local function profile(name) return dir .. "/" .. (name or "Default") end

  local function tab(t)
    local it = M.page(t)
    it.badge = t.incognito and "incognito" or (t.active and "active" or nil)
    it.run = function() u.osa(focus, t.window, t.index) end
    it.actions[#it.actions + 1] = { "Close Tab", key = "cmd+w", icon = "symbol:xmark", run = function()
      zwei.go(function() u.osa(close, t.window, t.index) zwei.refresh() end)
    end }
    return it
  end

  local function opener(url) return function() u.open(id, url) end end

  local actions = {
    { "open", "Open URL", params = { { "url", "url" } }, run = function(p) u.open(id, p.url) end },
    { "url", "Current URL", returns = "URL of the active tab", run = function() return (u.jxa(FRONT, id) or {}).url end },
    { "title", "Current Title", returns = "title of the active tab",
      run = function() return (u.jxa(FRONT, id) or {}).title end },
    { "focus", "Switch to Tab", params = { { "window", "number" }, { "index", "number" } },
      run = function(p) u.osa(focus, p.window, p.index) end },
    { "close", "Close Tab", params = { { "window", "number" }, { "index", "number" } },
      run = function(p) u.osa(close, p.window, p.index) end },
    { "profile", "Open Profile", params = { { "profile", "string", hint = "Default, Profile 1, … or its name" } },
      run = function(p)
        local want = p.profile
        for _, x in ipairs(profiles()) do
          if x.name:lower() == want:lower() then want = x.dir end
        end
        u.sh { "open", "-n", "-b", id, "--args", "--profile-directory=" .. want }
      end },
  }
  if not o.arc then
    actions[#actions + 1] = { "window", "New Window",
      params = { { "url", "url", opt = true }, { "incognito", "bool", "Private", default = false } },
      run = function(p) u.osa(new, tostring(p.incognito), p.url or "") end }
  end
  actions[#actions + 1] = { "js", "Run JavaScript", params = { { "code", "string" } }, returns = "result of the script",
    summary = "Needs Allow JavaScript from Apple Events", run = function(p) return u.osa(js, p.code) end }

  local sources = {
    { "tabs", "Tabs", returns = "{title, url, window, index, active, incognito}", ttl = 3,
      run = function() return u.jxa(CHROMIUM_TABS, id) or {} end, item = tab },
    { "history", "History", params = { { "query", "string", opt = true }, { "profile", "string", default = "Default" } },
      returns = "{title, url, time}", ttl = 30,
      run = function(p)
        local where = p.query and ("WHERE url LIKE " .. M.like(p.query) .. " OR title LIKE " .. M.like(p.query)) or ""
        local rows = M.sql(profile(p.profile) .. "/History",
          "SELECT title, url, last_visit_time / 1000000 - 11644473600 AS time FROM urls " .. where ..
          " ORDER BY last_visit_time DESC LIMIT 200")
        for _, r in ipairs(rows) do r.subtitle = r.url end
        return rows
      end,
      item = function(r)
        local it = M.page(r)
        it.icon = "symbol:clock"
        it.run = opener(r.url)
        return it
      end },
    { "bookmarks", "Bookmarks", params = { { "profile", "string", default = "Default" } },
      returns = "{title, url, folder}", ttl = 60,
      run = function(p)
        local raw = zwei.fs.read(profile(p.profile) .. "/Bookmarks")
        if not raw then return {} end
        local out = {}
        for _, root in pairs((zwei.json.decode(raw) or {}).roots or {}) do
          if type(root) == "table" then walk(root, "", out) end
        end
        return out
      end,
      item = function(b)
        local it = M.page(b)
        it.icon = "symbol:bookmark"
        it.subtitle = (b.folder ~= "" and (b.folder .. " · ") or "") .. b.url
        it.run = opener(b.url)
        return it
      end },
    { "profiles", "Profiles", returns = "{dir, name, user}", ttl = 300, run = profiles,
      item = function(x)
        return { title = x.name, subtitle = x.user or x.dir, icon = "symbol:person.crop.circle",
                 run = function() u.sh { "open", "-n", "-b", id, "--args", "--profile-directory=" .. x.dir } end }
      end },
  }

  return {
    name = o.name, title = o.title, app = id, url = o.url, summary = o.summary or "Tabs, history, bookmarks and profiles",
    actions = actions, sources = sources,
  }
end

local SAFARI_LIKE_TABS <const> = [[
var app = Application(argv[0]);
if (!app.running()) return [];
var out = [];
app.windows().forEach(function (w) {
  try {
    var names = w.tabs.name(), urls = w.tabs.url(), id = w.id();
    for (var i = 0; i < names.length; i++) out.push({ title: names[i] || "", url: urls[i] || "", window: id, index: i + 1 });
  } catch (e) {}
});
return out;]]

local SAFARI_LIKE_FOCUS <const> = [[
on run argv
  set w to (item 1 of argv) as integer
  tell application id "APP"
    set current tab of window id w to tab ((item 2 of argv) as integer) of window id w
    set index of window id w to 1
    activate
  end tell
end run]]

function M.webkit(id)
  local focus = bake(SAFARI_LIKE_FOCUS, id)
  return {
    tabs = function() return u.jxa(SAFARI_LIKE_TABS, id) or {} end,
    focus = function(w, i) u.osa(focus, w, i) end,
  }
end

return M
