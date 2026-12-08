local N <const> = _zwei_native
local task <const> = zwei._task

local M = {
  read = N.fs_read, write = function(path, data, o) return N.fs_write(path, data, o and o.append or false) end,
  exists = N.fs_exists, stat = N.fs_stat, mkdir = N.fs_mkdir, rm = N.fs_remove, move = N.fs_move,
  copy = N.fs_copy, glob = N.fs_glob,
}

function M._list(path, o)
  local out, err = N.fs_list(path)
  if o and o.hidden then return out, err end
  local shown = {}
  for _, e in ipairs(out) do
    if e.name:sub(1, 1) ~= "." then shown[#shown + 1] = e end
  end
  return shown, err
end

function M.list(path, o) return M._list(path, o) end

function M.tmp(name)
  return (os.getenv("TMPDIR") or "/tmp/"):gsub("/?$", "/") .. (name or ("zwei-" .. os.time() .. math.random(1e6)))
end

function M.trash(path)
  if zwei.headless then return nil, "Only available in the Zwei app" end
  return N.host("fs.trash", { path = N.expand(path) })
end

---Ask for a file or folder in the standard open panel.
---`folder`, `multiple`, `prompt`, `types` (extensions or UTIs), `at` (start folder). nil when cancelled.
function M.choose(o)
  o = o or {}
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
  if not out or out == "" then return nil end
  local paths = {}
  for p in out:gmatch("[^\n]+") do paths[#paths + 1] = p:gsub("(.)/$", "%1") end
  if o.multiple then return paths end
  return paths[1]
end

function M.kind(path) return N.host("fs.kind", { path = N.expand(path) }) end

function M.watch(path, fn, o)
  o = o or {}
  local id = N.host("fs.watch", { path = N.expand(path), recursive = o.recursive or false, names = o.names,
                                  files = o.files, hidden = o.hidden, skip = o.skip })
  local off = zwei.on("fs.change", function(e)
    if e.id == id then fn(e.paths) end
  end)
  return { stop = function()
    off()
    N.host("fs.unwatch", { id = id })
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
    local id = N.proc_run(argv, { timeout = spec.timeout or 5, max_nul_records = limit <= 500 and limit or nil }, function(r)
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
