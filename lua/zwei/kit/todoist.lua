local u = require("zwei.kit").util

local ID <const> = "com.todoist.mac.Todoist"
local API <const> = "https://api.todoist.com/api/v1/"

local function token()
  local t = u.secret("todoist")
  if not t or t == "" then error("Set your Todoist API token first (Settings › Integrations › Developer)", 0) end
  return t
end

local function api(method, path, body)
  local r, err = zwei.http.request { method = method, url = API .. path, body = body, timeout = 15,
                                     headers = { Authorization = "Bearer " .. token() } }
  if not r then error("Todoist: " .. tostring(err), 0) end
  if r.status == 401 or r.status == 403 then error("Todoist rejected the API token", 0) end
  if not r.ok then error("Todoist: HTTP " .. r.status, 0) end
  if r.body == "" then return true end
  return r:json()
end

local function results(v)
  if type(v) ~= "table" then return {} end
  return v.results or v
end

local PRIORITY <const> = { [4] = "p1", [3] = "p2", [2] = "p3", [1] = "p4" }

local function task(t)
  local due = t.due and (t.due.string or t.due.date) or nil
  return {
    title = t.content, subtitle = (due and (due .. " · ") or "") .. (PRIORITY[t.priority] or ""),
    icon = t.priority == 4 and "symbol:flag.fill" or "symbol:circle", url = "todoist://task?id=" .. t.id,
    run = function() zwei.open("todoist://task?id=" .. t.id) end, action = "Open",
    actions = {
      { "Complete", key = "cmd+enter", icon = "symbol:checkmark.circle", run = function()
        zwei.go(function() api("POST", "tasks/" .. t.id .. "/close") zwei.refresh() end)
      end },
      { "Copy", key = "cmd+c", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(t.content) end },
    },
  }
end

local VIEWS <const> = { "today", "upcoming", "inbox" }

return {
  name = "todoist", title = "Todoist", app = ID, url = "https://todoist.com/downloads",
  summary = "Quick add, views and today's tasks through the API",
  actions = {
    { "add", "Quick Add", params = { { "text", "string", "Task", hint = "Buy milk tomorrow p1 #Errands" } },
      summary = "Uses the API when a token is saved, otherwise the app", returns = "task id when added through the API",
      run = function(p)
        local t = u.secret("todoist")
        if t and t ~= "" then return (api("POST", "tasks/quick", { text = p.text }) or {}).id end
        zwei.open("todoist://addtask?content=" .. zwei.url.encode(p.text))
      end },
    { "show", "Show View", params = { { "view", "enum", choices = VIEWS } },
      run = function(p) zwei.open("todoist://" .. p.view) end },
    { "search", "Search", params = { { "query", "string" } },
      run = function(p) zwei.open("todoist://search?query=" .. zwei.url.encode(p.query)) end },
    { "complete", "Complete Task", needs = "secret:todoist", params = { { "id", "string", "Task ID" } },
      run = function(p) api("POST", "tasks/" .. p.id .. "/close") end },
    { "token", "Save API Token", params = { { "token", "string" } }, summary = "Stored in the Keychain",
      run = function(p)
        if not u.secret("todoist", p.token) then error("Could not save the Todoist token to the Keychain", 0) end
      end },
  },
  sources = {
    { "tasks", "Tasks", needs = "secret:todoist", params = { { "filter", "string", default = "today | overdue" } },
      returns = "API task objects {id, content, due, priority, project_id}", ttl = 60,
      run = function(p) return results(api("GET", "tasks/filter?query=" .. zwei.url.encode(p.filter))) end, item = task },
    { "projects", "Projects", needs = "secret:todoist", returns = "{id, name, color}", ttl = 600,
      run = function() return results(api("GET", "projects")) end,
      item = function(pr)
        return { title = pr.name, icon = "symbol:number", run = function() zwei.open("todoist://project?id=" .. pr.id) end }
      end },
  },
}
