local N <const> = _zwei_native

local M = {}

local function kinds(p)
  local k = {}
  if p.files and #p.files > 0 then k.files = true end
  if p.text and p.text ~= "" then k.text = true end
  if p.url then k.url = true end
  if p.image then k.image = true end
  return k
end

function M.start(payload) return N.host("drag.start", payload) end

function M.summary(p)
  if p.files and #p.files > 0 then
    return #p.files == 1 and zwei.path.base(p.files[1]) or (#p.files .. " files")
  end
  if p.url then return p.url end
  return zwei.str.truncate((p.text or ""):gsub("%s+", " "), 40)
end

function M.actions(p)
  local have = kinds(p)
  local out = {}
  local pkg = require("zwei.pkg")
  for _, a in ipairs(pkg.actions) do
    local ok = false
    for _, k in ipairs(a.accepts or {}) do ok = ok or have[k] end
    if ok and a.when then
      local fine, shown = pcall(a.when, p)
      ok = fine and shown
    end
    if ok then
      local item = { title = a[1] or a.title, icon = a.icon, subtitle = a.subtitle, id = "action." .. (a.pkg or "") .. "." .. (a[1] or a.title),
                     run = function() if pkg._action_gate(a) then return a.run(p) end return false end }
      local allowed, why, fix = pkg._action_gate(a)
      if not allowed then pkg._block(item, why or "Unavailable", fix) end
      out[#out + 1] = item
    end
  end
  return out
end

local function normalize(p)
  if p.file and (not p.files or #p.files == 0) then p.files = { p.file } end
  if not p.url and p.text and zwei.url.is(p.text) then
    p.url = zwei.url.full(p.text)
  end
  return p
end

function M.open(payload)
  local p = normalize(zwei.tbl.copy(payload or {}))
  local title = M.summary(p)
  local icon = p.files and "symbol:doc.on.doc" or "symbol:wand.and.stars"
  if title == "" then title = p.image and "Image" or "Actions" end
  local hidden = not zwei.visible()
  zwei.push {
    title = title, placeholder = "Search actions", icon = icon,
    items = function() return M.actions(p) end,
    empty = { icon = "wand.and.stars", title = "No Actions", subtitle = "No actions are available for this item." },
  }
  if hidden then zwei.show() end
end

function M._result_action(p)
  normalize(p)
  local have = kinds(p)
  for _, a in ipairs(require("zwei.pkg").actions) do
    for _, k in ipairs(a.accepts or {}) do
      if have[k] then
        return { "Universal Actions…", key = "cmd+shift+k", icon = "symbol:wand.and.stars",
                 run = function() M.open(p) end }
      end
    end
  end
end

function M.drop(p)
  local was_visible = zwei.visible()
  M.open(p)
  if was_visible then zwei.show() end
end

return M
