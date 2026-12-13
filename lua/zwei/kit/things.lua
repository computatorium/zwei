local u = require("zwei.kit").util

local ID <const> = "com.culturedcode.ThingsMac"

local LISTS <const> = { today = "TMTodayListSource", inbox = "TMInboxListSource", upcoming = "TMCalendarListSource",
                        anytime = "TMNextListSource", someday = "TMSomedayListSource", logbook = "TMLogbookListSource" }
local VIEWS <const> = { "today", "inbox", "upcoming", "anytime", "someday", "logbook" }

local TODOS <const> = [[
var app = Application("com.culturedcode.ThingsMac");
var todos = app.lists.byId(argv[0]).toDos;
var names = todos.name(), ids = todos.id(), due = todos.dueDate(), tags = todos.tagNames();
var out = [];
for (var i = 0; i < names.length && i < 300; i++) {
  out.push({ title: names[i], id: ids[i], tags: tags[i] || "", due: due[i] ? Math.floor(due[i].getTime() / 1000) : null });
}
return out;]]

local COMPLETE <const> = [[
on run argv
  tell application id "com.culturedcode.ThingsMac" to set status of to do id (item 1 of argv) to completed
end run]]

local function todo(t)
  return {
    title = t.title, subtitle = t.tags ~= "" and t.tags or nil, icon = "symbol:square",
    run = function() zwei.open("things:///show?id=" .. t.id) end, action = "Show",
    actions = { { "Complete", key = "cmd+enter", icon = "symbol:checkmark.square", run = function()
      zwei.go(function() u.osa(COMPLETE, t.id) zwei.refresh() end)
    end } },
  }
end

return {
  name = "things", title = "Things", app = ID, url = "https://culturedcode.com/things/", summary = "Add, browse and complete to-dos",
  actions = {
    { "add", "New To-Do",
      params = { { "title", "string" }, { "notes", "string", opt = true }, { "when", "string", opt = true, hint = "today, tomorrow, evening, 2026-12-24" },
                 { "deadline", "string", opt = true }, { "tags", "string", opt = true, hint = "comma separated" },
                 { "list", "string", opt = true, hint = "project or area" }, { "reveal", "bool", default = false } },
      run = function(p)
        zwei.open(zwei.url.build("things:///add", { title = p.title, notes = p.notes, when = p.when, deadline = p.deadline,
                                           tags = p.tags, list = p.list, reveal = p.reveal and "true" or nil }))
      end },
    { "show", "Show List", params = { { "view", "enum", choices = VIEWS } },
      run = function(p) zwei.open("things:///show?id=" .. p.view) end },
    { "search", "Search", params = { { "query", "string" } },
      run = function(p) zwei.open("things:///search?query=" .. zwei.url.encode(p.query)) end },
    { "complete", "Complete To-Do", params = { { "id", "string", "To-Do ID" } }, run = function(p) u.osa(COMPLETE, p.id) end },
  },
  sources = {
    { "todos", "To-Dos", params = { { "list", "enum", choices = VIEWS, default = "today" } },
      returns = "{title, id, tags, due}", ttl = 30,
      run = function(p)
        if not u.running(ID) then return {} end
        return u.jxa(TODOS, LISTS[p.list]) or {}
      end, item = todo },
  },
}
