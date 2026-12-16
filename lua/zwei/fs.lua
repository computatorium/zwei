local N <const> = _zwei_native
local task <const> = zwei._task

local M = { exists = N.fs_exists, stat = N.fs_stat, mkdir = N.fs_mkdir, rm = N.fs_remove, glob = N.fs_glob }

---Contents, or the first `max` bytes; nil, err when unreadable.
function M.read(path, o) return N.fs_read(path, o and o.max) end

---Replaces the file in one step, so readers never see half of it; `append` adds to the end, `atomic = false` writes in place.
function M.write(path, data, o)
  o = o or {}
  return N.fs_write(path, data, o.append and "append" or o.atomic ~= false and "atomic" or nil)
end

---`exclusive` fails (nil, err, true) instead of replacing an existing `b`.
function M.move(a, b, o)
  if o and o.exclusive then return N.fs_move_exclusive(a, b) end
  return N.fs_move(a, b)
end

---Copies a file; `clone` copies a folder or file with `cp -c` (APFS clone, keeps metadata).
function M.copy(a, b, o)
  if not (o and o.clone) then return N.fs_copy(a, b) end
  local from, why = N.fs_target(a, true)
  if not from then return nil, why end
  local to, reason = N.fs_target(b)
  if not to then return nil, reason end
  local _, err = zwei.proc.sh { "/bin/cp", "-cpR", from, to }
  if err then return nil, err end
  return true
end

function M._stage(dir)
  local path, err, close = N.fs_temp(dir, true)
  if not path then return nil, err end
  return setmetatable({ path = path, name = zwei.path.base(path) }, { __close = close })
end

---A token that changes whenever the folder's entries change; nil, err when it isn't a folder.
M.stamp = N.fs_dir_stamp

function M.list(path, o)
  local out, err = N.fs_list(path)
  if o and o.hidden then return out, err end
  local shown = {}
  for _, e in ipairs(out) do
    if e.name:sub(1, 1) ~= "." then shown[#shown + 1] = e end
  end
  return shown, err
end

---Candidate paths for `p`: `p`, then `name 2.ext`, `name 3.ext`…
function M.names(p)
  local dir, base = zwei.path.dir(p), zwei.path.base(p)
  local stem, e = zwei.path.split(base)
  local n = 0
  return function()
    n = n + 1
    if n == 1 then return p end
    if n > 9999 then error("No available name for " .. p, 0) end
    return dir .. "/" .. stem .. " " .. n .. (e and ("." .. e) or "")
  end
end

---A path like `p` that doesn't exist yet. With `ext`, a sibling of `p` named `<stem><tag>.<ext>`.
function M.free(p, ext, tag)
  p = N.expand(p)
  if ext then p = zwei.path.join(zwei.path.dir(p), zwei.path.stem(p) .. (tag or "") .. "." .. ext) end
  for name in M.names(p) do
    if not N.fs_exists(name) then return name end
  end
end

function M.tmp(name)
  if name and (name:find("[/%z]") or name:match("^%s*$") or name == "." or name == "..") then
    error("Choose a single temporary file name", 0)
  end
  return (os.getenv("TMPDIR") or "/tmp/"):gsub("/?$", "/") .. (name or ("zwei-" .. os.time() .. math.random(1e6)))
end

function M.trash(path)
  if zwei.headless then return nil, "Only available in the Zwei app" end
  local item, err = N.fs_target(path, true)
  if not item then return nil, err end
  return N.host("fs.trash", { path = item })
end

---Ask for a file (or `folder`) in the open panel: `multiple`, `prompt`, `message`, `types` (extensions or UTIs),
---`at` (start folder). A path, a list with `multiple`, nil when cancelled.
function M.choose(o)
  o = o or {}
  local function finish(paths)
    if type(paths) ~= "table" then paths = paths and { paths } or {} end
    if #paths == 0 then return nil end
    if o.multiple then return paths end
    return paths[1]
  end
  if not zwei.headless then
    return finish(task.call(function(done)
      N.host_async("files.choose", { dir = o.folder or false, prompt = o.prompt, message = o.message,
                                     start = o.at and N.expand(o.at), multi = o.multiple, types = o.types }, done)
    end))
  end
  local s = { "choose", o.folder and "folder" or "file" }
  if o.prompt then s[#s + 1] = "with prompt " .. zwei.str.applescript(o.prompt) end
  if not o.folder and o.types and #o.types > 0 then
    local t = {}
    for i, x in ipairs(o.types) do t[i] = zwei.str.applescript(x) end
    s[#s + 1] = "of type {" .. table.concat(t, ", ") .. "}"
  end
  if o.at then s[#s + 1] = "default location POSIX file " .. zwei.str.applescript(N.expand(o.at)) end
  if o.multiple then s[#s + 1] = "with multiple selections allowed" end
  local script = "set r to " .. table.concat(s, " ") .. [[

set out to ""
if class of r is list then
  repeat with f in r
    set out to out & POSIX path of f & linefeed
  end repeat
else
  set out to POSIX path of r
end if
return out]]
  local out = zwei.auto.osa(script, { timeout = 600 })
  local paths = {}
  for p in (out or ""):gmatch("[^\n]+") do paths[#paths + 1] = p:gsub("(.)/$", "%1") end
  return finish(paths)
end

function M.kind(path) return N.host("fs.kind", { path = N.expand(path) }) end

function M.watch(path, fn, o)
  o = o or {}
  local id = N.host("fs.watch", { path = N.expand(path), recursive = o.recursive or false, names = o.names,
                                  files = o.files, hidden = o.hidden, skip = o.skip, index = o._index })
  if not id or id == 0 then
    if not o._index and not zwei.headless then N.report(N.owner() or "files", "Could not watch " .. path) end
    return { _failed = true, stop = function() end }
  end
  local off = zwei.on("fs.change", function(e)
    if e.id == id then fn(e.paths) end
  end)
  return { stop = function()
    if not id then return end
    off()
    N.host("fs.unwatch", { id = id })
    id = nil
  end }
end

function M.search(spec, cb)
  if type(spec) == "string" then spec = { name = spec } end
  local limit = math.max(0, math.floor(tonumber(spec.limit) or 60))
  local argv = { "mdfind", "-0" }
  for _, dir in ipairs(spec.within or {}) do
    argv[#argv + 1], argv[#argv + 2] = "-onlyin", N.expand(dir)
  end
  local name = (spec.name or ""):gsub('[\\"*]', "")
  local q = spec.query or string.format('kMDItemFSName == "*%s*"cd', name)
  if spec.kind then q = string.format('(%s) && kMDItemContentTypeTree == "%s"', q, spec.kind) end
  argv[#argv + 1] = q
  return task.call(function(done)
    if limit == 0 then done({}); return end
    local id = N.proc_run(argv, { timeout = spec.timeout or 5, max_nul_records = limit <= 4096 and limit or nil }, function(r)
      if not r.ok then done({}, r.stderr ~= "" and r.stderr or "Spotlight search failed"); return end
      local out = {}
      for line in r.stdout:gmatch("[^%z]+") do
        if #out >= limit then break end
        out[#out + 1] = line
      end
      done(out)
    end)
    return function() N.proc_kill(id) end
  end, cb)
end

return M
