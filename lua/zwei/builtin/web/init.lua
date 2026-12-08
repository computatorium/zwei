local url = zwei.url

local ENGINES <const> = {
  g = { "Google", "https://www.google.com/search?q={q}", "magnifyingglass" },
  ddg = { "DuckDuckGo", "https://duckduckgo.com/?q={q}", "magnifyingglass" },
  gh = { "GitHub", "https://github.com/search?q={q}", "chevron.left.forwardslash.chevron.right" },
  yt = { "YouTube", "https://www.youtube.com/results?search_query={q}", "play.rectangle" },
  w = { "Wikipedia", "https://en.wikipedia.org/w/index.php?search={q}", "book" },
  maps = { "Maps", "maps://?q={q}", "map" },
  so = { "Stack Overflow", "https://stackoverflow.com/search?q={q}", "text.bubble" },
  crates = { "crates.io", "https://crates.io/search?q={q}", "shippingbox" },
  npm = { "npm", "https://www.npmjs.com/search?q={q}", "shippingbox" },
  tr = { "Translate", "https://translate.google.com/?sl=auto&op=translate&text={q}", "character.bubble" },
  amz = { "Amazon", "https://www.amazon.com/s?k={q}", "cart" },
  r = { "Reddit", "https://www.reddit.com/search/?q={q}", "bubble.left.and.bubble.right" },
  x = { "X", "https://x.com/search?q={q}", "bubble.left" },
  wa = { "Wolfram|Alpha", "https://www.wolframalpha.com/input?i={q}", "function" },
  pplx = { "Perplexity", "https://www.perplexity.ai/search?q={q}", "sparkle.magnifyingglass" },
  gpt = { "ChatGPT", "https://chatgpt.com/?q={q}", "sparkles" },
  cl = { "Claude", "https://claude.ai/new?q={q}", "sparkles" },
  imdb = { "IMDb", "https://www.imdb.com/find/?q={q}", "film" },
  ebay = { "eBay", "https://www.ebay.com/sch/i.html?_nkw={q}", "tag" },
  mdn = { "MDN", "https://developer.mozilla.org/search?q={q}", "book.closed" },
  hn = { "Hacker News", "https://hn.algolia.com/?q={q}", "newspaper" },
  pypi = { "PyPI", "https://pypi.org/search/?q={q}", "shippingbox" },
  brew = { "Homebrew", "https://formulae.brew.sh/search?q={q}", "mug" },
  docs = { "Docs.rs", "https://docs.rs/releases/search?query={q}", "book.closed" },
  dev = { "Apple Developer", "https://developer.apple.com/search/?q={q}", "apple.logo" },
  li = { "LinkedIn", "https://www.linkedin.com/search/results/all/?keywords={q}", "person.2" },
  gmail = { "Gmail", "https://mail.google.com/mail/u/0/#search/{q}", "envelope" },
}

local function engines()
  local out = {}
  for k, v in pairs(ENGINES) do out[k] = { title = v[1], url = v[2], icon = v[3] } end
  for k, v in pairs(zwei.opt.web.engines) do
    if type(v) == "string" then out[k] = { title = k, url = v, icon = "globe" } else out[k] = v end
  end
  return out
end

local function open(u)
  local browser = zwei.opt.web.browser
  zwei.open(u, browser ~= "" and { with = browser } or nil)
end

local function address(title, u, icon, id)
  local function copy() zwei.clip.set(u) end
  return { title = title, icon = icon, url = u, id = id, run = function() open(u) end,
           actions = { { "Copy URL", key = "cmd+shift+c", icon = "symbol:link", run = copy } } }
end

local function resolve(template, q)
  local encoded = url.encode(q)
  return (template:gsub("{q}", function() return encoded end))
end

local function search_item(key, e, q)
  local title = q ~= "" and ("Search " .. e.title .. " for “" .. q .. "”") or e.title
  return address(title, resolve(e.url, q), "symbol:" .. (e.icon or "globe"), "web." .. key)
end

local function query(text)
  local all = engines()
  local key, rest = text:match("^(%S+)%s+(.+)$")
  if key and all[key] then return { search_item(key, all[key], rest) } end
  local exact, u = url.is(text), url.full(text, true)
  if exact or u == "https://" .. text then
    local it = address("Open " .. text, u, "symbol:safari")
    it.score = exact and 40 or 1
    return { it }
  end
  return {}
end

local function fallback(text)
  local all, out = engines(), {}
  for _, key in ipairs(zwei.opt.web.fallbacks) do
    if all[key] then out[#out + 1] = search_item(key, all[key], text) end
  end
  return out
end

local LINK <const> = "symbol:link"
local function prompt(name, template)
  zwei.push {
    title = name, icon = LINK, placeholder = "Enter a value",
    query = function(text)
      if text == "" then return {} end
      local u = resolve(template, text)
      local it = address("Open " .. name, u, LINK)
      it.subtitle = u
      return { it }
    end,
  }
end

local function links()
  local out = {}
  for name, u in pairs(zwei.opt.web.links) do
    if type(u) == "string" and u ~= "" then
      local it
      if u:find("{q}", 1, true) then
        local function enter() prompt(name, u) end
        it = { title = name, icon = LINK, action = "Enter Value", run = enter,
               drill = enter, drill_title = "Enter Value" }
      else
        it = address(name, u, LINK)
      end
      it.id, it.subtitle = "quicklink." .. name, u
      out[#out + 1] = it
    end
  end
  table.sort(out, function(a, b) return a.title < b.title end)
  return out
end

return {
  name = "web", title = "Web", icon = "symbol:globe", order = 21,
  options = {
    { "browser", "", type = "app", title = "Browser", group = "General" },
    { "fallbacks", { "g", "ddg" }, title = "Fallback Searches", group = "General" },
    { "engines", {}, type = "map", title = "Search Engines", group = "Searches" },
    { "links", { GitHub = "https://github.com" }, type = "map", title = "Quicklinks", group = "Searches" },
  },
  spans = function(text)
    local key = text:match("^(%S+)%s+%S")
    if key and (ENGINES[key] or zwei.opt.web.engines[key]) then return { { 1, #key, "prefix" } } end
  end,
  sources = {
    { name = "web", title = "Web", icon = "symbol:globe", min_query = 2, query = query, frecency = false, weight = 1.1 },
    { name = "web.fallback", title = "Web", fallback = true, min_query = 1, query = fallback, frecency = false },
    { name = "web.links", title = "Quicklinks", icon = "symbol:link", items = links, ttl = 30 },
  },
  commands = {
    { "Quicklinks", icon = LINK, keywords = { "bookmarks", "web" }, run = function()
      zwei.push { title = "Quicklinks", source = "web.links", icon = LINK, placeholder = "Search quicklinks",
                  empty = { icon = "link", title = "No Quicklinks",
                            action = { "Manage Quicklinks…", run = function() zwei.settings.open("web") end } } }
    end },
    { "Manage Quicklinks", icon = "symbol:link.badge.plus", keywords = { "add quicklink", "bookmarks" },
      needs = "host", run = function() zwei.settings.open("web") end },
  },
  setup = function()
    zwei.option.watch("web.links", function() zwei.refresh("web.links") end)
  end,
  actions = {
    { "Search the Web", accepts = { "text" }, icon = "symbol:magnifyingglass", run = function(p)
      local all = engines()
      for _, key in ipairs(zwei.opt.web.fallbacks) do
        if all[key] then return open(resolve(all[key].url, p.text)) end
      end
      return open(resolve(ENGINES.g[2], p.text))
    end },
    { "Open URL", accepts = { "url" }, icon = "symbol:safari", run = function(p) open(p.url) end },
  },
}
