local N <const> = _zwei_native
local nl = zwei.nl
local opt = nl.opt

local function has(k)
  local ok, v = pcall(zwei.has, "kit:" .. k)
  return ok and v
end

local function taskapp()
  local o = opt("tasks", "auto")
  if o ~= "auto" then return o end
  if has("todoist") then return "todoist" end
  if has("things") then return "things" end
  return "reminders"
end

local function calapp()
  local o = opt("calendar", "auto")
  if o ~= "auto" then return o end
  return has("fantastical") and "fantastical" or "calendar"
end

local TASK_TITLE <const> = { reminders = "Reminders", todoist = "Todoist", things = "Things" }
local TASK_ICON <const> = { reminders = "bundle:com.apple.reminders", todoist = "bundle:com.todoist.mac.Todoist",
                            things = "bundle:com.culturedcode.ThingsMac" }

local function task_plan(S, m)
  local app = taskapp()
  local d = S.when
  if app == "todoist" then
    return { kit = "todoist", action = "add", params = { text = S.task .. (m.raw.when and (" " .. m.raw.when) or "") } }
  elseif app == "things" then
    local when = d and os.date(d.time and "%Y-%m-%d@%H:%M" or "%Y-%m-%d", d.t) or nil
    return { kit = "things", action = "add", params = { title = S.task, when = when } }
  end
  return { kit = "reminders", action = "add", params = { title = S.task, due = d and d.t or nil } }
end

local function event_plan(S, m)
  if calapp() == "fantastical" then
    return { kit = "fantastical", action = "add", params = { text = S.title .. (m.raw.when and (" " .. m.raw.when) or "") } }
  end
  local d = S.when
  return { kit = "calendar", action = "add", params = { title = S.title, start = d.t, allday = d.allday or false,
                                                         duration = S.length or 3600 } }
end

local function resolve(kind, who)
  if who:find("[@+%d]") then return who end
  local ok, v = pcall(zwei.kit.run, "contacts", kind, { name = who })
  return ok and v or who
end

local function draft(plan, kind)
  return function(S, m)
    local p = m.plan
    p.params.to = resolve(kind, p.params.to)
    nl.exec(p)
  end
end

local function names(list)
  local out = {}
  for i, a in ipairs(list or {}) do out[i] = a.name end
  return out
end

local function quit_all(keep)
  local skip = { ["Zwei"] = true, ["Finder"] = true }
  for _, n in ipairs(keep) do skip[n] = true end
  for _, a in ipairs(zwei.app.running()) do
    if a.regular ~= false and not skip[a.name] then a:quit() end
  end
end

local function appop(op)
  return function(S, m)
    for _, a in ipairs(m.plan.apps) do
      if op == "open" then zwei.app.open(a.path or a.name)
      else
        local r = zwei.app.find(a.name)
        if r then r[op](r) end
      end
    end
  end
end

local function calc()
  local ok, c = pcall(function() return zwei.calc end)
  return ok and type(c) == "table" and c.eval and c or nil
end

local function calc_plan(_, m)
  return { calc = m.text }
end

local ENGINES <const> = { google = "https://www.google.com/search?q=", translate = "https://translate.google.com/?sl=auto&tl=" }

local function cliptext() return zwei.clip.get() or "" end

local intents = {
  { "{d:date}", id = "date", title = "{d}", icon = "symbol:calendar", score = -10, badge = "Date",
    subtitle = function(S)
      local d = S.d
      local rel = zwei.time.ago(d.t)
      return os.date("%A, %B ", d.t) .. os.date("*t", d.t).day .. ", " .. os.date("%Y", d.t) .. (d.time and (" · " .. nl.clock(d.t)) or "")
        .. " · " .. rel
    end,
    act = function(S) return { copy = os.date(S.d.time and "%Y-%m-%d %H:%M" or "%Y-%m-%d", S.d.t) } end,
    run = function(S, m)
      zwei.clip.set(m.plan.copy)
      zwei.toast("Copied " .. m.plan.copy)
    end },

  { "remind me to {task} [{when:date}]", "remind me {when:date} to {task}", "remind me about {task} [{when:date}]",
    "(todo|to-do|task|reminder) {task} [{when:date}]", "(add|new|create) (task|todo|to-do|reminder) [to] {task} [{when:date}]",
    "add {task} to [my] (todo|todos|todo list|tasks|reminders|list) [{when:date}]",
    "(dont|don't) (forget|let me forget) to {task} [{when:date}]",
    id = "task", score = 8,
    title = function(S) return S.task .. (S.when and (" · " .. S.when.label) or "") end,
    subtitle = function() return "New task in " .. TASK_TITLE[taskapp()] end,
    icon = function() return TASK_ICON[taskapp()] end,
    act = task_plan },

  { "(schedule|book|add event|new event|create event|event|calendar|meeting) {title} {when:date} [for {length:duration}]",
    "{title:eventish} {when:date} [for {length:duration}]",
    id = "event", score = 4,
    check = function(S) return not S.when.rel or S.when.rel > 0 end,
    title = function(S) return S.title .. " · " .. S.when.label end,
    subtitle = function() return "New event in " .. (calapp() == "fantastical" and "Fantastical" or "Calendar") end,
    icon = function() return calapp() == "fantastical" and "bundle:com.flexibits.fantastical2.mac" or "bundle:com.apple.iCal" end,
    act = event_plan },

  { "(email|mail|e-mail) {to:contact} [(about|re|regarding|subject)] {subject}",
    "(email|mail|e-mail) {to:contact} (saying|that) {body}", "(email|mail|e-mail|write to) {to:contact}",
    "(write|send) [an] email to {to:contact} [(about|re|regarding)] [{subject}]",
    id = "email", score = 6,
    title = function(S) return "Email " .. S.to .. (S.subject and (" · " .. S.subject) or "") .. (S.body and (" · “" .. S.body .. "”") or "") end,
    subtitle = "Opens a draft in Mail · never sends", icon = "bundle:com.apple.mail",
    act = function(S) return { kit = "mail", action = "compose", params = { to = S.to, subject = S.subject, body = S.body } } end,
    run = draft(nil, "email") },

  { "(message|text|imessage|msg|sms|tell) {to:contact} [(that|saying)] {text}", "(message|text|imessage|msg) {to:contact}",
    "send [a] message to {to:contact} [(saying|that)] [{text}]",
    id = "message", score = 6,
    title = function(S) return "Message " .. S.to .. (S.text and (" · “" .. S.text .. "”") or "") end,
    subtitle = "Opens a draft in Messages · never sends", icon = "bundle:com.apple.MobileSMS",
    act = function(S) return { kit = "messages", action = "compose", params = { to = S.to, text = S.text } } end,
    run = draft(nil, "phone") },

  { "(open|launch|start|run) {apps:apps}", id = "open", score = -20,
    title = function(S) return "Open " .. nl.fmt(S.apps) end, icon = function(S) return "app:" .. (S.apps[1].path or "") end,
    act = function(S) return { op = "open", apps = S.apps, names = names(S.apps) } end, run = appop("open") },
  { "(quit|close|exit|kill) {apps:apps}", id = "quit", later = true,
    title = function(S) return "Quit " .. nl.fmt(S.apps) end, icon = "symbol:xmark.circle",
    act = function(S) return { op = "quit", apps = S.apps, names = names(S.apps) } end, run = appop("quit") },
  { "(quit|close) (all|everything) [apps] (but|except|apart from|other than|besides) {keep:apps}",
    "(quit|close) (all|everything) [apps]", "(quit|close) (everything|all apps)",
    id = "quit_all", later = true,
    title = function(S) return S.keep and ("Quit All Apps Except " .. nl.fmt(S.keep)) or "Quit All Apps" end,
    icon = "symbol:xmark.rectangle",
    act = function(S) return { op = "quit_all", keep = names(S.keep) } end,
    run = function(_, m) quit_all(m.plan.keep) end },
  { "hide {apps:apps}", id = "hide", later = true, title = function(S) return "Hide " .. nl.fmt(S.apps) end,
    icon = "symbol:eye.slash", act = function(S) return { op = "hide", apps = S.apps, names = names(S.apps) } end,
    run = appop("hide") },
  { "hide (all|everything|others|other apps) [(but|except) {keep:apps}]", id = "hide_others",
    title = function(S) return "Hide Others" .. (S.keep and (" · Keep " .. nl.fmt(S.keep)) or "") end,
    icon = "symbol:eye.slash", act = function(S) return { op = "hide_others", keep = names(S.keep) } end,
    run = function(_, m)
      local keep = {}
      for _, n in ipairs(m.plan.keep) do keep[n] = true end
      for _, a in ipairs(zwei.app.running()) do
        if not keep[a.name] and a.name ~= "Zwei" and not a.active then a:hide() end
      end
    end },
  { "(switch to|focus|go to|bring up|show) {app}", id = "focus", score = -15,
    title = function(S) return "Switch to " .. S.app.name end, icon = function(S) return "app:" .. (S.app.path or "") end,
    act = function(S) return { op = "focus", apps = { S.app }, names = { S.app.name } } end, run = appop("open") },

  { "translate {what} [in]to {lang:lang}", "{what} in {lang:lang}", id = "translate", score = -5,
    check = function(S) return S.what ~= nil end,
    title = function(S) return "Translate " .. (S.what:lower() == "clipboard" and "Clipboard" or "“" .. S.what .. "”") .. " to " .. S.lang.name end,
    icon = "symbol:character.bubble",
    act = function(S)
      local text = S.what:lower() == "clipboard" and "{clipboard}" or S.what
      return { url = ENGINES.translate .. S.lang.code .. "&op=translate&text=", text = text }
    end,
    run = function(_, m)
      local text = m.plan.text == "{clipboard}" and cliptext() or m.plan.text
      zwei.open(m.plan.url .. zwei.url.encode(text))
    end },

  { "[what is] {x:pct} of {y:number}", "[what is] {x:number} percent of {y:number}",
    "[convert] {a:number} {u1:unit} (in|to|into|as) {u2:unit}", "[convert] {a:qty} (in|to|into|as) {u2:unit}",
    "[what] time [is it] in {place}", "what time is it in {place}", "{t:time} {place} (in|to) {place2}",
    "(days|weeks|hours|months) (until|till|to|before|since) {d:date}", "how (many|long) [days|weeks] (until|till|to|since) {d:date}",
    "what day (is|was|will be|does) {d:date} [fall on]", "(sqrt|square root of|cube root of) {x:number}",
    "(calculate|calc|compute|what is|whats) {expr:math}", "{expr:math}",
    id = "calc", show = false, badge = "Calculator", icon = "symbol:equal.square",
    title = function(_, m)
      local c = calc()
      if c then
        local ok, v = pcall(c.eval, m.text)
        if ok and v then return type(v) == "table" and (v.title or v.text or tostring(v.value)) or tostring(v) end
      end
      return "Calculate “" .. m.text .. "”"
    end,
    act = calc_plan,
    run = function(_, m)
      local c = calc()
      local v = c and c.eval(m.text)
      if v then zwei.clip.set(type(v) == "table" and (v.text or tostring(v.value)) or tostring(v)) end
    end },
}

nl.slot("eventish", function(l, orig, w, i)
  local EV = { lunch = 1, dinner = 1, breakfast = 1, brunch = 1, coffee = 1, meeting = 1, meet = 1, call = 1, drinks = 1,
               appointment = 1, appt = 1, standup = 1, sync = 1, ["1:1"] = 1, interview = 1, party = 1, date = 1, gym = 1,
               workout = 1, class = 1, lecture = 1, flight = 1, doctor = 1, dentist = 1, haircut = 1, review = 1,
               demo = 1, birthday = 1, dinner_ = 1, game = 1, concert = 1, movie = 1, yoga = 1, run = 1, session = 1 }
  if EV[w[i]] then return orig end
end, { max = 8, lazy = true })

nl.slot("pct", function(l) return tonumber(l:match("^([%d.]+)%%$")) end, { max = 1 })
nl.slot("qty", function(l) return l:match("^%$?[%d.,]+%a+$") or l:match("^%$[%d.,]+$") end, { max = 1 })
nl.slot("unit", function(l) return #l <= 12 and l:match("^[%a/°$€£¥%.]+$") end, { max = 2 })
nl.slot("math", function(l)
  if l:find("^[%d%s%.%+%-%*/%^%%()]+$") and l:find("%d%s*[%+%-%*/%^]") then return l end
  if l:find("^sqrt") or l:find("^%a+%(") then return l end
end, { max = 12 })

local SCHED = { "{what} {when:date}", id = "later", score = -6, icon = "symbol:clock.badge",
  check = function(S, m)
    local d = S.when
    if not d or (d.rel and d.rel < 60) or d.t <= os.time() then return false end
    local inner = nl.parse(S.what, { later = true, limit = 1 })[1]
    if not inner then return false end
    S.inner = inner
    return true
  end,
  title = function(S) return S.inner.title .. " · " .. S.when.label end,
  subtitle = function(S) return S.when.recur and "Repeats · Scheduled Actions lists it" or ("Runs " .. zwei.time.ago(S.when.t)) end,
  act = function(S, m) return { later = S.inner.text, when = m.raw.when, t = S.when.t, plan = S.inner.plan } end,
  run = function(S, m)
    nl.later(m.plan.later, m.plan.when)
    zwei.toast("Scheduled · " .. S.when.label)
  end }
intents[#intents + 1] = SCHED

-- launcher

local corpus_ready = false

local function index()
  local pkg = require("zwei.pkg")
  local list = {}
  for id, e in pairs(pkg.commands()) do
    local kw = e.item.keywords
    if type(kw) == "table" then kw = table.concat(kw, " ") end
    list[#list + 1] = { id = id, text = e.item.title, keys = kw or "" }
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  local items = {}
  for i, c in ipairs(list) do items[i] = { id = c.id, text = c.text .. " " .. c.keys } end
  nl.index("commands", items)
  corpus_ready = true
end

local function proxy(hit, q)
  local e = require("zwei.pkg").commands()[hit.id]
  if not e or e.item.disabled then return nil end
  if e.spec.when then
    local ok, visible = pcall(e.spec.when)
    if not ok or not visible then return nil end
  end
  local it = zwei.tbl.copy(e.item)
  it.subtitle = it.subtitle or ("Matches “" .. q .. "”")
  it.score, it.badge = -30 + 50 * math.min(1, hit.score), "Suggested"
  return it
end

local function item(m)
  local spec = m.spec
  return {
    id = "nl:" .. m.id, title = m.title, subtitle = m.subtitle, icon = m.icon or "symbol:sparkles",
    score = 30 + m.score, badge = spec.badge, keep_open = spec.keep_open,
    run = function()
      local ok, err = pcall(nl.run, m)
      if not ok then zwei.toast(tostring(err):gsub("^[^\n]-:%d+: ", ""), { kind = "error" }) end
    end,
    actions = spec.actions and spec.actions(m.slots, m) or nil,
  }
end

local function query(text, ctx)
  if not opt("enabled", true) then return {} end
  local out, strong = {}, false
  local ms = nl.parse(text, { limit = 4 })
  for _, m in ipairs(ms) do
    if m.spec.show ~= false then
      out[#out + 1] = item(m)
      if m.score >= 60 then strong = true end
    elseif m.score >= 60 then
      strong = true
    end
  end
  local semantic = opt("semantic", true) and not strong and #text >= 3 and text:find("%a")
  if semantic then
    if not corpus_ready then index() end
    for _, h in ipairs(nl.similar(text, "commands", { k = 4 })) do
      if h.score >= 0.5 then out[#out + 1] = proxy(h, text) end
    end
  end
  ctx.set(out)
  if zwei.headless or not semantic then return end
  zwei.wait(0.08)
  if opt("embeddings", true) then
    local hits = nl.similar(text, "commands", { k = 4, deep = true })
    local seen = {}
    for _, o in ipairs(out) do seen[o.id] = o end
    local add = false
    for _, h in ipairs(hits) do
      if h.score >= 0.45 then
        local p = proxy(h, text)
        if p and not seen[p.id] then
          out[#out + 1] = p
          add = true
        elseif p and seen[p.id] then
          seen[p.id].score = math.max(seen[p.id].score, p.score)
          add = true
        end
      end
    end
    if add then ctx.set(out) end
  end
  if #out == 0 and opt("spell", true) and #text >= 4 then
    local fix = nl.spell(text)
    if fix and fix:lower() ~= text:lower() then
      ctx.set { { id = "nl:spell", title = "Did you mean “" .. fix .. "”?", icon = "symbol:text.magnifyingglass",
                  subtitle = "Search for “" .. fix .. "” instead", score = -65, keep_open = true,
                  run = function() zwei.query(fix) return false end } }
    end
  end
end

local function scheduled()
  local items = {}
  for _, e in ipairs(nl.scheduled()) do
    items[#items + 1] = {
      title = e.text, subtitle = (e.label or "") .. " · " .. zwei.time.ago(e.t), icon = "symbol:clock.badge",
      actions = { { "Cancel", key = "cmd+backspace", icon = "symbol:xmark", run = function() nl.cancel(e.id) zwei.refresh() end } },
      run = function() nl.cancel(e.id) zwei.toast("Cancelled") end,
    }
  end
  if #items == 0 then items[1] = { title = "Nothing scheduled", subtitle = "Try “dark mode on at sunset”", disabled = "Nothing scheduled" } end
  return items
end

return {
  name = "nl", title = "Natural Language", icon = "symbol:text.bubble", order = 21,
  summary = "Plain English commands, dates, paraphrase matching and spelling hints",
  options = {
    { "enabled", true, title = "Understand Plain English", group = "Intents" },
    { "tasks", "auto", choices = { "auto", "reminders", "todoist", "things" }, title = "Tasks Go To", group = "Intents" },
    { "calendar", "auto", choices = { "auto", "fantastical", "calendar" }, title = "Events Go To", group = "Intents" },
    { "native", true, title = "Use macOS Date Detection", group = "Intents" },
    { "semantic", true, title = "Match Paraphrases", group = "Matching" },
    { "embeddings", true, title = "Use On-Device Embeddings", group = "Matching" },
    { "spell", true, title = "Suggest Spelling Fixes", group = "Matching" },
    { "location", "", title = "Location for Sunrise and Sunset", group = "Schedule", type = "string" },
  },
  intents = intents,
  sources = {
    { name = "nl", title = "Natural Language", icon = "symbol:text.bubble", min_query = 2, query = query, frecency = false },
  },
  commands = {
    { "Scheduled Actions", icon = "symbol:clock.badge", keywords = { "later", "schedule", "timer" },
      view = function() return { title = "Scheduled Actions", items = scheduled } end },
  },
  events = {
    ["pkg.change"] = function() corpus_ready = false end,
  },
  setup = function()
    nl.rearm()
    if not zwei.headless then zwei.timer.after(3, index) end
  end,
}
