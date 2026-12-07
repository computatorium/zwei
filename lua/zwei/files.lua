local N <const> = _zwei_native
local task <const> = zwei._task

local M = {}
local registry, trashed = {}, nil

local function set(s)
  local t = {}
  for w in s:gmatch("%S+") do t[w] = true end
  return t
end

local KINDS <const> = {
  image = set "png jpg jpeg heic heif gif tiff tif bmp webp avif ico icns jp2 psd dng cr2 cr3 nef arw orf rw2 raf",
  video = set "mov mp4 m4v mkv avi webm mpg mpeg wmv flv 3gp mts m2ts",
  audio = set "mp3 m4a m4b aac wav aiff aif aifc flac ogg oga opus caf wma amr",
  pdf = set "pdf",
  archive = set "zip tar gz tgz bz2 tbz tbz2 xz txz zst tzst 7z rar cpio xar lz lzma cab iso",
  font = set "ttf otf ttc otc woff woff2 dfont",
  json = set "json jsonc json5 geojson webmanifest har ipynb",
  markdown = set "md markdown mdx mkd",
  dmg = set "dmg sparseimage sparsebundle",
  pkg = set "pkg mpkg",
  svg = set "svg",
  code = set [[swift rs c h cc cpp cxx hpp hh m mm go js mjs cjs jsx ts tsx mts java kt kts scala groovy gradle cs dart php py pyi
    rb rake lua sh bash zsh fish ml mli fs fsx hs elm ex exs zig sql r nix graphql gql applescript lisp el clj cljs scm rkt janet
    s asm glsl wgsl metal hlsl vue svelte astro html htm css scss sass less xml plist yml yaml toml ini cfg conf env tex typ
    mk dockerfile makefile cmake gd v nim jl erl hrl proto tf hcl bzl star]],
  text = set "txt log csv tsv text rst org adoc srt vtt in out diff patch",
}
local BUNDLES <const> = set "app appex framework bundle plugin kext prefPane saver xcodeproj xcworkspace playground pages numbers key rtfd photoslibrary"

M.kinds = KINDS

local function ext(p)
  local e = zwei.path.base(p):match("%.([^.]+)$")
  return e and e:lower() or ""
end

---Type tags for a path: its extension, `file`/`folder`/`app`, kind groups (image, video, audio, pdf, archive, font, json, markdown, code, text, dmg, pkg) and `any`.
function M.types(p, dir)
  local t, e = { any = true }, ext(p)
  if e ~= "" then t[e] = true end
  if dir == nil then
    local st = zwei.fs.stat(p)
    dir = st and st.dir or false
  end
  if e == "app" then t.app, t.bundle = true, true
  elseif dir and BUNDLES[e] then t.bundle = true
  elseif dir then t.folder = true
  else t.file = true end
  for k, s in pairs(KINDS) do
    if s[e] then t[k] = true end
  end
  if zwei.path.base(p):lower():match("%.tar%.%w+$") then t.archive = true end
  local name = zwei.path.base(p):lower()
  if name == "makefile" or name == "dockerfile" or name:match("^%.") and not dir then t.code = true end
  if t.code or t.json or t.markdown or t.svg then t.text = true end
  return t
end

---Register an action for files of some types. `types` lists tags from `zwei.files.types` (default `{"any"}`);
---`group` nests it under a submenu; `needs` greys it out with a reason; `when(path)` hides it; `run(path, paths)` does the work.
function M.action(spec)
  spec.title = spec[1] or spec.title
  spec.types = spec.types or { "any" }
  spec.pkg = N.owner()
  registry[#registry + 1] = spec
  return spec
end

function M.unregister(spec)
  for i, a in ipairs(registry) do
    if a == spec then table.remove(registry, i) return end
  end
end

function M.registered() return registry end

local function matches(a, types, p)
  for _, k in ipairs(a.types) do
    if types[k] then return not a.when or a.when(p) end
  end
  return false
end

local function guarded(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then zwei.toast(tostring(err):gsub("^.-:%d+: ", ""), { kind = "error" }) end
    return ok and err or nil
  end
end
M.guarded = guarded

local function entry(a, p, paths)
  local out = { a.title, key = a.key, icon = a.icon, keep_open = a.keep_open }
  if a.needs then
    local ok, why = zwei.has(a.needs)
    if not ok then out.disabled = why end
  end
  if a.items then
    out.items = function() return a.items(p, paths) end
  elseif out.disabled then
    out.run = function() zwei.toast(out.disabled, { kind = "warn" }) end
  else
    out.run = guarded(function() return a.run(p, paths or { p }) end)
  end
  return out
end

---Registered actions that apply to `p`, as an action list with `group`s nested into submenus.
function M.typed(p, dir, paths)
  local types = M.types(p, dir)
  local out, groups = {}, {}
  for _, a in ipairs(registry) do
    if matches(a, types, p) then
      local e = entry(a, p, paths)
      if a.group then
        local g = groups[a.group]
        if not g then
          g = { a.group, icon = a.group_icon or a.icon, items = {} }
          groups[a.group] = g
          out[#out + 1] = g
        end
        g.items[#g.items + 1] = e
        if a.key then out[#out + 1] = { a.title, key = a.key, hidden = true, run = e.run } end
      else
        out[#out + 1] = e
      end
    end
  end
  local list = {}
  for _, e in ipairs(out) do
    if not e.hidden then list[#list + 1] = e end
  end
  return list
end

-- MARK: progress

local seq = 0
local cancels = {}

---Show a progress HUD. Returns `{set(value, detail), done(), cancelled}`; `value` 0…1 or nil for indeterminate.
function M.progress(text, on_cancel)
  seq = seq + 1
  local id = "files" .. seq
  local h = { id = id, cancelled = false }
  local shown, closed, last = false, false, 0
  local start = N.now()
  function h.set(value, detail)
    if closed then return end
    local now = N.now()
    if not shown and now - start < 0.4 then return end
    if shown and now - last < 0.1 and value ~= 1 then return end
    shown, last = true, now
    N.host("ui.progress", { id = id, text = text, value = value or -1, detail = detail, cancel = on_cancel ~= nil })
  end
  function h.done()
    if closed then return end
    closed = true
    cancels[id] = nil
    if shown then N.host("ui.progress", { id = id, done = true }) end
  end
  cancels[id] = function()
    h.cancelled = true
    if on_cancel then on_cancel() end
  end
  return setmetatable(h, { __close = h.done })
end

zwei.on("progress.cancel", function(e)
  local f = cancels[e.id]
  if f then f() end
end)

---Run `argv`, counting output lines toward `total` for progress. Returns ok, err.
function M.run(argv, o)
  o = o or {}
  local proc
  local hud <close> = M.progress(o.title or "Working…", function() if proc then proc:kill() end end)
  local count, errs = 0, {}
  local function feed(s)
    if o.percent then
      for p in s:gmatch("(%d+)%%") do hud.set(tonumber(p) / 100, o.detail) end
      return
    end
    for line in s:gmatch("[^\r\n]+") do
      count = count + 1
      if o.parse then
        local v = o.parse(line)
        if v then hud.set(math.min(1, v), o.detail) end
        goto next
      end
      if #errs < 4 and (line:find("rror") or line:find("annot")) then errs[#errs + 1] = line end
      if o.total and o.total > 0 then hud.set(math.min(1, count / o.total), line:gsub("^%a ", ""):match("[^/]+/?$")) else hud.set(nil, o.detail) end
      ::next::
    end
  end
  hud.set(nil, o.detail)
  local code = task.call(function(done)
    proc = zwei.proc.spawn(argv, { cwd = o.cwd, env = o.env, on_out = feed, on_err = function(s)
      feed(s)
      if not o.percent then return end
      for line in s:gmatch("[^\r\n]+") do if #errs < 4 then errs[#errs + 1] = line end end
    end, on_exit = done })
    return function() proc:kill() end
  end)
  if hud.cancelled then return false, "Cancelled" end
  if code ~= 0 then return false, (errs[1] or ("exit " .. tostring(code))) end
  return true
end

-- MARK: names

local function split(name)
  local lower = name:lower()
  for _, s in ipairs { ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz" } do
    if #lower > #s and lower:sub(-#s) == s then return name:sub(1, -#s - 1), name:sub(-#s + 1) end
  end
  local stem, e = name:match("^(.+)%.([^.]+)$")
  if stem and not stem:match("^%.?$") then return stem, e end
  return name, nil
end
M.split = split

local function names(p)
  local dir, base = zwei.path.dir(p), zwei.path.base(p)
  local stem, e = split(base)
  local n = 0
  return function()
    n = n + 1
    if n == 1 then return p end
    if n > 9999 then error("No available name for " .. p, 0) end
    return dir .. "/" .. stem .. " " .. n .. (e and ("." .. e) or "")
  end
end

---A path like `p` that doesn't exist yet: `name.ext`, `name 2.ext`, `name 3.ext`…
function M.free(p)
  for name in names(p) do
    if not zwei.fs.exists(name) then return name end
  end
end

local function publish(source, target)
  for name in names(target) do
    local ok, err, occupied = N.fs_move_exclusive(source, name)
    if ok then return name end
    if not occupied then error(err, 0) end
  end
end

local function staging(dir)
  local r = N.proc_run_sync({ "/usr/bin/mktemp", "-d", ".zwei-archive.XXXXXXXX" }, { cwd = dir })
  if not r.ok then error("Could not create an archive folder in " .. dir, 0) end
  local name = r.stdout:gsub("\n$", "")
  return setmetatable({ name = name, path = zwei.path.join(dir, name) }, {
    __close = function(s) zwei.fs.rm(s.path) end,
  })
end

-- MARK: archives

local function which(name) return zwei.proc.which(name) end
local function keka() return zwei.has("app:com.aone.keka") end

---Installed archive tools.
function M.tools()
  return { ditto = true, bsdtar = true, zip = true, sevenzip = which("7zz") or which("7z"), unar = which("unar"),
           zstd = which("zstd"), keka = keka() }
end

local function count(paths)
  local argv = { "/usr/bin/find" }
  for _, p in ipairs(paths) do argv[#argv + 1] = p end
  argv[#argv + 1] = "-print0"
  local r = zwei.proc.run(argv, { timeout = 3, max_nul_records = 500 })
  local _, n = r.stdout:gsub("%z", "")
  return r.ok and n < 500 and n or 0
end

M.formats = {
  { id = "zip", title = "ZIP", ext = "zip" },
  { id = "tar.gz", title = "TAR.GZ", ext = "tar.gz" },
  { id = "tar.zst", title = "TAR.ZST", ext = "tar.zst" },
  { id = "tar.xz", title = "TAR.XZ", ext = "tar.xz" },
  { id = "7z", title = "7Z", ext = "7z", needs = { any = { "cli:7zz", "cli:7z" } } },
  { id = "keka", title = "Keka", needs = "app:com.aone.keka" },
}

---Compress `paths` (same folder) into `format` (`zip`, `tar.gz`, `tar.zst`, `tar.xz`, `7z`, `keka`). Returns the archive path.
function M.compress(paths, format)
  format = format or "zip"
  if #paths == 0 then error("Choose a file or folder to compress", 0) end
  local dir = zwei.path.dir(paths[1])
  if dir == "" then dir = "/" end
  local names = {}
  for i, p in ipairs(paths) do
    local parent = zwei.path.dir(p)
    if (parent ~= "" and parent or "/") ~= dir then error("Choose files from the same folder", 0) end
    names[i] = zwei.path.base(p)
  end
  if format == "keka" then
    assert(zwei.app.open("com.aone.keka", { files = paths }), "Could not open Keka")
    return nil
  end
  local fmt
  for _, f in ipairs(M.formats) do if f.id == format then fmt = f end end
  if not fmt then error("Unknown format " .. tostring(format), 0) end
  local stem = #paths == 1 and select(1, split(names[1])) or "Archive"
  local info = #paths == 1 and zwei.fs.stat(paths[1])
  if info and info.dir then stem = names[1] end
  local stage <close> = staging(dir)
  local archive = "archive." .. fmt.ext
  local out = stage.name .. "/" .. archive
  local total = count(paths)
  local argv, o = nil, { cwd = dir, total = total, title = "Compressing " .. (#paths == 1 and names[1] or (#paths .. " items")) }
  if format == "zip" then
    if #paths == 1 then
      argv = { "/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "-V" }
      if info and info.dir then argv[#argv + 1] = "--keepParent" end
      argv[#argv + 1], argv[#argv + 2] = "./" .. names[1], out
    else
      argv = { "/usr/bin/zip", "-r", "-y", out }
      for _, n in ipairs(names) do argv[#argv + 1] = "./" .. n end
    end
  elseif format == "7z" then
    local bin = which("7zz") or which("7z")
    if not bin then error("Install 7-Zip to create a 7z archive", 0) end
    argv = { bin, "a", "-bsp1", "-bso0", out }
    for _, n in ipairs(names) do argv[#argv + 1] = "./" .. n end
    o.percent = true
  else
    local flag = ({ ["tar.gz"] = "-czvf", ["tar.zst"] = "--zstd", ["tar.xz"] = "-cJvf" })[format]
    argv = { "/usr/bin/bsdtar" }
    if flag == "--zstd" then
      argv[#argv + 1] = "--zstd"
      argv[#argv + 1] = "-cvf"
    else
      argv[#argv + 1] = flag
    end
    argv[#argv + 1] = out
    for _, n in ipairs(names) do argv[#argv + 1] = "./" .. n end
  end
  local ok, err = M.run(argv, o)
  if not ok then error(err, 0) end
  return publish(stage.path .. "/" .. archive, zwei.path.join(dir, stem .. "." .. fmt.ext))
end

local SINGLE <const> = { gz = { "/usr/bin/gzip", "-dc" }, bz2 = { "/usr/bin/bzip2", "-dc" }, xz = { "xz", "-dc" },
                         zst = { "zstd", "-dc" }, lzma = { "xz", "-dc", "--format=lzma" }, lz = { "lzip", "-dc" } }

---Extraction plans for `p`, best first: `{tool, argv(dest), percent?}`.
function M.extractors(p)
  local name = zwei.path.base(p):lower()
  local e = ext(p)
  local tarred = name:match("%.tar%.%w+$") or e == "tgz" or e == "tbz" or e == "tbz2" or e == "txz" or e == "tzst" or e == "tar"
  local plans = {}
  local seven, unar = which("7zz") or which("7z"), which("unar")
  local function add(tool, fn, extra)
    local t = { tool = tool, argv = fn }
    for k, v in pairs(extra or {}) do t[k] = v end
    plans[#plans + 1] = t
  end
  local function tar() add("bsdtar", function(d) return { "/usr/bin/bsdtar", "-xvf", p, "-C", d } end) end
  local function sz() if seven then add("7-Zip", function(d) return { seven, "x", "-y", "-bsp1", "-bso0", "-o" .. d, p } end, { percent = true }) end end
  local function un() if unar then add("The Unarchiver", function(d) return { unar, "-f", "-q", "-D", "-o", d, p } end) end end
  if e == "zip" or e == "jar" or e == "ipa" or e == "apk" or e == "xpi" or e == "epub" then
    add("Archive Utility", function(d) return { "/usr/bin/ditto", "-x", "-k", "-V", p, d } end)
    tar(); sz(); un()
  elseif tarred or e == "cpio" or e == "xar" or e == "iso" or e == "cab" then
    tar(); sz(); un()
  elseif SINGLE[e] then
    local cmd = SINGLE[e]
    local bin = cmd[1]:sub(1, 1) == "/" and cmd[1] or which(cmd[1])
    if bin then
      add(zwei.path.base(bin), function(d)
        local out = d .. "/" .. zwei.path.base(p):gsub("%.[^.]+$", "")
        return { "/bin/sh", "-c", '"$0" ' .. table.concat(cmd, " ", 2) .. ' "$1" > "$2"', bin, p, out }
      end)
    end
    sz(); un()
  elseif e == "7z" then
    sz(); un(); tar()
  elseif e == "rar" then
    un(); sz(); tar()
  else
    tar(); sz(); un()
  end
  if keka() then plans[#plans + 1] = { tool = "Keka", keka = true } end
  return plans
end

local function entries(p)
  local r = zwei.proc.run({ "/usr/bin/bsdtar", "-tf", p }, { timeout = 5 })
  local n = 0
  for _ in (r.stdout or ""):gmatch("\n") do n = n + 1 end
  return n
end

---Extract `p` next to itself without overwriting anything or nesting a lone folder twice. Returns the new path.
function M.extract(p, o)
  o = o or {}
  local plans = M.extractors(p)
  if #plans == 0 then error("No tool can extract " .. zwei.path.base(p) .. ". Install 7-Zip (brew install sevenzip) or The Unarchiver.", 0) end
  local dir = o.into or zwei.path.dir(p)
  if dir == "" then dir = "/" end
  local stem = split(zwei.path.base(p))
  local total = entries(p)
  local last
  for _, plan in ipairs(plans) do
    if plan.keka then
      assert(zwei.app.open("com.aone.keka", { files = { p } }), "Could not open Keka")
      return nil
    end
    local stage <close> = staging(dir)
    local ok, err = M.run(plan.argv(stage.path), { total = total, percent = plan.percent, title = "Extracting " .. zwei.path.base(p),
                                              detail = plan.tool })
    if ok then
      zwei.fs.rm(stage.path .. "/__MACOSX")
      local kids, list_err = zwei.fs.list(stage.path, { hidden = true })
      if list_err then error(list_err, 0) end
      local shown = {}
      for _, k in ipairs(kids) do if k.name ~= ".DS_Store" then shown[#shown + 1] = k end end
      if #shown == 1 then
        return publish(shown[1].path, zwei.path.join(dir, shown[1].name)), plan.tool
      end
      return publish(stage.path, zwei.path.join(dir, stem)), plan.tool
    end
    if err == "Cancelled" then error("Cancelled", 0) end
    last = plan.tool .. ": " .. tostring(err)
  end
  error(last or "Couldn't extract", 0)
end

-- MARK: file operations

---Move `paths` to the Trash. Uses the Finder when Zwei may automate it (so Put Back works); otherwise moves them itself and remembers them for `zwei.files.untrash()`.
function M.trash(paths)
  if zwei.headless then error("Only available in the Zwei app", 0) end
  local r = N.host("files.finder", { verb = "delete", paths = paths })
  if r == true then
    trashed = { finder = true, paths = paths }
    return #paths
  end
  r = N.host("files.trash", { paths = paths }) or {}
  trashed = { moved = r.moved or {} }
  if r.error then error(r.error, 0) end
  return #(r.moved or {})
end

function M.can_untrash() return trashed ~= nil and trashed.moved ~= nil and #trashed.moved > 0 end

---Put back what the last `trash` moved.
function M.untrash()
  if not M.can_untrash() then return 0 end
  local n, remaining, problem = 0, {}, nil
  for _, m in ipairs(trashed.moved) do
    if m.to ~= "" then
      local ok, err, occupied = N.fs_move_exclusive(m.to, m.from)
      if ok then n = n + 1 elseif occupied or zwei.fs.stat(m.to) then
        remaining[#remaining + 1] = m
        problem = problem or (occupied and ("A file already exists at " .. m.from) or err)
      end
    end
  end
  trashed = #remaining > 0 and { moved = remaining } or nil
  return n, problem
end

---Apps that open `p`, default first: `{name, path, default}`.
function M.apps(p)
  if zwei.headless then return {} end
  return N.host("files.apps", { path = N.expand(p) }) or {}
end

---Ask for a folder (or files with `{files = true, multi = true}`) with the system panel.
function M.choose(o)
  o = o or {}
  return task.call(function(done)
    N.host_async("files.choose", { dir = not o.files, prompt = o.prompt, message = o.message, start = o.start and N.expand(o.start),
                                   multi = o.multi }, done)
  end)
end

local function native(op, args)
  return task.call(function(done)
    N.host_async(op, args, function(r)
      if type(r) == "table" and r.error then done(nil, r.error) else done(r) end
    end)
  end)
end
M.native = native

---Open `p` in the user's editor, at `line` when the editor supports it.
function M.edit(p, line)
  line = line or 1
  local app = zwei.opt.launcher.editor
  if app and app ~= "" then return zwei.open(N.expand(p), { with = app }) end
  local clis = {
    { "zed", function(b) return { b, p .. ":" .. line } end }, { "cursor", function(b) return { b, "-g", p .. ":" .. line } end },
    { "code", function(b) return { b, "-g", p .. ":" .. line } end }, { "subl", function(b) return { b, p .. ":" .. line } end },
    { "mate", function(b) return { b, "-l", tostring(line), p } end }, { "nova", function(b) return { b, "open", p, "-l", tostring(line) } end },
    { "emacsclient", function(b) return { b, "-n", "+" .. line, p } end },
  }
  for _, c in ipairs(clis) do
    local b = which(c[1])
    if b then
      zwei.proc.spawn(c[2](b))
      return true
    end
  end
  N.host("edit", { path = N.expand(p), line = line })
  return true
end

function M.terminal(dir)
  local app = zwei.opt.files and zwei.opt.files.terminal or "Terminal"
  zwei.app.open(app ~= "" and app or "Terminal", { files = { dir } })
end

-- MARK: buffer

local buffer = {}

---Files collected with ⌥↑ to act on together.
function M.buffer() return buffer end

function M.buffer_add(p)
  for _, b in ipairs(buffer) do if b == p then return #buffer end end
  buffer[#buffer + 1] = p
  return #buffer
end

function M.buffer_pop() table.remove(buffer) return #buffer end
function M.buffer_clear() buffer = {} end

zwei.on("zwei.reset", function() registry = {} end)

return M
