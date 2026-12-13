local u = require("zwei.kit").util

local ID <const> = "com.apple.Photos"

local ALBUMS <const> = [[
var app = Application("com.apple.Photos");
var names = app.albums.name(), ids = app.albums.id();
return names.map(function (n, i) { return { name: n, id: ids[i] }; });]]

local SELECTION <const> = [[
var app = Application("com.apple.Photos");
return app.selection().map(function (m) {
  return { name: m.filename(), id: m.id(), date: m.date() ? m.date().getTime() / 1000 : null };
});]]

local SHOW <const> = [[
on run argv
  tell application id "com.apple.Photos"
    spotlight album id (item 1 of argv)
    activate
  end tell
end run]]

local IMPORT <const> = [[
on run argv
  set f to {POSIX file (item 1 of argv)}
  tell application id "com.apple.Photos"
    if (item 2 of argv) is "" then
      import f skip check duplicates false
    else
      import f into (first album whose name is (item 2 of argv)) skip check duplicates false
    end if
  end tell
end run]]

return {
  name = "photos", title = "Photos", app = ID, summary = "Albums, selection and import",
  actions = {
    { "open", "Open Photos", run = function() u.open(ID) end },
    { "show", "Show Album", params = { { "id", "string", "Album ID" } }, run = function(p) u.osa(SHOW, p.id) end },
    { "import", "Import File", params = { { "file", "file" }, { "album", "string", opt = true } },
      run = function(p) u.osa(IMPORT, p.file, p.album or "") end },
  },
  sources = {
    { "albums", "Albums", returns = "{name, id}", ttl = 300,
      run = function()
        if not u.running(ID) then return {} end
        return u.jxa(ALBUMS) or {}
      end,
      item = function(a)
        return { title = a.name, icon = "symbol:rectangle.stack", run = function() u.osa(SHOW, a.id) end }
      end },
    { "selection", "Selection", returns = "{name, id, date}", ttl = 1,
      run = function()
        if not u.running(ID) then return {} end
        return u.jxa(SELECTION) or {}
      end,
      item = function(m) return { title = m.name, icon = "symbol:photo" } end },
  },
}
