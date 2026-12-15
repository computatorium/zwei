local N <const> = _zwei_native
local M = {}
function M.list() return N.host("screen.list", {}) or {} end
function M.main() return M.list()[1] end
function M.at(x, y)
  for _, s in ipairs(M.list()) do
    local f = s.frame
    if x >= f.x and x < f.x + f.w and y >= f.y and y < f.y + f.h then return s end
  end
end

---Take a screenshot. `mode`: "screen" (default), "window" or "region" (both interactive).
---Saves to `path` (a temp file by default) or, with `clip`, copies it. Returns the path, or nil if cancelled.
function M.shot(o)
  o = o or {}
  if o.mode and o.mode ~= "screen" and o.mode ~= "region" and o.mode ~= "window" then return nil, "Choose screen, region or window" end
  local argv = { "screencapture", "-x" }
  if o.mode == "region" then argv[#argv + 1] = "-i" end
  if o.mode == "window" then argv[#argv + 1], argv[#argv + 2] = "-i", "-w" end
  if o.cursor then argv[#argv + 1] = "-C" end
  if o.clip then
    argv[#argv + 1] = "-c"
  else
    local path = N.expand(o.path or (zwei.fs.tmp() .. ".png"))
    local dir, why = N.fs_temp(zwei.path.dir(path), true)
    if not dir then return nil, why end
    local _ <close> = setmetatable({}, { __close = function() zwei.fs.rm(dir) end })
    local output = zwei.path.join(dir, "capture." .. (zwei.path.ext(path) or "png"))
    argv[#argv + 1] = output
    local _, err = zwei.sh(argv, { timeout = 120 })
    if err then return nil, err end
    local st = zwei.fs.stat(output)
    if not st or not st.file or st.size == 0 then return nil end
    local ok, reason = zwei.fs.move(output, path, { exclusive = not o.path })
    if not ok then return nil, reason end
    return path
  end
  local _, err = zwei.sh(argv, { timeout = 120 })
  if err then return nil, err end
  return true
end

local OCR <const> = [[
ObjC.import('Vision');
function run(argv) {
  var req = $.VNRecognizeTextRequest.alloc.init;
  req.recognitionLevel = argv[1] === 'fast' ? 1 : 0;
  req.usesLanguageCorrection = true;
  var h = $.VNImageRequestHandler.alloc.initWithURLOptions($.NSURL.fileURLWithPath(argv[0]), $({}));
  if (!h.performRequestsError($([req]), Ref())) return '';
  var out = [], rs = req.results;
  for (var i = 0; i < rs.count; i++) {
    var c = rs.objectAtIndex(i).topCandidates(1);
    if (c.count > 0) out.push(c.objectAtIndex(0).string.js);
  }
  return out.join('\n');
}]]

---Recognise text in an image file with the Vision framework.
function M.ocr(path, o)
  path = N.expand(path)
  if not zwei.fs.exists(path) then return nil, "no image at " .. path end
  return zwei.auto.osa(OCR, { lang = "js", args = { path, o and o.fast and "fast" or "accurate" }, timeout = 60 })
end

return M
