local N <const> = _zwei_native

local M = {}

function M.get(kind)
  if zwei.headless then return (N.proc_run_sync({ "pbpaste" }, {}).stdout) end
  return N.host("clip.get", { kind = kind or "text" })
end

function M.set(value, o)
  local clear = o and tonumber(o.clear)
  if zwei.headless then
    if o and (o.concealed or o.transient or (clear and clear > 0)) then return false end
    if type(value) == "table" and value.image then
      local s = "set the clipboard to (read (POSIX file " .. zwei.str.applescript(N.expand(value.image)) .. ") as «class PNGf»)"
      return N.proc_run_sync({ "osascript", "-e", s }, {}).ok
    end
    return N.proc_run_sync({ "pbcopy" }, { stdin = tostring(type(value) == "table" and value.text or value) }).ok
  end
  local a = type(value) == "table" and zwei.tbl.copy(value) or { text = tostring(value) }
  a.transient = o and o.transient or false
  a.concealed = o and o.concealed or false
  a.clear = clear
  return N.host("clip.set", a)
end

function M.paste(value, o)
  if value ~= nil and not M.set(value, o) then return false end
  return N.host("clip.paste", {})
end

---Copy `value` and say so: `toast` names what was copied (false for none), `paste` pastes it into the front app,
---`concealed` keeps it out of clipboard history, `clear` empties the clipboard after that many seconds.
function M.copy(value, o)
  o = o or {}
  local ok = M.set(value, { concealed = o.concealed, transient = o.concealed, clear = o.clear })
  if not ok then return false end
  if o.paste then
    zwei.hide()
    return N.host("clip.paste", {})
  end
  if o.toast ~= false then
    local what = o.toast or zwei.str.oneline(type(value) == "table" and (value.text or value.file or "") or tostring(value), 60)
    if o.concealed and not o.toast then what = "password" end
    zwei.toast("Copied " .. what .. (o.clear and o.clear > 0 and (" · clears in " .. zwei.time.fmt(o.clear, "hm")) or ""),
               { icon = o.icon or "symbol:doc.on.doc" })
  end
  return ok
end

function M.files() return N.host("clip.get", { kind = "files" }) end
function M.image() return N.host("clip.get", { kind = "image" }) end
function M.types() return N.host("clip.types", {}) or {} end
function M.count() return N.host("clip.count", {}) or 0 end

return M
