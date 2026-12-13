local HARNESSES <const> = {
  { id = "claude", title = "Claude Code", bin = "claude", setup = "claude", resume = "claude --resume %s" },
  { id = "codex", title = "Codex", bin = "codex", setup = "codex", resume = "codex resume %s" },
  { id = "pi", title = "pi", bin = "pi", setup = "pi", skill_only = true },
  { id = "omp", title = "omp", bin = "omp" },
  { id = "hermes", title = "Hermes", bin = "hermes", paste = true },
  { id = "opencode", title = "OpenCode", bin = "opencode", setup = "opencode", paste = true },
  { id = "cursor-agent", title = "Cursor Agent", bin = "cursor-agent", setup = "cursor" },
  { id = "gemini", title = "Gemini", bin = "gemini", setup = "gemini", flag = "-i" },
}

local IDS <const> = {}
for i, h in ipairs(HARNESSES) do IDS[i] = h.id end

local M <const> = {}
local S <const> = { card = nil, sessions = {}, busy = false }

local function opt() return zwei.opt.agents end

local q <const> = zwei.str.shell

local function harness(id) return zwei.tbl.find(HARNESSES, function(h) return h.id == id end) end
local function setup_kind(h)
  if h.skill_only then return "Skill" end
  return (h.id == "claude" or h.id == "codex") and "Skill and MCP" or "MCP"
end

---Every harness Zwei knows, with whether it is installed.
---@return {id: string, title: string, icon: string, ok: boolean, reason: string?}[]
function M.targets()
  local out = {}
  for _, h in ipairs(HARNESSES) do
    local ok, why = zwei.has("cli:" .. h.bin)
    out[#out + 1] = { id = h.id, title = h.title, icon = "symbol:sparkle", ok = ok, reason = why }
  end
  return out
end

local function write_new(path, text)
  if zwei.fs.exists(path) then return end
  zwei.fs.write(path, text)
end

---Put AGENTS.md and CLAUDE.md (the Zwei plugin guide) in `dir` unless present.
function M.prepare(dir)
  if dir == zwei.paths.config then return end
  local text = zwei.fs.read(zwei.paths.config .. "/AGENTS.md")
    or ("Read " .. zwei.paths.config .. "/AGENTS.md before writing Zwei Lua.\n")
  write_new(dir .. "/AGENTS.md", text)
  write_new(dir .. "/CLAUDE.md", "@AGENTS.md\n")
end

local zwei_cmd <const> = zwei.sys.zwei

---Whether the Zwei skill and MCP server are set up for a harness: true, false, or nil when it has none.
---@async
function M.registered(id)
  local h = harness(id)
  if not (h and h.setup) then return nil end
  local out = zwei_cmd { "editor", "install", h.setup, "--dry-run" }
  if out == nil then return nil end
  return not out:find("would", 1, true)
end

---Install the Zwei skill and register `zwei mcp` with a harness (`zwei editor install`).
---@async
function M.install(id)
  local h = harness(id)
  if not (h and h.setup) then return zwei.toast(id .. " has no MCP or skill support", { kind = "warn" }) end
  local out, err = zwei_cmd { "editor", "install", h.setup }
  if not out then return zwei.toast(err, { kind = "error" }) end
  zwei.toast("Zwei set up for " .. h.title)
end

---Start a harness at `dir`, optionally with a first prompt.
---@async
function M.launch(id, dir, prompt)
  local h = harness(id)
  if not h then error("no harness " .. tostring(id), 0) end
  local ok, why = zwei.has("cli:" .. h.bin)
  if not ok then return zwei.toast(why, { kind = "warn" }) end
  dir = zwei.path.expand(dir or zwei.paths.config)
  local info = zwei.fs.stat(dir)
  if not info or not info.dir then return zwei.toast("Choose an existing folder", { kind = "warn" }) end
  if opt().mcp and h.setup and not h.skill_only and M.registered(id) == false then M.install(id) end
  local cmd = h.bin
  if prompt and prompt ~= "" then
    if h.paste then
      zwei.clip.set(prompt)
      zwei.toast("Prompt copied; paste it into " .. h.title)
    else
      cmd = cmd .. (h.flag and (" " .. h.flag) or "") .. " " .. q(prompt)
    end
  end
  zwei.term(cmd, { dir = dir })
end

---"Open in ▸" entries for every harness; missing ones are disabled with the reason.
---@return zwei.Action[]
function M.menu(dir, prep)
  local out = {}
  for _, t in ipairs(M.targets()) do
    out[#out + 1] = { t.title, icon = t.icon, disabled = not t.ok and t.reason or nil,
                      run = function() if prep then prep() end M.launch(t.id, dir) end }
  end
  return out
end

-- agent tricks (ax)

zwei.has.define("ax", function()
  return zwei.proc.which("ax") ~= nil, "Needs agent tricks (ax) on your PATH", { "Copy Install Command", function()
    zwei.clip.copy(opt().ax_install)
  end }
end)

---Run `ax` with `args` (plus `--json`) and decode its output.
---@async
function M.ax(args)
  local ax = zwei.proc.which("ax")
  if not ax then return nil, "ax is not installed" end
  local argv = { ax }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  argv[#argv + 1] = "--json"
  return zwei.proc.json(argv, { timeout = 60 })
end

local function usage(kind, range)
  local args = { "usage" }
  if kind then args[#args + 1] = kind end
  if range then args[#args + 1], args[#args + 2] = "--range", range end
  for f in (opt().ax_flags or ""):gmatch("%S+") do args[#args + 1] = f end
  return M.ax(args)
end

local function epoch(iso) return zwei.time.date(iso) or 0 end

local function money(v) return string.format("$%.2f", tonumber(v) or 0) end

local function active(s) return os.time() - epoch(s.last) < 600 end

local function short(p) return p and zwei.path.short(p) or "?" end

---Refresh today's usage and sessions in the background.
function M.refresh()
  zwei.has.reset("ax")
  if S.busy or not opt().bar or not zwei.has("ax") then return end
  S.busy = true
  zwei.go(function()
    local r = zwei.all { function() return usage(nil, "today") end, function() return usage("sessions", "today") end }
    S.busy = false
    if r[1] then S.card = r[1] end
    if r[2] then S.sessions = r[2].session_list or {} end
    zwei.bar.update("agents")
  end)
end

---Today's spend, tokens and active sessions from the last refresh.
function M.today()
  local c = S.card
  if not c then return nil end
  local n = 0
  for _, s in ipairs(S.sessions) do if active(s) then n = n + 1 end end
  return { cost = c.total and c.total.cost or 0, tokens = c.total and c.total.tokens or 0, active = n,
           sessions = c.sessions or #S.sessions, burn = c.burn_per_hour }
end

local function open_menu(dir) return require("zwei.builtin.develop").menu(dir) end

local function session_item(s)
  local h = harness(s.harness)
  local live = active(s)
  local proj = s.project
  local function continue()
    if h and h.resume and s.id then
      return zwei.term(string.format(h.resume, q(s.id)), { dir = proj })
    end
    M.launch(h and h.id or opt().harness, proj)
  end
  return {
    title = proj and zwei.path.base(proj) or s.id, icon = live and "symbol:circle.fill" or "symbol:circle",
    subtitle = zwei.str.join(" · ", s.harness or "?", s.model, money(s.cost), zwei.str.compact(s.tokens) .. " tokens",
                             zwei.time.ago(epoch(s.last))),
    mark = live and "running" or nil, badge = live and "Active" or nil, text = s.id,
    action = "Continue", run = continue,
    actions = {
      { "Continue Session", icon = "symbol:arrow.uturn.forward", run = continue },
      { "Open Project", icon = "symbol:folder", disabled = not proj and "No project" or nil,
        run = function() zwei.open(proj) end },
      { "Open Project in", icon = "symbol:arrow.up.forward.app", disabled = not proj and "No project" or nil,
        items = function() return open_menu(proj) end },
      { "Copy Session ID", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(s.id) end },
    },
  }
end

local function sessions_items()
  local r, err = usage("sessions", "today")
  if not r then zwei.fail(err or "Couldn't read sessions") end
  S.sessions = r.session_list or {}
  local list = zwei.tbl.copy(S.sessions)
  table.sort(list, function(a, b) return epoch(a.last) > epoch(b.last) end)
  local out = {}
  for _, s in ipairs(list) do out[#out + 1] = session_item(s) end
  if #out == 0 then out[1] = { title = "No agent sessions today", icon = "symbol:moon.zzz", disabled = "Nothing yet" } end
  return out
end

local RANGES <const> = { today = "Today", ["7d"] = "Last 7 Days", ["30d"] = "Last 30 Days", all = "All Time" }

local function usage_view(range)
  return { title = "Agent Usage · " .. RANGES[range], placeholder = "Search usage", items = function()
    local err
    local r = zwei.all { function() local v, e = usage(nil, range); err = e; return v end,
                         function() return usage("plans") end }
    local c, plans = r[1], r[2]
    if not c then zwei.fail("Couldn't read usage: " .. tostring(err or "ax usage failed")) end
    if range == "today" then S.card = c end
    local switch = {}
    for _, k in ipairs { "today", "7d", "30d", "all" } do
      if k ~= range then switch[#switch + 1] = { RANGES[k], run = function() zwei.push(usage_view(k)) end } end
    end
    local function row(t) t.section, t.actions = t.section or RANGES[range], switch return t end
    local t = c.total or {}
    local out = {
      row { title = money(t.cost) .. " spent", icon = "symbol:dollarsign.circle",
            subtitle = zwei.str.compact(t.tokens) .. " tokens · " .. (t.requests or 0) .. " requests · " .. (c.sessions or 0) .. " sessions" },
    }
    if c.burn_per_hour then out[#out + 1] = row { title = money(c.burn_per_hour) .. " per hour", icon = "symbol:flame" } end
    for _, dim in ipairs { "models", "providers", "tools", "harnesses" } do
      local rows = {}
      for name, v in pairs(type(c[dim]) == "table" and c[dim] or {}) do
        rows[#rows + 1] = { title = name, subtitle = money(v.cost) .. " · " .. zwei.str.compact(v.tokens) .. " tokens", cost = v.cost or 0 }
      end
      table.sort(rows, function(a, b) return a.cost > b.cost end)
      for _, x in ipairs(rows) do
        x.cost = nil
        out[#out + 1] = row { title = x.title, subtitle = x.subtitle, icon = "symbol:chart.bar", section = zwei.str.title(dim) }
      end
    end
    for _, p in ipairs(plans and plans.plans or {}) do
      local parts = {}
      for _, w in ipairs(p.windows or {}) do
        parts[#parts + 1] = string.format("%s %d%%", w.label, math.floor((w.used or 0) * 100 + 0.5))
      end
      out[#out + 1] = row { title = (p.name or p.provider or "?") .. " " .. (p.plan or ""), icon = "symbol:gauge",
                            subtitle = #parts > 0 and table.concat(parts, " · ") or p.state, section = "Plans" }
    end
    return out
  end }
end

local function pick(t, ...)
  for _, k in ipairs { ... } do if t[k] ~= nil and t[k] ~= "" then return t[k] end end
end

local function progress_view(run, dir)
  return { title = "Run " .. run, items = function()
    local r, err = M.ax { "progress", run, "--project", dir }
    if not r then zwei.fail(err or "Couldn't read progress") end
    local list = r.assignments or r.progress or (r[1] and r) or {}
    local out = {}
    for _, a in ipairs(list) do
      local state = pick(a, "state", "status") or "?"
      out[#out + 1] = { title = tostring(pick(a, "title", "name", "assignment", "id") or "?"), subtitle = state,
                        icon = state == "done" and "symbol:checkmark.circle.fill" or "symbol:circle.dotted",
                        text = zwei.json.encode(a) }
    end
    if #out == 0 then out[1] = { title = "No assignments recorded", disabled = true, preview = zwei.json.encode(r, true) } end
    return out
  end }
end

local function runs_items()
  local projects = {}
  local p, err = usage("projects", "30d")
  if not p then zwei.fail("Couldn't read runs: " .. tostring(err)) end
  for dir, v in pairs(p and p.projects or {}) do projects[#projects + 1] = { dir = dir, last = epoch(v.last) } end
  table.sort(projects, function(a, b) return a.last > b.last end)
  local jobs = {}
  for i = 1, math.min(#projects, 12) do
    local dir = projects[i].dir
    jobs[#jobs + 1] = function() return { dir = dir, runs = M.ax { "history", "list", "--project", dir } } end
  end
  local out = {}
  for _, r in ipairs(zwei.all(jobs)) do
    for _, run in ipairs(type(r.runs) == "table" and r.runs or {}) do
      local id = tostring(pick(run, "id", "run", "name") or "?")
      local dir = r.dir
      local resume = function() zwei.term("ax resume " .. q(id), { dir = dir }) end
      out[#out + 1] = {
        title = tostring(pick(run, "title", "task", "goal", "prompt", "id") or id),
        subtitle = zwei.str.join(" · ", zwei.path.base(dir), pick(run, "state", "status"), id),
        icon = "symbol:point.3.connected.trianglepath.dotted", section = short(dir),
        action = "Progress", run = function() zwei.push(progress_view(id, dir)) end,
        actions = {
          { "Resume Run", icon = "symbol:play.fill", run = resume },
          { "Progress", icon = "symbol:list.bullet", run = function() zwei.push(progress_view(id, dir)) end },
          { "Open Project", icon = "symbol:folder", run = function() zwei.open(dir) end },
          { "Open Project in", icon = "symbol:arrow.up.forward.app", items = function() return open_menu(dir) end },
        },
      }
    end
  end
  if #out == 0 then
    out[1] = { title = "No saved runs", icon = "symbol:tray", disabled = "Start one with ax run in a project",
               subtitle = "Checked the " .. math.min(#projects, 12) .. " most recent projects" }
  end
  return out
end

local function folders()
  local out = { { title = "Config", subtitle = short(zwei.paths.config), path = zwei.paths.config, icon = "symbol:gearshape" } }
  for _, p in ipairs(require("zwei.pkg").list()) do
    local spec = require("zwei.pkg").get(p.name).spec
    if spec.path then out[#out + 1] = { title = p.title, subtitle = short(spec.path), path = spec.path, icon = p.icon } end
  end
  local seen = {}
  for _, s in ipairs(S.sessions) do
    if s.project and not seen[s.project] then
      seen[s.project] = true
      out[#out + 1] = { title = zwei.path.base(s.project), subtitle = short(s.project), path = s.project,
                        icon = "symbol:folder", section = "Recent" }
    end
  end
  out[#out + 1] = { title = "Other Folder…", icon = "symbol:folder.badge.plus", path = false }
  return out
end

local function choose_harness(title)
  local list = {}
  for _, t in ipairs(M.targets()) do
    local item = { title = t.title, icon = t.icon, id = t.id, disabled = not t.ok and t.reason or nil }
    if t.id == opt().harness then table.insert(list, 1, item) else list[#list + 1] = item end
  end
  local it = zwei.pick(list, { title = title, placeholder = "Harness" })
  return it and it.id
end

local function choose_folder()
  local it = zwei.pick(folders(), { title = "Folder", placeholder = "Where should it work?" })
  if not it then return nil end
  if it.path == false then
    local p = zwei.ask("Folder", { default = "~/", placeholder = "Path" })
    return p and p ~= "" and zwei.path.expand(p) or nil
  end
  return it.path
end

---Prompt for a task, a harness and a folder, then launch it.
---@async
function M.ask()
  local task = zwei.ask("Ask an agent", { placeholder = "What should it do?" })
  if not task or task == "" then return end
  local id = choose_harness("Ask an Agent")
  if not id then return end
  local dir = choose_folder()
  if dir then M.launch(id, dir, task) end
end

local function harness_items()
  local info = {}
  for _, h in ipairs(M.ax { "harness", "list" } or {}) do info[h.name] = h end
  local jobs = {}
  for i, t in ipairs(M.targets()) do jobs[i] = function() return t.ok and M.registered(t.id) end end
  local reg = zwei.all(jobs)
  local out = {}
  for i, t in ipairs(M.targets()) do
    local h, a = harness(t.id), info[t.id] or info[harness(t.id).bin] or {}
    local bits = {}
    local kind = setup_kind(h)
    if reg[i] == true then bits[#bits + 1] = "Zwei " .. kind .. " ✓"
    elseif reg[i] == false then bits[#bits + 1] = "Zwei " .. kind .. " not set up" end
    if a.skill_installed then bits[#bits + 1] = "ax skill ✓" end
    if a.path then bits[#bits + 1] = short(a.path) end
    out[#out + 1] = {
      title = t.title, icon = t.icon, disabled = not t.ok and t.reason or nil, subtitle = zwei.str.join(" · ", table.unpack(bits)),
      action = "Launch", run = function() local d = choose_folder() if d then M.launch(t.id, d) end end,
      actions = {
        { "Set Up Zwei (" .. kind .. ")", icon = "symbol:wrench.and.screwdriver", disabled = not h.setup and "Not supported" or nil,
          run = function() M.install(t.id) end },
        { "Launch in Config Folder", icon = "symbol:folder.badge.gearshape", run = function() M.launch(t.id, zwei.paths.config) end },
      },
    }
  end
  return out
end

local function bar_menu()
  local s = M.today()
  local out = {}
  if s then
    out[#out + 1] = { money(s.cost) .. " today", detail = zwei.str.compact(s.tokens) .. " tokens", disabled = true }
    out[#out + 1] = { s.active .. " active of " .. s.sessions .. " sessions", disabled = true }
    local live = {}
    for _, x in ipairs(S.sessions) do if active(x) then live[#live + 1] = x end end
    if #live > 0 then out[#out + 1] = "Active" end
    for _, x in ipairs(live) do
      local it = session_item(x)
      out[#out + 1] = { it.title, detail = money(x.cost), icon = "symbol:circle.fill", run = it.run }
    end
  else
    out[#out + 1] = { zwei.has("ax") and "Loading…" or "Install ax to see usage", disabled = true }
  end
  out[#out + 1] = "-"
  out[#out + 1] = { "Ask an Agent…", icon = "symbol:sparkle", run = M.ask }
  out[#out + 1] = { "Sessions…", run = function() zwei.push(M.views.sessions()) zwei.show() end }
  out[#out + 1] = { "Usage…", run = function() zwei.push(usage_view("today")) zwei.show() end }
  out[#out + 1] = { "Runs…", run = function() zwei.push(M.views.runs()) zwei.show() end }
  out[#out + 1] = { "Harnesses…", run = function() zwei.push(M.views.harnesses()) zwei.show() end }
  out[#out + 1] = { "Refresh", icon = "symbol:arrow.clockwise", run = M.refresh }
  return out
end

M.views = {
  sessions = function() return { title = "Agent Sessions", placeholder = "Search sessions", items = sessions_items } end,
  usage = function() return usage_view("today") end,
  runs = function() return { title = "Agent Runs", placeholder = "Search runs", items = runs_items } end,
  harnesses = function() return { title = "Agent Harnesses", placeholder = "Search harnesses", items = harness_items } end,
}

local function root()
  return { title = "Agents", items = {
    { title = "Sessions", icon = "symbol:bubble.left.and.text.bubble.right", run = function() zwei.push(M.views.sessions()) end, keep_open = true },
    { title = "Usage", icon = "symbol:chart.bar", run = function() zwei.push(M.views.usage()) end, keep_open = true },
    { title = "Runs", icon = "symbol:point.3.connected.trianglepath.dotted", run = function() zwei.push(M.views.runs()) end, keep_open = true },
    { title = "Harnesses", icon = "symbol:sparkle", run = function() zwei.push(M.views.harnesses()) end, keep_open = true },
    { title = "Ask an Agent…", icon = "symbol:text.bubble", run = M.ask },
  } }
end

local timer

M.spec = {
  name = "agents", title = "Agents", icon = "symbol:sparkle", order = 85,
  summary = "Coding agents: launch harnesses, set up Zwei's skill and MCP, and watch sessions and spend with ax",
  options = {
    { "harness", "claude", type = "enum", choices = IDS, title = "Preferred Harness" },
    { "terminal", "auto", type = "enum", choices = { "auto", "iterm", "ghostty", "terminal" }, title = "Terminal", hidden = true },
    { "mcp", false, title = "Set Up the Zwei MCP Server Before Launching" },
    { "bar", true, title = "Show Agent Activity in the Menu Bar" },
    { "refresh", 120, type = "int", min = 30, max = 3600, step = 30, unit = "s", title = "Refresh Every" },
    { "ax_flags", "", title = "Extra ax usage Flags", group = "agent tricks" },
    { "ax_install", "go run ./tools/setup", title = "ax Install Command", group = "agent tricks" },
  },
  commands = {
    { "Agents", icon = "symbol:sparkle", keywords = { "ai", "ax", "claude", "codex" }, view = root },
    { "Ask an Agent…", icon = "symbol:text.bubble", keywords = { "ai", "claude", "codex", "prompt" }, run = M.ask },
    { "Agent Sessions", icon = "symbol:bubble.left.and.text.bubble.right", needs = "ax", view = M.views.sessions },
    { "Agent Usage", icon = "symbol:chart.bar", needs = "ax", keywords = { "spend", "tokens", "cost" }, view = M.views.usage },
    { "Agent Runs", icon = "symbol:point.3.connected.trianglepath.dotted", needs = "ax", view = M.views.runs },
    { "Agent Harnesses", icon = "symbol:sparkle", keywords = { "mcp", "skill" }, view = M.views.harnesses },
  },
  bar = {
    id = "agents", name = "Agents", show = "agents.bar", icon = "symbol:sparkle",
    state = function()
      local s = M.today()
      if not zwei.has("ax") then return { hidden = true } end
      if not s then return { title = "", tooltip = "Agents" } end
      return { title = money(s.cost) .. (s.active > 0 and (" · " .. s.active) or ""), active = s.active > 0,
               icon = "symbol:sparkle",
               tooltip = s.active .. " active sessions · " .. zwei.str.compact(s.tokens) .. " tokens today" }
    end,
    menu = bar_menu,
  },
  setup = function()
    if zwei.headless then return end
    local function arm()
      if timer then timer:stop() end
      timer = zwei.timer.every(math.max(30, opt().refresh or 120), M.refresh)
    end
    zwei.option.watch("agents.refresh", arm)
    arm()
    zwei.timer.after(3, M.refresh)
  end,
  teardown = function() if timer then timer:stop() end end,
}

return setmetatable(M.spec, { __index = M })
