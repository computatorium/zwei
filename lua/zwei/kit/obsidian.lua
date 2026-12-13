local u = require("zwei.kit").util

local ID <const> = "md.obsidian"

local function vaults()
  local raw = zwei.fs.read(zwei.path.expand("~/Library/Application Support/obsidian/obsidian.json"))
  local data = raw and zwei.json.decode(raw) or {}
  local out = {}
  for id, v in pairs(data.vaults or {}) do
    if v.path and zwei.fs.exists(v.path) then
      out[#out + 1] = { id = id, name = zwei.path.base(v.path), path = v.path, open = v.open == true, time = (v.ts or 0) / 1000 }
    end
  end
  table.sort(out, function(a, b)
    if a.open ~= b.open then return a.open end
    return a.time > b.time
  end)
  return out
end

local function vault(name)
  for _, v in ipairs(vaults()) do
    if not name or v.name == name or v.id == name then return v end
  end
  error(name and ("no Obsidian vault named " .. name) or "no Obsidian vaults found", 0)
end

local function go(action, q) zwei.open(zwei.url.build("obsidian://" .. action, q)) end

local function notes(v, query)
  local argv = { "find", v.path, "-name", "*.md", "-not", "-path", "*/.*" }
  local files = u.lines(u.sh(argv, { timeout = 10 }))
  if query and query ~= "" then
    local hits = u.lines(zwei.sh({ "grep", "-rliF", "--include=*.md", "--exclude-dir=.obsidian", "-e", query, v.path }, { timeout = 10 }) or "")
    local seen = {}
    for _, f in ipairs(hits) do seen[f] = true end
    local q = query:lower()
    files = zwei.tbl.filter(files, function(f) return seen[f] or zwei.path.stem(f):lower():find(q, 1, true) end)
  end
  local out = {}
  for i, f in ipairs(files) do
    if i > 400 then break end
    out[#out + 1] = { title = zwei.path.stem(f), path = f, rel = f:sub(#v.path + 2), vault = v.name }
  end
  return out
end

local function note(n)
  return {
    title = n.title, subtitle = n.vault .. " · " .. n.rel, file = n.path, icon = "symbol:doc.richtext",
    run = function() go("open", { vault = n.vault, file = n.rel }) end,
  }
end

return {
  name = "obsidian", title = "Obsidian", app = ID, url = "https://obsidian.md/download", summary = "Vault search, daily notes, new notes",
  actions = {
    { "open", "Open Note", params = { { "file", "string", hint = "path inside the vault" }, { "vault", "string", opt = true } },
      run = function(p) go("open", { vault = vault(p.vault).name, file = p.file }) end },
    { "new", "New Note", params = { { "name", "string" }, { "content", "string", opt = true }, { "vault", "string", opt = true } },
      run = function(p) go("new", { vault = vault(p.vault).name, name = p.name, content = p.content }) end },
    { "daily", "Daily Note", params = { { "vault", "string", opt = true } },
      run = function(p) go("daily", { vault = vault(p.vault).name }) end },
    { "search", "Search in Obsidian", params = { { "query", "string" }, { "vault", "string", opt = true } },
      run = function(p) go("search", { vault = vault(p.vault).name, query = p.query }) end },
  },
  sources = {
    { "vaults", "Vaults", returns = "{id, name, path, open}", ttl = 120, run = vaults,
      item = function(v)
        return { title = v.name, subtitle = zwei.path.short(v.path), badge = v.open and "open" or nil, file = v.path,
                 icon = "symbol:books.vertical", run = function() go("open", { vault = v.name }) end }
      end },
    { "notes", "Notes", params = { { "query", "string", opt = true }, { "vault", "string", opt = true } },
      returns = "{title, path, rel, vault}", ttl = 30, run = function(p) return notes(vault(p.vault), p.query) end, item = note },
  },
}
