local N <const> = _zwei_native
local F <const> = zwei.files
local fs, path = zwei.fs, zwei.path

local M = {}
local seq = 0

local function done(out, verb)
  if not out then return end
  zwei.toast((verb or "Created") .. " " .. path.base(out), { icon = "file:" .. out })
end

local function sh(argv, o)
  local r = N.proc_run_sync(argv, o or {})
  if not r.ok then error((r.stderr ~= "" and r.stderr or r.stdout):gsub("%s+$", ""), 0) end
  return r.stdout
end

local function native(op, args)
  local r, err = F.native(op, args)
  if not r then error(err, 0) end
  return r
end

local function sibling(p, suffix, e)
  local stem = F.split(path.base(p))
  return F.free(path.join(path.dir(p), stem .. (suffix or "") .. "." .. e))
end

local function read(p, max)
  local f = io.open(p, "rb")
  if not f then return nil end
  local s = f:read(max or 10 * 1024 * 1024)
  f:close()
  return s
end

-- MARK: universal

local function apps(p)
  local out = {}
  for _, a in ipairs(F.apps(p)) do
    out[#out + 1] = { a.name .. (a.default and " (default)" or ""), icon = "app:" .. a.path,
                      run = function() zwei.app.open(a.path, { files = { p } }) end }
    if a.default and #out == 1 then out[#out + 1] = "-" end
  end
  if #out == 0 then out[1] = { "No Apps", disabled = "No installed app opens this file" } end
  out[#out + 1] = "-"
  out[#out + 1] = { "Other…", icon = "symbol:ellipsis.circle", run = F.guarded(function()
    local chosen = F.choose { files = true, prompt = "Open", message = "Choose an app to open " .. path.base(p), start = "/Applications" }
    if chosen then zwei.app.open(chosen, { files = { p } }) end
  end) }
  return out
end

local function compress(p)
  local out = {}
  for _, f in ipairs(F.formats) do
    local item = { f.title, icon = f.id == "keka" and "bundle:com.aone.keka" or "symbol:doc.zipper", run = F.guarded(function()
      done(F.compress({ p }, f.id))
    end) }
    if f.needs then
      local ok, why = zwei.has(f.needs)
      if not ok then item.disabled, item.run = why, nil end
    end
    out[#out + 1] = item
  end
  return out
end

local function rename(p)
  local name = zwei.ask("Rename", { title = "Rename " .. path.base(p), default = path.base(p), ok = "Rename", icon = "symbol:pencil" })
  if not name or name == "" or name == path.base(p) then return end
  if name:find("/") then error("Names can't contain “/”", 0) end
  local dest = path.join(path.dir(p), name)
  if fs.exists(dest) and dest:lower() ~= p:lower() then error("“" .. name .. "” already exists", 0) end
  sh { "/bin/mv", p, dest }
  zwei.toast("Renamed to " .. name, { icon = "file:" .. dest })
end

local function move(p)
  local dir = F.choose { prompt = "Move", message = "Move " .. path.base(p) .. " to…", start = path.dir(p) }
  if not dir then return end
  local dest = dir .. "/" .. path.base(p)
  if fs.exists(dest) then error("“" .. path.base(p) .. "” already exists there", 0) end
  sh { "/bin/mv", "-n", p, dest }
  zwei.toast("Moved to " .. path.short(dir), { icon = "file:" .. dest })
end

local function duplicate(p)
  local stem, e = F.split(path.base(p))
  local dest = F.free(path.join(path.dir(p), stem .. " copy" .. (e and ("." .. e) or "")))
  sh { "/bin/cp", "-cRp", p, dest }
  done(dest)
end

local function trash(p)
  local n = F.trash({ p })
  if n > 0 then
    zwei.toast("Moved " .. path.base(p) .. " to Trash" .. (F.can_untrash() and " · Put Back with “Undo Trash”" or ""), { icon = "symbol:trash" })
  end
end

function M.menu(p, dir)
  local t = F.types(p, dir)
  local folder = t.folder and p or path.dir(p)
  local copy = {
    { "Copy Path", key = "cmd+shift+c", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(p) end },
    { "Copy File", key = "cmd+c", icon = "symbol:doc.on.clipboard", run = function() zwei.clip.set { files = { p } } end },
    { "Copy Name", key = "cmd+alt+c", icon = "symbol:textformat", run = function() zwei.clip.set(path.base(p)) end },
    { "Copy as Markdown Link", icon = "symbol:link", run = function()
      zwei.clip.set("[" .. path.base(p) .. "](file://" .. p:gsub("[ %%()]", function(c) return string.format("%%%02X", c:byte()) end) .. ")")
    end },
  }
  if t.text and t.file then
    copy[#copy + 1] = { "Copy Contents", icon = "symbol:text.alignleft", run = F.guarded(function()
      local s = read(p)
      if not s then error("Can't read " .. path.base(p), 0) end
      zwei.clip.set(s)
      zwei.toast("Copied " .. #s .. " bytes")
    end) }
  end
  if t.image then
    copy[#copy + 1] = { "Copy Image", icon = "symbol:photo.on.rectangle", run = function()
      if zwei.headless then zwei.clip.set { image = p } else N.host("files.copyimage", { path = p }) end
    end }
  end
  local list = {
    { "Reveal in Finder", key = "cmd+enter", icon = "symbol:folder", run = function() zwei.open(p, { reveal = true }) end },
    { "Quick Look", key = "cmd+y", icon = "symbol:eye", keep_open = true, run = function() zwei.quicklook(p) end },
    { "Open With", icon = "symbol:arrow.up.forward.app", items = function() return apps(p) end },
    { "Get Info", key = "cmd+i", icon = "symbol:info.circle", run = F.guarded(function()
      local r = N.host("files.finder", { verb = "info", paths = { p }, ask = true })
      if type(r) == "table" and r.error then error(r.error == "denied" and "Allow Zwei to control Finder in Privacy & Security › Automation" or r.error, 0) end
    end) },
    { "Share…", key = "cmd+shift+s", icon = "symbol:square.and.arrow.up", keep_open = true,
      run = function() N.host("files.share", { paths = { p } }) end },
    "-",
    { "Copy", icon = "symbol:doc.on.doc", items = copy },
    { "Rename…", key = "cmd+r", icon = "symbol:pencil", run = F.guarded(function() rename(p) end) },
    { "Duplicate", key = "cmd+d", icon = "symbol:plus.square.on.square", run = F.guarded(function() duplicate(p) end) },
    { "Move to…", icon = "symbol:folder.badge.plus", run = F.guarded(function() move(p) end) },
    { "Compress", icon = "symbol:doc.zipper", items = function() return compress(p) end },
  }
  local typed = F.typed(p, dir)
  if #typed > 0 then
    list[#list + 1] = "-"
    for _, a in ipairs(typed) do list[#list + 1] = a end
  end
  list[#list + 1] = "-"
  list[#list + 1] = { "Open in Terminal", key = "cmd+t", icon = "symbol:terminal", run = function() F.terminal(folder) end }
  list[#list + 1] = { "Open in Editor", key = "cmd+e", icon = "symbol:chevron.left.forwardslash.chevron.right",
                      run = function() F.edit(p) end }
  list[#list + 1] = "-"
  list[#list + 1] = { "Move to Trash", key = "cmd+delete", icon = "symbol:trash", run = F.guarded(function() trash(p) end) }
  return list
end

-- MARK: images

for _, f in ipairs { { "PNG", "png" }, { "JPEG", "jpeg" }, { "HEIC", "heic" } } do
  F.action { "Convert to " .. f[1], types = { "image" }, group = "Image", icon = "symbol:photo",
             when = function(p) local e = (path.ext(p) or ""):lower() return e ~= f[2] and not (f[2] == "jpeg" and e == "jpg") end,
             run = function(p) done(native("files.image", { path = p, format = f[2] }).path) end }
end

F.action { "Resize…", types = { "image" }, group = "Image", icon = "symbol:arrow.up.left.and.arrow.down.right", run = function(p)
  local sizes = {}
  for _, n in ipairs { 512, 1024, 1600, 2048, 3840 } do sizes[#sizes + 1] = { title = n .. " px", subtitle = "Longest side", value = n } end
  local pick = zwei.pick(sizes, { title = "Resize " .. path.base(p), placeholder = "Longest side…" })
  if pick then done(native("files.image", { path = p, max = pick.value }).path) end
end }

F.action { "Set as Wallpaper", types = { "image" }, group = "Image", icon = "symbol:menubar.dock.rectangle", needs = "host",
           run = function(p) N.host("files.wallpaper", { path = p }) zwei.toast("Wallpaper set") end }

F.action { "Remove Background", types = { "image" }, group = "Image", icon = "symbol:person.crop.rectangle", needs = { "host", "os:14.0" },
           run = function(p)
             local hud = F.progress("Removing background")
             hud.set(nil, path.base(p))
             local ok, r = pcall(native, "files.cutout", { path = p })
             hud.done()
             if not ok then error(r, 0) end
             done(r.path)
           end }

-- MARK: PDF

F.action { "Combine with…", types = { "pdf" }, group = "PDF", icon = "symbol:doc.on.doc", needs = "host", run = function(p)
  local more = F.choose { files = true, multi = true, prompt = "Combine", message = "Choose PDFs or images to append", start = path.dir(p) }
  if not more then return end
  local list = { p }
  for _, f in ipairs(type(more) == "table" and more or { more }) do list[#list + 1] = f end
  local r = native("files.pdf", { op = "combine", paths = list, out = sibling(p, " combined", "pdf") })
  done(r.path)
end }

F.action { "Extract Pages…", types = { "pdf" }, group = "PDF", icon = "symbol:doc.text", needs = "host", run = function(p)
  local pages = zwei.ask("Pages", { title = "Extract pages from " .. path.base(p), placeholder = "Pages, like 1-3, 5", ok = "Extract" })
  if pages and pages ~= "" then done(native("files.pdf", { op = "extract", paths = { p }, pages = pages }).path) end
end }

F.action { "Compress", types = { "pdf" }, group = "PDF", icon = "symbol:arrow.down.right.and.arrow.up.left", needs = "host", run = function(p)
  local r = native("files.pdf", { op = "compress", paths = { p } })
  zwei.toast(string.format("Saved %s · %d%% smaller", path.base(r.path), math.floor((1 - r.after / r.before) * 100)), { icon = "file:" .. r.path })
end }

-- MARK: video and audio

local function duration(p)
  local probe = zwei.proc.which("ffprobe")
  if not probe then return nil end
  local r = N.proc_run_sync({ probe, "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", p }, { timeout = 5 })
  return tonumber((r.stdout or ""):match("[%d.]+"))
end

local function ffmpeg(p, args, out, title)
  local total = duration(p)
  local argv = { zwei.proc.which("ffmpeg"), "-hide_banner", "-nostats", "-progress", "pipe:1", "-y", "-i", p }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  argv[#argv + 1] = out
  local ok, err = F.run(argv, { title = title, detail = "ffmpeg", parse = function(line)
    local us = line:match("^out_time_us=(%d+)") or line:match("^out_time_ms=(%d+)")
    if us and total and total > 0 then return tonumber(us) / 1e6 / total end
  end })
  if not ok then
    fs.rm(out)
    error(err, 0)
  end
  return out
end

local function export(p, preset, kind, out, title)
  seq = seq + 1
  local id = "export" .. seq
  local hud = F.progress(title, function() N.host("files.export.cancel", { id = id }) end)
  hud.set(nil, "AVFoundation")
  local off = zwei.on("files.export", function(e) if e.id == id then hud.set(e.value, "AVFoundation") end end)
  local ok, r = pcall(native, "files.export", { id = id, path = p, preset = preset, type = kind, out = out })
  off()
  hud.done()
  if not ok then error(r, 0) end
  return r.path
end

local function convert(spec)
  return function(p)
    local out = sibling(p, spec.suffix or "", spec.ext)
    local title = "Converting " .. path.base(p)
    if zwei.proc.which("ffmpeg") and spec.ff then
      done(ffmpeg(p, spec.ff, out, title))
    elseif spec.af then
      local argv = { "/usr/bin/afconvert" }
      for _, a in ipairs(spec.af) do argv[#argv + 1] = a end
      argv[#argv + 1] = p
      argv[#argv + 1] = out
      local ok, err = F.run(argv, { title = title, detail = "afconvert" })
      if not ok then error(err, 0) end
      done(out)
    elseif spec.preset then
      done(export(p, spec.preset, spec.ext, out, title))
    else
      error("Needs ffmpeg (brew install ffmpeg)", 0)
    end
  end
end

local VIDEO <const> = {
  { "Convert to MP4 (H.264)", ext = "mp4", ff = { "-c:v", "libx264", "-preset", "medium", "-crf", "20", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart" },
    preset = "AVAssetExportPresetHighestQuality" },
  { "Convert to HEVC", ext = "mov", suffix = " HEVC", ff = { "-c:v", "hevc_videotoolbox", "-q:v", "65", "-tag:v", "hvc1", "-c:a", "aac", "-b:a", "192k" },
    preset = "AVAssetExportPresetHEVCHighestQuality" },
  { "Compress to 1080p", ext = "mp4", suffix = " 1080p", ff = { "-vf", "scale='min(1920,iw)':-2", "-c:v", "h264_videotoolbox", "-b:v", "6M", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart" },
    preset = "AVAssetExportPreset1920x1080" },
  { "Compress to 720p", ext = "mp4", suffix = " 720p", ff = { "-vf", "scale='min(1280,iw)':-2", "-c:v", "h264_videotoolbox", "-b:v", "2500k", "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart" },
    preset = "AVAssetExportPreset1280x720" },
  { "Extract Audio", ext = "m4a", ff = { "-vn", "-c:a", "aac", "-b:a", "256k" }, preset = "AVAssetExportPresetAppleM4A" },
}
for _, v in ipairs(VIDEO) do
  F.action { v[1], types = { "video" }, group = "Video", icon = "symbol:film", needs = { any = { "cli:ffmpeg", "host" } }, run = convert(v) }
end

local AUDIO <const> = {
  { "Convert to M4A (AAC)", ext = "m4a", af = { "-f", "m4af", "-d", "aac", "-b", "256000" }, ff = { "-vn", "-c:a", "aac", "-b:a", "256k" } },
  { "Convert to Apple Lossless", ext = "m4a", suffix = " lossless", af = { "-f", "m4af", "-d", "alac" }, ff = { "-vn", "-c:a", "alac" } },
  { "Convert to WAV", ext = "wav", af = { "-f", "WAVE", "-d", "LEI16" }, ff = { "-vn", "-c:a", "pcm_s16le" } },
  { "Convert to MP3", ext = "mp3", ff = { "-vn", "-c:a", "libmp3lame", "-q:a", "2" }, needs = "cli:ffmpeg" },
}
for _, a in ipairs(AUDIO) do
  F.action { a[1], types = { "audio" }, group = "Audio", icon = "symbol:waveform", needs = a.needs,
             when = function(p) return (path.ext(p) or ""):lower() ~= a.ext or a.suffix ~= nil end, run = convert(a) }
end

-- MARK: text, JSON, code

local function pretty(s, indent)
  local out, depth, i, n = {}, 0, 1, #s
  local function nl() if indent then out[#out + 1] = "\n" .. string.rep(indent, depth) end end
  while i <= n do
    local c = s:sub(i, i)
    if c == '"' then
      local j = i + 1
      while j <= n do
        local d = s:sub(j, j)
        if d == "\\" then j = j + 2 elseif d == '"' then break else j = j + 1 end
      end
      out[#out + 1] = s:sub(i, j)
      i = j
    elseif c == "{" or c == "[" then
      local k = s:find("[^%s]", i + 1)
      local close = k and s:sub(k, k)
      if close == "}" or close == "]" then
        out[#out + 1] = c .. close
        i = k
      else
        out[#out + 1] = c
        depth = depth + 1
        nl()
      end
    elseif c == "}" or c == "]" then
      depth = depth - 1
      nl()
      out[#out + 1] = c
    elseif c == "," then
      out[#out + 1] = ","
      nl()
    elseif c == ":" then
      out[#out + 1] = indent and ": " or ":"
    elseif not c:match("%s") then
      out[#out + 1] = c
    end
    i = i + 1
  end
  return table.concat(out) .. (indent and "\n" or "")
end
M.pretty = pretty

local function rewrite(p, indent)
  local s = read(p, 64 * 1024 * 1024)
  if not s then error("Can't read " .. path.base(p), 0) end
  local ok = pcall(zwei.json.decode, s)
  if not ok then error(path.base(p) .. " isn't valid JSON", 0) end
  local r = pretty(s, indent)
  if r == s then return zwei.toast("Already " .. (indent and "formatted" or "minified")) end
  fs.write(p, r)
  zwei.toast((indent and "Formatted " or "Minified ") .. path.base(p), { icon = "file:" .. p })
end

F.action { "Format", types = { "json" }, group = "JSON", icon = "symbol:text.alignleft", run = function(p) rewrite(p, "  ") end }
F.action { "Minify", types = { "json" }, group = "JSON", icon = "symbol:arrow.right.and.line.vertical.and.arrow.left", run = function(p) rewrite(p, nil) end }

F.action { "Open at Line…", types = { "code", "text" }, icon = "symbol:text.line.first.and.arrowtriangle.forward", run = function(p)
  local line = zwei.ask("Line", { title = "Open " .. path.base(p) .. " at line", placeholder = "Line number", ok = "Open" })
  if line and tonumber(line) then F.edit(p, math.floor(tonumber(line))) end
end }

-- MARK: apps, folders, fonts, disk images, installers

F.action { "Show Package Contents", types = { "bundle" }, group = "App", icon = "symbol:shippingbox",
           run = function(p) zwei.open(fs.exists(p .. "/Contents") and (p .. "/Contents") or p, { reveal = true }) end }

F.action { "Uninstall…", types = { "app" }, group = "App", icon = "symbol:trash.slash", run = function(p)
  if p:match("^/System/") then error("macOS apps can't be removed", 0) end
  if not zwei.confirm("Move " .. path.base(p) .. " to the Trash?", { ok = "Uninstall", danger = true }) then return end
  for _, a in ipairs(zwei.app.running()) do
    if a.path == p then a:quit() zwei.wait(1) end
  end
  F.trash({ p })
  zwei.toast("Uninstalled " .. path.stem(p), { icon = "symbol:trash" })
end }

F.action { "Copy Item Names", types = { "folder" }, group = "Folder", icon = "symbol:list.bullet", run = function(p)
  local names = {}
  for _, e in ipairs(fs.list(p)) do names[#names + 1] = e.name end
  zwei.clip.set(table.concat(names, "\n"))
  zwei.toast("Copied " .. #names .. " names")
end }

F.action { "New Text File", types = { "folder" }, group = "Folder", icon = "symbol:doc.badge.plus", run = function(p)
  local dest = F.free(p .. "/untitled.txt")
  fs.write(dest, "")
  zwei.open(dest, { reveal = true })
end }

F.action { "Install Font", types = { "font" }, group = "Font", icon = "symbol:textformat", run = function(p)
  local dest = zwei.path.expand("~/Library/Fonts/") .. path.base(p)
  if fs.exists(dest) then return zwei.toast(path.base(p) .. " is already installed") end
  sh { "/bin/cp", p, dest }
  zwei.toast("Installed " .. path.stem(p), { icon = "symbol:textformat" })
end }

F.action { "Open in Font Book", types = { "font" }, group = "Font", icon = "bundle:com.apple.FontBook",
           run = function(p) zwei.app.open("com.apple.FontBook", { files = { p } }) end }

F.action { "Mount", types = { "dmg" }, group = "Disk Image", icon = "symbol:externaldrive.badge.plus", run = function(p)
  local hud = F.progress("Mounting " .. path.base(p))
  hud.set(nil, "hdiutil")
  local r = N.proc_run_sync({ "/usr/bin/hdiutil", "attach", "-plist", p }, { timeout = 120 })
  hud.done()
  if not r.ok then error((r.stderr or ""):gsub("%s+$", ""), 0) end
  local mount = r.stdout:match("<key>mount%-point</key>%s*<string>([^<]+)</string>")
  if mount then zwei.open(mount) end
  zwei.toast("Mounted " .. path.base(mount or p))
end }

F.action { "Verify", types = { "dmg" }, group = "Disk Image", icon = "symbol:checkmark.seal", run = function(p)
  local ok, err = F.run({ "/usr/bin/hdiutil", "verify", p }, { title = "Verifying " .. path.base(p), detail = "hdiutil" })
  zwei.toast(ok and (path.base(p) .. " is intact") or err, { kind = ok and nil or "error" })
end }

F.action { "Inspect Contents", types = { "pkg" }, group = "Installer", icon = "symbol:list.bullet.rectangle", run = function(p)
  local out = sh({ "/usr/sbin/pkgutil", "--payload-files", p }, { timeout = 30 })
  local items = {}
  for line in out:gmatch("[^\n]+") do
    if line ~= "." and #items < 5000 then
      local f = line:gsub("^%./", "/")
      items[#items + 1] = { title = f, icon = "symbol:doc", text = f }
    end
  end
  zwei.push { title = path.base(p), placeholder = "Search " .. #items .. " installed files", icon = "file:" .. p, items = items }
  return false
end }

F.action { "Check Signature", types = { "pkg" }, group = "Installer", icon = "symbol:checkmark.seal", run = function(p)
  local r = N.proc_run_sync({ "/usr/sbin/pkgutil", "--check-signature", p }, { timeout = 10 })
  local status = (r.stdout or ""):match("Status: ([^\n]+)") or "unknown"
  zwei.toast("Signature: " .. status, { kind = status:find("no signature") and "warn" or nil })
end }

F.action { "Expand to Folder", types = { "pkg" }, group = "Installer", icon = "symbol:folder", run = function(p)
  local dest = F.free(path.join(path.dir(p), path.stem(p)))
  local ok, err = F.run({ "/usr/sbin/pkgutil", "--expand-full", p, dest }, { title = "Expanding " .. path.base(p) })
  if not ok then error(err, 0) end
  done(dest)
end }

-- MARK: archives

F.action { "Extract", types = { "archive" }, group = "Archive", icon = "symbol:arrow.up.bin", key = "cmd+shift+x", run = function(p)
  local dest, tool = F.extract(p)
  if dest then zwei.toast("Extracted " .. path.base(dest) .. (tool and (" with " .. tool) or ""), { icon = "file:" .. dest }) end
end }

F.action { "Extract to…", types = { "archive" }, group = "Archive", icon = "symbol:folder", run = function(p)
  local dir = F.choose { prompt = "Extract", message = "Extract " .. path.base(p) .. " to…", start = path.dir(p) }
  if not dir then return end
  local dest = F.extract(p, { into = dir })
  if dest then zwei.open(dest, { reveal = true }) end
end }

F.action { "Browse Contents", types = { "archive" }, group = "Archive", icon = "symbol:list.bullet", run = function(p)
  local r = N.proc_run_sync({ "/usr/bin/bsdtar", "-tf", p }, { timeout = 10 })
  local items = {}
  for line in (r.stdout or ""):gmatch("[^\n]+") do
    if #items < 5000 and not line:match("__MACOSX") then
      items[#items + 1] = { title = line:match("([^/]+/?)$") or line, subtitle = line, icon = line:sub(-1) == "/" and "symbol:folder" or "type:" .. (line:match("%.(%w+)$") or "txt"), text = line }
    end
  end
  zwei.push { title = path.base(p), placeholder = "Search " .. #items .. " items", icon = "file:" .. p, items = items }
  return false
end }

-- MARK: previews

zwei.preview.register { name = "package.json", run = function(p)
  local ok, t = pcall(zwei.json.decode, read(p) or "")
  if not ok or type(t) ~= "table" or not t.name then return nil end
  local meta = {}
  local function add(k, v) if v and v ~= "" then meta[#meta + 1] = { k, tostring(v) } end end
  add("Version", t.version)
  add("Description", t.description)
  add("License", t.license)
  add("Type", t.type)
  local deps, dev = 0, 0
  for _ in pairs(type(t.dependencies) == "table" and t.dependencies or {}) do deps = deps + 1 end
  for _ in pairs(type(t.devDependencies) == "table" and t.devDependencies or {}) do dev = dev + 1 end
  add("Dependencies", deps .. " · " .. dev .. " dev")
  add("Engines", type(t.engines) == "table" and t.engines.node and ("node " .. t.engines.node) or nil)
  local rows = {}
  for k, v in pairs(type(t.scripts) == "table" and t.scripts or {}) do rows[#rows + 1] = { k, tostring(v) } end
  table.sort(rows, function(a, b) return a[1] < b[1] end)
  local base = { title = t.name, subtitle = "npm package", icon = "file:" .. p, meta = meta }
  if #rows == 0 then return zwei.preview.text(read(p), "json", base) end
  return zwei.preview.table({ "Script", "Command" }, rows, base)
end }

zwei.preview.register { name = "Cargo.toml", run = function(p)
  local s = read(p)
  if not s then return nil end
  local section, pkg, deps = nil, {}, {}
  for line in s:gmatch("[^\n]+") do
    local sec = line:match("^%[([^%]]+)%]")
    if sec then section = sec
    else
      local k, v = line:match("^([%w_%-]+)%s*=%s*(.+)$")
      if k and section == "package" then pkg[k] = v:match('^"(.-)"') or v end
      if k and section and section:match("dependencies$") then
        deps[#deps + 1] = { title = k, detail = (v:match('^"(.-)"') or v:match('version%s*=%s*"(.-)"') or (v:match("path") and "local") or (v:match("git") and "git") or "")
          .. (section ~= "dependencies" and ("  · " .. section:gsub("%-?dependencies$", ""):gsub("^target%..*", "target")) or ""),
          icon = "symbol:shippingbox" }
      end
    end
  end
  if not pkg.name and #deps == 0 then return nil end
  local meta = {}
  for _, k in ipairs { "version", "edition", "description", "license", "rust-version" } do
    if pkg[k] then meta[#meta + 1] = { k:gsub("^%l", string.upper):gsub("%-", " "), pkg[k] } end
  end
  meta[#meta + 1] = { "Dependencies", tostring(#deps) }
  return zwei.preview.list(deps, { title = pkg.name or path.base(path.dir(p)), subtitle = pkg.name and "Rust crate" or "Cargo workspace",
                                   icon = "file:" .. p, meta = meta })
end }

return M
