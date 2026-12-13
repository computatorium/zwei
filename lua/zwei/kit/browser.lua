-- Shared builders for browser kits (not a kit itself).
local K = require "zwei.kit"
local u = K.util

local M = { closed = 0 } -- closed counts tabs closed through Zwei, so tab caches know to reread

-- Bundle id → { kit = name, family = "chrome" | "arc" | "safari" | nil } for every loaded browser kit.
local apps, loaded = {}, false

local function home(p) return zwei.path.expand("~/Library/Application Support/" .. p) end

---Rows from a snapshot of another app's database; `{}` when it doesn't exist. Raises on a bad query.
function M.sql(db, sql, params)
  local rows, err = zwei.sql.read(db, sql, params)
  if not rows then error("Can't read " .. zwei.path.base(db) .. ": " .. tostring(err), 0) end
  return rows
end

---A LIKE pattern (with `ESCAPE '\'`) matching text that contains `q`, for a bound parameter.
function M.contains(q) return q and "%" .. q:gsub("[\\%%_]", "\\%0") .. "%" end

function M.page(row)
  local title = (row.title and row.title ~= "") and row.title or row.url
  return {
    title = title, subtitle = row.subtitle or row.url, url = row.url, text = row.url, keywords = { row.url },
    actions = { { "Copy URL", key = "cmd+c", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(row.url) end } },
  }
end

---Running bundle ids, most recently used first.
function M.recent()
  local out, seen = {}, {}
  for _, list in ipairs { zwei.win.switcher.mru(), zwei.app.running() } do
    for _, a in ipairs(list) do
      if a.id and not seen[a.id] then seen[a.id], out[#out + 1] = true, a.id end
    end
  end
  return out
end

---The variant to act on: the most recently used running one, else the first installed.
function M.pick(ids)
  for _, id in ipairs(M.recent()) do
    if zwei.tbl.index(ids, id) then return id end
  end
  return zwei.tbl.find(ids, function(id) return zwei.has("app:" .. id) end) or ids[1]
end

local function running(ids)
  local live = M.recent()
  return zwei.tbl.filter(ids, function(id) return zwei.tbl.index(live, id) ~= nil end)
end

local function load()
  if not loaded then
    for _, name in ipairs(K.members("Browsers")) do K.title(name) end
    loaded = true
  end
  return apps
end

---`{kit, family}` for a browser's bundle id; family is set when its tabs are scriptable.
function M.find(id) return load()[id] end

---Bundle id → scripting family ("chrome", "arc" or "safari") for every tab-scriptable browser.
function M.scripting()
  local out = {}
  for id, a in pairs(load()) do out[id] = a.family end
  return out
end

local TABS <const> = [[
var app = Application(argv[0]), safari = argv[1] === "safari", out = [];
if (!app.running()) return out;
app.windows().forEach(function (w) {
  var id, name, titles, urls, ids = [], active = -1, mode = "";
  try {
    id = w.id(); urls = w.tabs.url(); titles = safari ? w.tabs.name() : w.tabs.title();
  } catch (e) { return; }
  try { name = w.name(); } catch (e) {}
  try { ids = w.tabs.id() || []; } catch (e) {}
  try { active = safari ? w.currentTab().index() : w.activeTabIndex(); }
  catch (e) { try { active = ids.indexOf(w.activeTab.id()) + 1; } catch (e2) {} }
  try { mode = w.mode(); } catch (e) {}
  for (var i = 0; i < urls.length; i++) {
    out.push({ title: titles[i] || "", url: urls[i] || "", tab_id: ids[i] == null ? null : String(ids[i]),
               window: id, window_title: name || "", index: i + 1,
               active: active === i + 1, incognito: mode === "incognito" });
  }
});
return out;]]

local FRONT <const> = [[
var app = Application(argv[0]), safari = argv[1] === "safari";
if (!app.running() || app.windows.length === 0) return null;
var t = safari ? app.windows[0].currentTab : app.windows[0].activeTab;
return { title: safari ? t.name() : t.title(), url: t.url() };]]

local AT <const> = "set w to (item 1 of argv) as integer\nset i to (item 2 of argv) as integer\n"
local CHROME_JS <const> = 'tell application id "APP" to return execute active tab of front window javascript (item 1 of argv)'

local SCRIPTS <const> = {
  chrome = {
    focus = AT .. 'tell application id "APP"\nset active tab index of window id w to i\nset index of window id w to 1\nactivate\nend tell',
    js = CHROME_JS,
  },
  arc = { focus = AT .. 'tell application id "APP"\ntell tab i of window id w to select\nactivate\nend tell', js = CHROME_JS },
  safari = {
    focus = AT .. 'tell application id "APP"\nset current tab of window id w to tab i of window id w\nset index of window id w to 1\n' ..
            'activate\nend tell',
    js = 'tell application id "APP" to return do JavaScript (item 1 of argv) in current tab of front window',
  },
}

local CLOSE <const> = AT .. 'tell application id "APP" to close tab i of window id w'

local SELECT <const> = [[
set wanted to item 3 of argv
set wantedURL to item 4 of argv
set wantedTitle to item 5 of argv
tell application id "APP"
  if not running then return "missing"
  if not (exists window id w) then return "missing"
  set hit to 0
  if wanted is not "" then
    set j to 0
    repeat with tabRef in tabs of window id w
      set j to j + 1
      set thisID to id of tabRef
      if (thisID as text) is wanted then
        set hit to j
        set picked to tab id thisID of window id w
        exit repeat
      end if
    end repeat
  else
    if wantedURL is "" then return "missing"
    set j to 0
    considering case
      repeat with tabRef in tabs of window id w
        set j to j + 1
        set tabURL to URL of tabRef
        set tabTitle to TAB_TITLE of tabRef
        if tabURL is missing value then set tabURL to ""
        if tabTitle is missing value then set tabTitle to ""
        if tabURL is wantedURL and tabTitle is wantedTitle then
          if hit is not 0 then return "missing"
          set hit to j
        end if
      end repeat
    end considering
  end if
  if hit is 0 then return "missing"
  if wanted is "" then
    set picked to tab hit of window id w
    considering case
      if URL of picked is not wantedURL or TAB_TITLE of picked is not wantedTitle then return "missing"
    end considering
  end if
  OPERATION
  return "ok"
end tell]]

local LOOKUP_FOCUS <const> = {
  chrome = "set active tab index of window id w to hit\nset index of window id w to 1\nactivate",
  arc = "tell picked to select\nactivate",
  safari = "set current tab of window id w to picked\nset index of window id w to 1\nactivate",
}

local NEW <const> = [[
tell application id "APP"
  if (item 1 of argv) is "true" then
    set w to make new window with properties {mode:"incognito"}
  else
    set w to make new window
  end if
  if (item 2 of argv) is not "" then set URL of active tab of w to item 2 of argv
  activate
end tell]]

---Runs an AppleScript body against one app; "APP" in it stands for the bundle id.
function M.tell(id, body, ...)
  assert(type(id) == "string" and id:match("^[%w.-]+$"), "not a bundle id: " .. tostring(id))
  return u.osa("on run argv\n" .. body:gsub("APP", function() return id end) .. "\nend run", ...)
end

local function family(id) return (M.find(id) or {}).family end

---A running browser's front tab: `{title, url}`, or nil with no window.
function M.front(id) return u.jxa(FRONT, id, family(id)) end

---Open tabs of a running browser: `{title, url, window, window_title, index, active, incognito, app}`.
function M.tabs(id)
  local rows = u.jxa(TABS, id, family(id)) or {}
  for _, t in ipairs(rows) do t.app, t.snapshot = id, true end
  return rows
end

local function select_tab(t, close)
  local fam = family(t.app)
  local op = close and "close picked" or LOOKUP_FOCUS[fam]
  local body = SELECT:gsub("TAB_TITLE", fam == "safari" and "name" or "title"):gsub("OPERATION", op)
  if M.tell(t.app, AT .. body, t.window, t.index, t.tab_id or "", t.url, t.title) ~= "ok" then
    zwei.refresh()
    error("The tab changed. Search again.", 0)
  end
end

function M.focus(t)
  if t.snapshot then return select_tab(t, false) end
  M.tell(t.app, SCRIPTS[family(t.app)].focus, t.window, t.index)
end

function M.close(t)
  if t.snapshot then select_tab(t, true) else M.tell(t.app, CLOSE, t.window, t.index) end
  M.closed = M.closed + 1
  zwei.refresh()
end

---A launcher item for a tab row: Return switches to it.
function M.tab(t)
  local it = M.page(t)
  it.tab = t
  it.id = "browser-tab:" .. t.app .. ":" .. t.window .. ":" .. (t.tab_id or t.index)
  it.badge = t.incognito and "incognito" or (t.active and "active" or nil)
  it.run = function() M.focus(t) end
  it.actions[#it.actions + 1] = { "Close Tab", key = "cmd+w", icon = "symbol:xmark", keep_open = true,
                                 run = function() M.close(t) end }
  return it
end

local AUTOMATION <const> = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"

---Gives a failed row (`disabled`) a fix when the cause is the Automation permission.
function M.fixable(it)
  if it.disabled and it.disabled:find("Automation", 1, true) then
    it.action, it.fix = "Open Automation Settings", function() zwei.open(AUTOMATION) end
  end
  return it
end

local function visit(ids, icon)
  return function(r)
    local it = M.page(r)
    it.icon, it.time = icon, r.time
    if (r.folder or "") ~= "" then it.subtitle = r.folder .. " · " .. r.url end
    it.run = function() u.open(M.pick(ids), r.url) end
    return it
  end
end

local function open(ids)
  return { "open", "Open URL", params = { { "url", "url" } }, run = function(p) u.open(M.pick(ids), p.url) end }
end

local AT_TAB <const> = { { "window", "number" }, { "index", "number" },
                         { "app", "string", opt = true, hint = "bundle id; the running one when empty" },
                         { "tab_id", "string", "Tab ID", opt = true, hint = "identify the tab if its position changes" } }

-- The kit shared by every browser whose tabs are scriptable.
local function scripted(o, ids, fam)
  for _, id in ipairs(ids) do apps[id] = { kit = o.name, family = fam } end
  local function front() return M.front(M.pick(ids)) or {} end
  local function at(p)
    local app = (p.app or "") ~= "" and p.app or M.pick(ids)
    assert(zwei.tbl.index(ids, app), ("%s is not a %s bundle id"):format(tostring(app), o.title))
    local w, i = math.tointeger(p.window), math.tointeger(p.index)
    if not w or not i or i < 1 then error("Enter a window ID and a positive tab index", 0) end
    return { window = w, index = i, app = app, snapshot = p.snapshot or p.tab_id ~= nil,
             tab_id = p.tab_id, url = p.url or "", title = p.title or "" }
  end
  local actions = {
    open(ids),
    { "front", "Current Tab", returns = "{title, url} or nil", run = function() return M.front(M.pick(ids)) end },
    { "url", "Current URL", returns = "URL of the front tab", run = function() return front().url end },
    { "title", "Current Title", returns = "title of the front tab", run = function() return front().title end },
    { "focus", "Switch to Tab", params = AT_TAB, run = function(p) M.focus(at(p)) end },
    { "close", "Close Tab", params = AT_TAB, run = function(p) M.close(at(p)) end },
  }
  if o.js ~= false then
    actions[#actions + 1] = { "js", "Run JavaScript", params = { { "code", "string" } }, returns = "result of the script",
      summary = fam == "safari" and "Needs Develop › Allow JavaScript from Apple Events" or "Needs Allow JavaScript from Apple Events",
      run = function(p) return M.tell(M.pick(ids), SCRIPTS[fam].js, p.code) end }
  end
  return {
    name = o.name, title = o.title, app = ids, url = o.url, summary = o.summary, actions = actions,
    sources = {
      { "tabs", "Tabs", returns = "{title, url, window, window_title, index, tab_id, active, incognito, app}", ttl = 3,
        run = function()
          local out = {}
          for _, id in ipairs(running(ids)) do
            for _, t in ipairs(M.tabs(id)) do out[#out + 1] = t end
          end
          return out
        end,
        item = M.tab },
    },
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

local function state(root)
  local raw = zwei.fs.read(root .. "/Local State")
  local s = raw and zwei.json.decode(raw)
  return type(s) == "table" and type(s.profile) == "table" and s.profile or {}
end

-- A profile folder name from a folder or display name; nil when it's empty.
local function resolve(s, want)
  if (want or "") == "" then return nil end
  for key, p in pairs(s.info_cache or {}) do
    if want:lower() == (p.name or ""):lower() or want:lower() == key:lower() then return key end
  end
  if want == "." or want == ".." or want:find("[/%z]") then error("Enter a browser profile name", 0) end
  return want
end

-- The last-used folder when unspecified, else Default or the root (Opera).
local function folder(root, want)
  local s = state(root)
  local dir = resolve(s, want)
  if dir then
    local path = root .. "/" .. dir
    local st = zwei.fs.stat(path)
    if st and st.dir then return path end
    error("Browser profile not found: " .. want, 0)
  end
  for _, d in ipairs { s.last_used or "", "Default" } do
    if d ~= "" and zwei.fs.exists(root .. "/" .. d) then return root .. "/" .. d end
  end
  return root
end

local PROFILE <const> = { "profile", "string", opt = true, hint = "folder or name; the last used when empty" }

---Chromium-family kit: `apps` lists `{bundle id, data folder under Application Support}`, stable build first.
function M.chromium(o)
  local ids, dirs = {}, {}
  for i, a in ipairs(o.apps) do ids[i], dirs[a[1]] = a[1], home(a[2]) end
  o.summary = o.summary or "Tabs, history, bookmarks and profiles"
  local k = scripted(o, ids, o.arc and "arc" or "chrome")
  local function root() return dirs[M.pick(ids)] end
  local function launch(id, dir)
    if not dir or dir == "" then return u.sh { "open", "-n", "-b", id } end
    u.sh { "open", "-n", "-b", id, "--args", "--profile-directory=" .. dir }
  end

  local function profiles()
    local out = {}
    local id = M.pick(ids)
    for key, p in pairs(state(dirs[id]).info_cache or {}) do
      out[#out + 1] = { app = id, dir = key, name = p.name or key, user = (p.user_name or "") ~= "" and p.user_name or nil }
    end
    table.sort(out, function(a, b) return a.dir < b.dir end)
    return out
  end

  local a = k.actions
  a[#a + 1] = { "profile", "Open Profile", params = { { "profile", "string", hint = "Default, Profile 1, … or its name" } },
    run = function(p)
      local id = M.pick(ids)
      launch(id, zwei.path.base(folder(dirs[id], p.profile)))
    end }
  if not o.arc then
    a[#a + 1] = { "window", "New Window",
      params = { { "url", "url", opt = true }, { "incognito", "bool", "Private", default = false } },
      run = function(p) M.tell(M.pick(ids), NEW, tostring(p.incognito), p.url or "") end }
  end

  local s = k.sources
  s[#s + 1] = { "history", "History", params = { { "query", "string", opt = true }, PROFILE },
    returns = "{title, url, time}", ttl = 30,
    run = function(p)
      local where = p.query and [[WHERE url LIKE ?1 ESCAPE '\' OR title LIKE ?1 ESCAPE '\']] or ""
      return M.sql(folder(root(), p.profile) .. "/History",
        "SELECT title, url, last_visit_time / 1000000 - 11644473600 AS time FROM urls " .. where ..
        " ORDER BY last_visit_time DESC LIMIT 200", { M.contains(p.query) })
    end,
    item = visit(ids, "symbol:clock") }
  s[#s + 1] = { "bookmarks", "Bookmarks", params = { PROFILE }, returns = "{title, url, folder}", ttl = 60,
    run = function(p)
      local raw = zwei.fs.read(folder(root(), p.profile) .. "/Bookmarks")
      local out, roots = {}, raw and (zwei.json.decode(raw) or {}).roots or {}
      for _, k in ipairs { "bookmark_bar", "other", "synced" } do
        if type(roots[k]) == "table" then walk(roots[k], "", out) end
      end
      return out
    end,
    item = visit(ids, "symbol:bookmark") }
  s[#s + 1] = { "profiles", "Profiles", returns = "{app, dir, name, user}", ttl = 300, run = profiles,
    item = function(x)
      return { title = x.name, subtitle = x.user or x.dir, icon = "symbol:person.crop.circle",
               run = function() launch(x.app, x.dir) end }
    end }
  return k
end

---Safari-like kit (Safari's scripting dictionary): `apps` lists bundle ids, stable build first.
function M.webkit(o)
  o.summary = o.summary or "Open URLs and switch tabs"
  return scripted(o, o.apps, "safari")
end

---Gecko-family kit (no tab scripting): `apps` lists bundle ids, `dir` the folder holding `Profiles`.
function M.gecko(o)
  local ids, dir = o.apps, home(o.dir .. "/Profiles")
  for _, id in ipairs(ids) do apps[id] = { kit = o.name } end

  local function places()
    local best, mtime
    for _, p in ipairs(zwei.fs.glob(dir .. "/*/places.sqlite")) do
      local st = zwei.fs.stat(p)
      if st and (not mtime or st.mtime > mtime) then best, mtime = p, st.mtime end
    end
    return best
  end

  local function query(sql, params) local db = places() return db and M.sql(db, sql, params) or {} end

  return {
    name = o.name, title = o.title, app = ids, url = o.url,
    summary = o.summary or "Open URLs, private windows, history and bookmarks",
    actions = {
      open(ids),
      { "private", "New Private Window", params = { { "url", "url", opt = true } },
        run = function(p) u.sh { "open", "-n", "-b", M.pick(ids), "--args", "--private-window", p.url } end },
    },
    sources = {
      { "history", "History", params = { { "query", "string", opt = true } }, returns = "{title, url, time}", ttl = 30,
        run = function(p)
          local where = p.query and [[AND (url LIKE ?1 ESCAPE '\' OR title LIKE ?1 ESCAPE '\')]] or ""
          return query("SELECT title, url, last_visit_date / 1000000 AS time FROM moz_places WHERE last_visit_date " ..
                       "IS NOT NULL " .. where .. " ORDER BY last_visit_date DESC LIMIT 200", { M.contains(p.query) })
        end,
        item = visit(ids, "symbol:clock") },
      { "bookmarks", "Bookmarks", returns = "{title, url}", ttl = 60,
        run = function()
          return query("SELECT b.title AS title, p.url AS url FROM moz_bookmarks b JOIN moz_places p ON b.fk = p.id " ..
                       "WHERE b.type = 1 AND p.url NOT LIKE 'place:%' ORDER BY b.lastModified DESC")
        end,
        item = visit(ids, "symbol:bookmark") },
    },
  }
end

return M
