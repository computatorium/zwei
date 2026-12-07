local u = require("zwei.kit").util

local ID <const> = "com.apple.Safari"

local TABS <const> = [[
var app = Application("com.apple.Safari");
if (!app.running()) return [];
var out = [];
app.windows().forEach(function (w) {
  var tabs;
  try { tabs = w.tabs(); } catch (e) { return; }
  var current = -1;
  try { current = w.currentTab().index(); } catch (e) {}
  var names = w.tabs.name(), urls = w.tabs.url(), id = w.id();
  for (var i = 0; i < names.length; i++) {
    out.push({ title: names[i] || "", url: urls[i] || "", window: id, index: i + 1, active: current === i + 1 });
  }
});
return out;]]

local FRONT <const> = [[
var app = Application("com.apple.Safari");
if (!app.running() || app.windows.length === 0) return null;
var t = app.windows[0].currentTab;
return { title: t.name(), url: t.url() };]]

local FOCUS <const> = [[
on run argv
  set w to (item 1 of argv) as integer
  set i to (item 2 of argv) as integer
  tell application id "com.apple.Safari"
    set current tab of window id w to tab i of window id w
    set index of window id w to 1
    activate
  end tell
end run]]

local CLOSE <const> = [[
on run argv
  tell application id "com.apple.Safari" to close tab ((item 2 of argv) as integer) of window id ((item 1 of argv) as integer)
end run]]

local READING <const> = [[
on run argv
  tell application id "com.apple.Safari" to add reading list item (item 1 of argv)
end run]]

local JS <const> = [[
on run argv
  tell application id "com.apple.Safari" to return do JavaScript (item 1 of argv) in current tab of front window
end run]]

local function front() return u.jxa(FRONT) or {} end

return {
  name = "safari", title = "Safari", app = ID, summary = "Tabs, URLs and the reading list",
  actions = {
    { "open", "Open URL", params = { { "url", "url" } }, run = function(p) u.open(ID, p.url) end },
    { "url", "Current URL", returns = "URL of the front tab", run = function() return front().url end },
    { "title", "Current Title", returns = "title of the front tab", run = function() return front().title end },
    { "focus", "Switch to Tab", params = { { "window", "number" }, { "index", "number" } },
      run = function(p) u.osa(FOCUS, p.window, p.index) end },
    { "close", "Close Tab", params = { { "window", "number" }, { "index", "number" } },
      run = function(p) u.osa(CLOSE, p.window, p.index) end },
    { "reading", "Add to Reading List", params = { { "url", "url" } },
      run = function(p) u.osa(READING, p.url) end },
    { "js", "Run JavaScript", params = { { "code", "string" } }, returns = "result of the script",
      summary = "Needs Develop › Allow JavaScript from Apple Events",
      run = function(p) return u.osa(JS, p.code) end },
  },
  sources = {
    { "tabs", "Tabs", returns = "{title, url, window, index, active}", ttl = 3,
      run = function() return u.jxa(TABS) or {} end,
      item = function(t)
        return {
          title = t.title ~= "" and t.title or t.url, subtitle = t.url, url = t.url, text = t.url,
          badge = t.active and "active" or nil, keywords = { t.url },
          run = function() u.osa(FOCUS, t.window, t.index) end,
          actions = {
            { "Copy URL", key = "cmd+c", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(t.url) end },
            { "Close Tab", key = "cmd+w", icon = "symbol:xmark", run = function()
              zwei.go(function() u.osa(CLOSE, t.window, t.index) zwei.refresh() end)
            end },
          },
        }
      end },
  },
}
