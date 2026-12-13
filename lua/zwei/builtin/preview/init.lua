local K <const> = require "zwei.kit"
local pv <const> = K.preview

local ICON <const> = "symbol:photo.on.rectangle"
local IMAGE <const> = { png = true, jpg = true, jpeg = true, heic = true, tif = true, tiff = true, gif = true, bmp = true,
                        webp = true }

local function files(filter, what)
  local list = K.finder.selection()
  if #list == 0 then
    local p = zwei.selection()
    list = p and p.files or {}
  end
  local out = {}
  for _, f in ipairs(list) do
    local ext = (zwei.path.ext(f) or ""):lower()
    if not filter or filter(ext) then out[#out + 1] = f end
  end
  if #out == 0 then error("Select " .. (what or "files") .. " in Finder first", 0) end
  return out
end

local function image(ext) return IMAGE[ext] end
local function pdf(ext) return ext == "pdf" end
local function either(ext) return IMAGE[ext] or ext == "pdf" end

local function done(paths)
  zwei.toast(#paths == 1 and ("Saved " .. zwei.path.base(paths[1])) or ("Saved " .. zwei.str.plural(#paths, "file")), { icon = ICON })
  if paths[1] then K.finder.reveal(paths[1]) end
end

local function each(filter, fn)
  return function()
    local out = {}
    for _, f in ipairs(files(filter)) do out[#out + 1] = fn(f) end
    done(out)
  end
end

return {
  name = "preview", title = "Preview", icon = ICON, order = 66, needs = { "kit:preview", "kit:finder" },
  options = {
    { "format", "png", choices = { "png", "jpeg", "heic", "tiff", "pdf" }, title = "Convert To", group = "Images" },
    { "size", 1600, type = "int", min = 64, max = 8192, title = "Resize Longest Side", unit = "px", group = "Images" },
  },
  commands = {
    { "Preview: Combine Selection into PDF", icon = "symbol:doc.on.doc", keywords = { "merge", "pdf", "join" },
      run = function()
        local list = files(either)
        table.sort(list, function(a, b) return zwei.path.base(a):lower() < zwei.path.base(b):lower() end)
        done { pv.combine { files = table.concat(list, "\n") } }
      end },
    { "Preview: Convert Selected Images", icon = "symbol:photo.on.rectangle", keywords = { "png", "jpeg", "heic", "format" },
      run = each(image, function(f) return pv.convert { file = f, format = zwei.opt.preview.format } end) },
    { "Preview: Convert Selected Images To…", icon = "symbol:photo.on.rectangle", run = function()
      local pick = zwei.pick({ "png", "jpeg", "heic", "tiff", "pdf" }, { title = "Convert To", icon = ICON })
      if not pick then return end
      local format = type(pick) == "table" and pick.title or pick
      local out = {}
      for _, f in ipairs(files(image, "images")) do out[#out + 1] = pv.convert { file = f, format = format } end
      done(out)
    end },
    { "Preview: Resize Selected Images", icon = "symbol:arrow.down.right.and.arrow.up.left", keywords = { "scale", "shrink" },
      run = each(image, function(f) return pv.resize { file = f, size = zwei.opt.preview.size } end) },
    { "Preview: Rotate Selected Images", icon = "symbol:rotate.right", run = function()
      for _, f in ipairs(files(image, "images")) do pv.rotate { file = f, degrees = "90" } end
      zwei.toast("Rotated", { icon = ICON })
    end },
    { "Preview: PDF Page Count", icon = "symbol:number", run = function()
      local parts = {}
      for _, f in ipairs(files(pdf, "PDFs")) do parts[#parts + 1] = zwei.path.base(f) .. ": " .. tostring(pv.pages(f) or "?") end
      zwei.toast(table.concat(parts, "\n"), { icon = ICON })
    end },
    { "Preview: Copy PDF Text", icon = "symbol:text.quote", keywords = { "extract" }, run = function()
      local parts = {}
      for _, f in ipairs(files(pdf, "PDFs")) do parts[#parts + 1] = pv.text(f) or "" end
      zwei.clip.copy(table.concat(parts, "\n\n"), { toast = "PDF text", icon = ICON })
    end },
    { "Preview: Open Selection", icon = ICON, run = function()
      for _, f in ipairs(files(either)) do pv.open(f) end
    end },
    { "Preview: Open Documents", icon = ICON,
      view = { title = "Preview Documents", icon = ICON, placeholder = "Search open documents",
               items = function() return K.items("preview", "documents") end,
               empty = { icon = "doc", title = "No Open Documents", subtitle = "Documents open in Preview appear here." } } },
  },
}
