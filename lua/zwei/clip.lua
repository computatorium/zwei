local N <const> = _zwei_native

local M = {}

function M.get(kind)
  if zwei.headless then return (N.proc_run_sync({ "pbpaste" }, {}).stdout) end
  return N.host("clip.get", { kind = kind or "text" })
end

function M.set(value, o)
  if zwei.headless and type(value) == "table" and value.image then
    local s = "set the clipboard to (read (POSIX file " .. zwei.str.applescript(N.expand(value.image)) .. ") as «class PNGf»)"
    return N.proc_run_sync({ "osascript", "-e", s }, {}).ok
  end
  if zwei.headless then
    return N.proc_run_sync({ "pbcopy" }, { stdin = tostring(type(value) == "table" and value.text or value) }).ok
  end
  local a = type(value) == "table" and zwei.tbl.copy(value) or { text = tostring(value) }
  a.transient = o and o.transient or false
  return N.host("clip.set", a)
end

function M.paste(value)
  if value ~= nil then M.set(value) end
  return N.host("clip.paste", {})
end

function M._history_files(entry)
  if entry.kind ~= "file" then return nil end
  if entry.files and #entry.files > 0 then return entry.files end
  if entry.file then return { entry.file } end
end

function M.files() return N.host("clip.get", { kind = "files" }) end
function M.image() return N.host("clip.get", { kind = "image" }) end
function M.types() return N.host("clip.types", {}) or {} end
function M.count() return N.host("clip.count", {}) or 0 end

return M
