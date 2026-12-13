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
    local text = zwei.str.join(" ", S.title, m.raw.when, m.raw.length and ("for " .. m.raw.length))
    return { kit = "fantastical", action = "add", params = { text = text } }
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

local ENGINES <const> = { google = "https://www.google.com/search?q=", translate = "https://translate.google.com/?sl=auto&tl=" }

local function cliptext() return zwei.clip.get() or "" end

local W <const> = zwei.time.zone
local HERE <const> = { here = true, ["local"] = true, ["my time"] = true, ["local time"] = true }
local SPAN <const> = { days = 86400, day = 86400, weeks = 604800, week = 604800, hours = 3600, hour = 3600,
                       minutes = 60, mins = 60, months = "month", month = "month" }

local function num(x)
  if x ~= x or math.abs(x) == math.huge then return "∞" end
  if math.abs(x) < 1e15 and x == math.floor(x) then return string.format("%d", x) end
  return (string.format("%.6f", x):gsub("0+$", ""):gsub("%.$", ""))
end

local function copied(_, m) zwei.clip.copy(m.plan.copy) end

local function long(t) return zwei.time.stamp(t, "long") end

local function noon(t)
  local x = os.date("*t", t)
  x.hour, x.min, x.sec = 12, 0, 0
  return os.time(x)
end

local function away(t)
  local n = math.floor((noon(t) - noon(os.time())) / 86400 + 0.5)
  if n == 0 then return "Today" end
  if n == 1 then return "Tomorrow" end
  if n == -1 then return "Yesterday" end
  return n > 0 and ("In " .. n .. " days") or (-n .. " days ago")
end

local function plural(n, unit)
  unit = unit:gsub("s$", ""):gsub("^min$", "minute")
  return num(n) .. " " .. unit .. (n == 1 and "" or "s")
end

local function span(S)
  local name = (S.unit or "days"):lower()
  local u, d, now = SPAN[name], S.d, os.time()
  local n
  if u == "month" then
    local a, b = os.date("*t", now), os.date("*t", d.t)
    n = (b.year - a.year) * 12 + (b.month - a.month) + (b.day - a.day) / 30.44
    n = math.floor(math.abs(n) * 10 + 0.5) / 10
  elseif u >= 86400 then
    n = math.abs(math.floor((noon(d.t) - noon(now)) / 86400 + 0.5)) * 86400 / u
    n = math.floor(n * 10 + 0.5) / 10
  else
    local at = d.t
    if not d.time then
      local x = os.date("*t", at)
      x.hour, x.min, x.sec = 0, 0, 0
      at = os.time(x)
    end
    n = math.abs(at - now) / u
    n = u == 60 and math.floor(n + 0.5) or math.floor(n * 10 + 0.5) / 10
  end
  return plural(n, name)
end

local function zone(place, loose)
  local id = W.find(place, loose)[1]
  return id and W.at(id) or nil
end

local function ahead(off)
  if off == 0 then return "Same time as here" end
  local h = math.abs(off) / 3600
  local n = h % 1 == 0 and string.format("%d", h) or string.format("%.1f", h)
  return n .. (h == 1 and " hour " or " hours ") .. (off > 0 and "ahead" or "behind")
end

local function day(from, to, at)
  local a = os.date("!%Y%m%d", from.t + (W.offset(from.id, from.t) or 0))
  local b = to and os.date("!%Y%m%d", to.t + (W.offset(to.id, to.t) or 0)) or os.date("%Y%m%d", at)
  if a == b then return "" end
  return b > a and " · next day" or " · previous day"
end

local intents = {
  { "{d:date}", id = "date", title = "{d}", icon = "symbol:calendar", score = -10, badge = "Date",
    subtitle = function(S)
      local d = S.d
      local rel = zwei.time.ago(d.t)
      return long(d.t) .. (d.time and (" · " .. nl.clock(d.t)) or "")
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
    check = function(S) return S.when.t > os.time() end,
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

  { "{unit:word} (until|till|to|before|since) {d:date}", "how (many|long) [{unit:word}] (until|till|to|before|since) {d:date}",
    id = "until", score = 12, badge = "Date", icon = "symbol:calendar.badge.clock",
    check = function(S, m)
      if not SPAN[(S.unit or "days"):lower()] then return false end
      if m.text:lower():find("since", 1, true) and S.d.t > os.time() and not m.text:find("%d%d%d%d") then
        local x = os.date("*t", S.d.t)
        x.year = x.year - 1
        S.d = { t = os.time(x), time = S.d.time, label = nl.label { t = os.time(x), time = S.d.time } }
      end
      return true
    end,
    title = function(S) return span(S) end,
    subtitle = function(S) return (S.d.t >= os.time() and "Until " or "Since ") .. S.d.label end,
    act = function(S) return { copy = span(S) } end, run = copied },
  { "what [day|weekday] (is|was|will be|does) {d:date} [fall on]", "(which|what) (day|weekday) [of the week] (is|was) {d:date}",
    id = "weekday", score = 12, badge = "Date", icon = "symbol:calendar",
    title = function(S) return os.date("%A", S.d.t) end,
    subtitle = function(S) return long(S.d.t) .. " · " .. away(S.d.t) end,
    act = function(S) return { copy = os.date("%A", S.d.t) } end, run = copied },

  { "[what] time [is it] (in|at) {place}", "what time is it (in|at) {place}", "(current|local) time (in|at) {place}",
    "what is the time in {place}", "whats the time in {place}",
    id = "clock", score = 12, badge = "World Clock", icon = "symbol:globe",
    check = function(S) S.z = zone(S.place, true) return S.z ~= nil end,
    title = function(S) return S.z.time .. " in " .. S.z.city end,
    subtitle = function(S) return S.z.wday .. " · " .. ahead(S.z.offset) .. (S.z.abbr ~= "" and (" · " .. S.z.abbr) or "") end,
    act = function(S) return { copy = S.z.time } end, run = copied },
  { "{place} time", id = "clock_short", score = 6, badge = "World Clock", icon = "symbol:globe",
    check = function(S) S.z = zone(S.place) return S.z ~= nil end,
    title = function(S) return S.z.time .. " in " .. S.z.city end,
    subtitle = function(S) return S.z.wday .. " · " .. ahead(S.z.offset) .. (S.z.abbr ~= "" and (" · " .. S.z.abbr) or "") end,
    act = function(S) return { copy = S.z.time } end, run = copied },
  { "{t:time} [in] {place} [time] (in|to|into) {place2} [time]", "{t:time} [in] {place} time",
    id = "clock_convert", score = 14, badge = "World Clock", icon = "symbol:globe",
    check = function(S)
      local from = zone(S.place, true)
      local to = S.place2 and zone(S.place2, true)
      if not from or (S.place2 and not to and not HERE[S.place2:lower()]) then return false end
      local at = W.wall(from.id, S.t.t)
      S.from, S.at = W.at(from.id, at), at
      S.to = to and W.at(to.id, at) or nil
      return true
    end,
    title = function(S)
      if not S.to then return os.date("%H:%M", S.at) .. " here" .. day(S.from, nil, S.at) end
      return S.to.time .. " in " .. S.to.city .. day(S.from, S.to)
    end,
    subtitle = function(S) return S.from.time .. " in " .. S.from.city end,
    act = function(S) return { copy = S.to and S.to.time or os.date("%H:%M", S.at) } end, run = copied },

  { "[convert] {a:number} {u1:unit} (in|to|into|as) {u2:unit}", "[convert] {a:qty} (in|to|into|as) {u2:unit}",
    "(calculate|calc|compute|what is|whats) {expr:math}", "{expr:math}",
    "[what is] {x:pct} of {y:number}", "[what is] {x:number} percent of {y:number}",
    "what (percent|percentage) of {y:number} is {x:number}", "{x:number} is what (percent|percentage) of {y:number}",
    "{x:number} (as|in) [a] (percent|percentage) of {y:number}",
    "(sqrt|square root [of]) {x:number}", "cube root [of] {x:number}",
    id = "calc", show = false },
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
    local ok, err = nl._later(m.plan.later, S.when, S.inner.id)
    if not ok then zwei.fail(err) end
    zwei.toast("Scheduled · " .. S.when.label)
  end }
intents[#intents + 1] = SCHED

-- launcher

local corpus_ready, corpus_deep = false, false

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
  corpus_deep = opt("semantic", true) and opt("embeddings", true)
  nl._index("commands", items, corpus_deep)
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
    run = function() nl.run(m) end,
    actions = spec.actions and spec.actions(m.slots, m) or nil,
  }
end

local function query(text, ctx)
  if not opt("enabled", true) or #text > 16384 then return {} end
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
    if not corpus_ready or corpus_deep ~= opt("embeddings", true) then index() end
    for _, h in ipairs(nl.similar(text, "commands", { k = 4 })) do
      if h.score >= 0.5 then out[#out + 1] = proxy(h, text) end
    end
  end
  ctx.set(out)
  if zwei.headless or strong or #text < 3 or not text:find("%a") then return end
  zwei.wait(0.08)
  if semantic and opt("embeddings", true) then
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
      action = "Cancel", keep_open = true, run = function()
        nl.cancel(e.id)
        zwei.toast("Cancelled " .. e.text)
        zwei.refresh()
      end,
      actions = { { "Run Now", key = "cmd+enter", icon = "symbol:play.fill", run = function() nl._run_scheduled(e) end } },
    }
  end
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
  spans = function(text) return opt("enabled", true) and nl.spans(text) or nil end,
  sources = {
    { name = "nl", title = "Natural Language", icon = "symbol:text.bubble", min_query = 2, query = query, frecency = false },
  },
  commands = {
    { "Scheduled Actions", icon = "symbol:clock.badge", keywords = { "later", "schedule", "timer" },
      view = function()
        return { title = "Scheduled Actions", icon = "symbol:clock.badge", placeholder = "Search scheduled actions", items = scheduled,
                 empty = { icon = "clock.badge", title = "Nothing Scheduled", subtitle = "Type an action and a time, such as “dark mode on at sunset”." } }
      end },
  },
  events = {
    ["pkg.change"] = function() corpus_ready = false end,
  },
  setup = function()
    nl.rearm()
    if not zwei.headless and opt("semantic", true) then zwei.timer.after(3, function() if not corpus_ready then index() end end) end
  end,
}
