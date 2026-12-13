local u = require("zwei.kit").util

local ID <const> = "com.apple.Preview"

local DOCS <const> = [[
var app = Application("com.apple.Preview");
if (!app.running()) return [];
return app.documents().map(function (d) { return { name: d.name(), path: d.path() }; });]]

local COMBINE <const> = [[
ObjC.import("Quartz");
var out = $.PDFDocument.alloc.init;
for (var i = 1; i < argv.length; i++) {
  var doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(argv[i]));
  if (!doc || doc.isNil()) throw new Error("can't read " + argv[i]);
  for (var p = 0; p < doc.pageCount; p++) out.insertPageAtIndex(doc.pageAtIndex(p), out.pageCount);
}
if (!out.writeToFile(argv[0])) throw new Error("can't write " + argv[0]);
return argv[0];]]

local PAGES <const> = [[
ObjC.import("Quartz");
var doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(argv[0]));
return doc && !doc.isNil() ? doc.pageCount : null;]]

local TEXT <const> = [[
ObjC.import("Quartz");
var doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(argv[0]));
return doc && !doc.isNil() ? ObjC.unwrap(doc.string) : null;]]

local FORMATS <const> = { "png", "jpeg", "heic", "tiff", "pdf" }

local sibling = u.sibling

local function topdf(path)
  if zwei.path.ext(path):lower() == "pdf" then return path, false end
  local tmp = zwei.fs.tmp() .. ".pdf"
  u.sh { "sips", "-s", "format", "pdf", path, "--out", tmp }
  return tmp, true
end

local function combine(files, out)
  local args, temps = { out }, {}
  local ok, err = pcall(function()
    for _, f in ipairs(files) do
      local pdf, temp = topdf(f)
      args[#args + 1] = pdf
      if temp then temps[#temps + 1] = pdf end
    end
    return u.jxa(COMBINE, table.unpack(args))
  end)
  for _, t in ipairs(temps) do zwei.fs.rm(t) end
  if not ok then error(err, 0) end
  return out
end

local function files(s)
  local out = {}
  for f in tostring(s):gmatch("[^\n]+") do out[#out + 1] = zwei.path.expand(f) end
  return out
end

return {
  name = "preview", title = "Preview", app = ID, summary = "Open, combine and convert PDFs and images",
  actions = {
    { "open", "Open in Preview", params = { { "file", "file" } }, run = function(p) u.open(ID, p.file) end },
    { "combine", "Combine into PDF", returns = "path of the new PDF",
      params = { { "files", "string", hint = "one path per line; PDFs and images" }, { "out", "file", opt = true } },
      run = function(p)
        local list = files(p.files)
        if #list == 0 then error("no files", 0) end
        return combine(list, p.out or sibling(list[1], "pdf", " combined"))
      end },
    { "convert", "Convert Image", returns = "path of the converted file",
      params = { { "file", "file" }, { "format", "enum", choices = FORMATS } },
      run = function(p)
        local ext = p.format == "jpeg" and "jpg" or p.format
        local out = sibling(p.file, ext)
        u.sh { "sips", "-s", "format", p.format, p.file, "--out", out }
        return out
      end },
    { "resize", "Resize Image", returns = "path of the resized copy",
      params = { { "file", "file" }, { "size", "number", hint = "longest side in pixels" } },
      run = function(p)
        local out = sibling(p.file, zwei.path.ext(p.file), " " .. math.floor(p.size))
        u.sh { "sips", "-Z", tostring(math.floor(p.size)), p.file, "--out", out }
        return out
      end },
    { "rotate", "Rotate Image", params = { { "file", "file" }, { "degrees", "enum", choices = { "90", "180", "270" } } },
      summary = "Rotates in place", run = function(p) u.sh { "sips", "-r", p.degrees, p.file } end },
    { "pages", "Page Count", params = { { "file", "file" } }, returns = "number of PDF pages",
      run = function(p) return u.jxa(PAGES, p.file) end },
    { "text", "Extract PDF Text", params = { { "file", "file" } }, returns = "plain text",
      run = function(p) return u.jxa(TEXT, p.file) end },
  },
  sources = {
    { "documents", "Open Documents", returns = "{name, path}", ttl = 3, run = function() return u.jxa(DOCS) or {} end,
      item = function(d) return { title = d.name, subtitle = zwei.path.short(d.path or ""), file = d.path } end },
  },
}
