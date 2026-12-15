local root = assert(os.getenv("ZWEI_CHECK_ROOT"), "Run scripts/dev check")
assert(zwei.headless and zwei.paths.config == root .. "/config" and zwei.paths.data == root .. "/data")

local lines = zwei.calc.pad("21 + 5\n\n10f in m\n\n10 miles to cm").lines
assert(lines[1].plain == "26" and lines[3].plain == "3.048" and lines[5].plain == "1609344")
local reply, calls = nil, 0
zwei.http.get = function()
  calls = calls + 1
  return zwei.await(function(done) reply = done end)
end
zwei.pkg.get("calc").spec.commands[1].run()
local function pad(text)
  local function render() return zwei._rpc["ui.render"] { app = 1 }.tree.c[1] end
  if text then zwei._rpc["ui.event"] { app = 1, node = render().id, type = "change", value = text } end
  return render().answers
end
assert(pad("$2\n$3\ntotal")[3].plain == "5.00" and calls == 0)
assert(pad("10 USD to EUR\ntotal")[2].plain == nil)
pad("20 USD to EUR\nprev * 2\ntotal")
assert(calls == 1)
reply({ ok = true, json = function() return { date = "2026-01-02", base = "EUR", rates = { USD = 2 } } end })
assert(pad()[3].plain == "30.00" and pad("€3 in USD")[1].plain == "6.00" and calls == 1)
zwei.pop()
assert(zwei.kit.types() == zwei.fs.read("lua/types/kit.lua"), "Regenerate lua/types/kit.lua")
assert(zwei.flow.types() == zwei.fs.read("lua/types/zwei/flow.lua"), "Regenerate lua/types/zwei/flow.lua")

local function intent(text, id)
  local m = assert(zwei.nl.intent(text), text)
  assert(m.id == "nl." .. id, text .. " matched " .. m.id)
  return m
end

for _, text in ipairs { "date", "time", "what day is it?", "date tomorrow", "tomorrow at 5pm" } do
  local m = intent(text, "date")
  assert(m.plan.agenda == m.slots.d.t and m.spec.action == "Open Agenda")
  local actions = {}
  for _, a in ipairs(m.spec.actions(m.slots)) do actions[a.key or a[1]] = true end
  assert(actions["cmd+e"] and actions["cmd+r"] and actions["cmd+o"] and actions["cmd+shift+c"])
end
assert(intent("calendar tomorrow", "agenda").plan.agenda)
for _, text in ipairs { "tomorrow", "date tomorrow", "what day is it tomorrow?", "next Friday" } do
  local m = intent(text, "date")
  assert(m.title == zwei.time.stamp(m.plan.agenda, "long"))
end
local both = intent("date and time", "date")
assert(both.title == zwei.nl.clock(both.plan.agenda) .. " · " .. zwei.time.stamp(both.plan.agenda, "long"))
assert(intent("date night Friday at 8pm", "event").plan.params.title == "date night")
assert(intent("switch to light mode", "dark").plan.on == false)
assert(intent("turn off light mode", "dark").plan.on == true)
assert(intent("switch dark mode off", "dark").plan.on == false)
assert(intent("turn light mode on in 5 minutes", "later").plan.plan.on == false)
assert(not zwei.nl.intent("on mode") and not zwei.nl.intent("off mode"))
assert(intent("dark mode on in 10 minutes", "later").plan.plan.on == true)
local task = intent("remind me to order coffee tomorrow at 5pm", "task").plan
assert(task.kit == "reminders" and task.params.title == "order coffee" and os.date("%H:%M", task.params.due) == "17:00")
local early = intent("tomorrow at 5pm remind me to order coffee", "task").plan
assert(early.params.title == task.params.title and early.params.due == task.params.due)
assert(intent("5 min timer", "timer").plan.args.text == "300")

local templates = require "zwei.builtin.web.template"
local link = assert(templates.parse("https://example.test/{arg:City}?q={argument:City}&body={clipboard}"))
assert(#link.fields == 1)
assert(templates.render(link, { city = "a+b" }, "&") == "https://example.test/a%2Bb?q=a%2Bb&body=%26")
assert(not templates.parse("https://example.test/{q"))

local ops = require "zwei.builtin.text.operations"
local steps = { "trim-each-line", "remove-duplicate-lines", "sort-lines" }
assert(ops.work { text = " B \r\nA\r\nB", steps = steps }.text == "A\r\nB")
assert(ops.work { text = "!", steps = { "base64-decode" } }.error)

local original, opened = zwei.open, {}
zwei.open = function(value, opts)
  opened[#opened + 1] = { value, opts.background }
  return true
end
local w = require "zwei.builtin.workspaces.workspace"
local id = w.save(nil, nil, "Work", { "/tmp/A.app", "example.com", "https://example.com" })
local old = zwei.opt.workspaces.saved
local row = w.items(old)[1]
row.run()
assert(#opened == 2 and opened[1][2] and not opened[2][2] and opened[2][1] == "https://example.com")
zwei.option.set("workspaces.focus", "First")
row.run()
assert(opened[3][2] and not opened[4][2] and opened[4][1] == "/tmp/A.app")
w.save(id, old[id], "Changed", { "/tmp" })
assert(not pcall(row.run) and #opened == 4)

local files = require "zwei.builtin.files.actions"
local dir, name = zwei.paths.data, "Example.txt"
zwei.fs.choose = function() return dir end
zwei.ask = function() return name end
files.create()
local file = dir .. "/" .. name
assert(zwei.fs.read(file) == "")
assert(zwei.fs.write(file, "keep"))
assert(not pcall(files.create) and zwei.fs.read(file) == "keep")
name = "../outside.txt"
assert(not pcall(files.create))
zwei.open = original

zwei.opt.files.roots = { dir }
zwei.worker = function(module, args) return require(module).work(args) end
zwei.proc.run = function() return { stdout = file .. "\0" } end
local query = zwei.pkg.get("files").spec.sources[1].query
for _, text in ipairs { "ext:txt Example", "Example ext:txt", "Example kind:text" } do
  assert(query(text, {})[1].file == file, text)
end
assert(#query("Example ext:pdf", {}) == 0)

local picker
zwei.push = function(view) picker = view end
local before = zwei.fs.read(zwei.paths.init)
for _, key in ipairs(require "zwei.options") do
  require("zwei.builtin.zwei.appearance").choose(key)
  local values = picker._appearance.values
  local current = false
  for _, row in ipairs(picker.items) do
    assert(values[row.title] ~= nil)
    if row.badge then current = values[row.title] == zwei.option.get(key) end
  end
  assert(current, key)
end
assert(zwei.fs.read(zwei.paths.init) == before)
