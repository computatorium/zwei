local u = require("zwei.kit").util
local B = require("zwei.kit.browser")

local ID <const> = "org.mozilla.firefox"

local function places()
  local best, mtime
  for _, p in ipairs(zwei.fs.glob(zwei.path.expand("~/Library/Application Support/Firefox/Profiles/*/places.sqlite"))) do
    local st = zwei.fs.stat(p)
    if st and (not mtime or st.mtime > mtime) then best, mtime = p, st.mtime end
  end
  return best
end

local function open(url) return function() u.open(ID, url) end end

return {
  name = "firefox", title = "Firefox", app = ID, url = "https://www.mozilla.org/firefox/",
  summary = "Open URLs, private windows, history and bookmarks",
  actions = {
    { "open", "Open URL", params = { { "url", "url" } }, run = function(p) u.open(ID, p.url) end },
    { "private", "New Private Window", params = { { "url", "url", opt = true } },
      run = function(p) u.sh { "open", "-n", "-b", ID, "--args", "--private-window", p.url } end },
  },
  sources = {
    { "history", "History", params = { { "query", "string", opt = true } }, returns = "{title, url, time}", ttl = 30,
      run = function(p)
        local db = places()
        if not db then return {} end
        local where = p.query and ("AND (url LIKE " .. B.like(p.query) .. " OR title LIKE " .. B.like(p.query) .. ")") or ""
        return B.sql(db, "SELECT title, url, last_visit_date / 1000000 AS time FROM moz_places WHERE last_visit_date " ..
                     "IS NOT NULL " .. where .. " ORDER BY last_visit_date DESC LIMIT 200")
      end,
      item = function(r)
        local it = B.page(r)
        it.icon, it.run = "symbol:clock", open(r.url)
        return it
      end },
    { "bookmarks", "Bookmarks", returns = "{title, url}", ttl = 60,
      run = function()
        local db = places()
        if not db then return {} end
        return B.sql(db, "SELECT b.title AS title, p.url AS url FROM moz_bookmarks b JOIN moz_places p ON b.fk = p.id " ..
                     "WHERE b.type = 1 AND p.url NOT LIKE 'place:%' ORDER BY b.lastModified DESC")
      end,
      item = function(r)
        local it = B.page(r)
        it.icon, it.run = "symbol:bookmark", open(r.url)
        return it
      end },
  },
}
