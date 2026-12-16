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

local sources <const> = { screen = ":", window = ".", region = "@" }

local function capture(argv, interactive)
  local _, err = zwei.sh(argv, { timeout = 120 })
  if interactive and err == "exit 1" then return nil end
  if err then return nil, err end
  return true
end

---Save to a path, a timestamped PNG in dir, or a temp file. clip and im skip the file.
function M.shot(o)
  o = o or {}
  local mode = o.mode or "screen"
  if not sources[mode] then return nil, "Choose screen, region or window" end
  local backend = o.im and "pst" or o.backend or "native"
  local argv, interactive
  if backend == "pst" then
    local pst = zwei.proc.which("pst")
    if not pst then return nil, "Install pst on your PATH or choose macOS in Screenshot settings" end
    argv, interactive = { pst, "-s" }, mode == "region"
    if o.cursor then argv[#argv + 1] = "-c" end
    if o.im and o.clip then argv[#argv + 1] = "--copy" end
    argv[#argv + 1] = sources[mode]
    if o.im or o.clip then argv[#argv + 1] = o.im and "im" or "+" end
  elseif backend == "native" then
    argv, interactive = { "/usr/sbin/screencapture", "-x" }, mode ~= "screen"
    argv[#argv + 1] = interactive and "-i" or "-m"
    if mode == "window" then argv[#argv + 1] = "-w" end
    if o.cursor and not interactive then argv[#argv + 1] = "-C" end
    if o.clip then argv[#argv + 1] = "-c" end
  else
    return nil, "Choose macOS or pst"
  end
  if o.im or o.clip then return capture(argv, interactive) end

  local path = o.path
  if path then
    local target, err = N.fs_target(path)
    if not target then return nil, err end
  elseif o.dir then
    local folder = N.expand(o.dir)
    if folder:sub(1, 1) ~= "/" then return nil, "Choose a full path for the screenshot folder" end
    local ok, err = zwei.fs.mkdir(folder)
    if not ok then return nil, err end
    path = zwei.path.join(folder, os.date("Screenshot %Y-%m-%d at %H.%M.%S.png"))
  end
  path = N.expand(path or (zwei.fs.tmp() .. ".png"))
  local stage <close>, why = zwei.fs._stage(zwei.path.dir(path))
  if not stage then return nil, why end
  local output = zwei.path.join(stage.path, "capture." .. (zwei.path.ext(path) or "png"))
  -- pst expands strftime codes even in the parent directory.
  argv[#argv + 1] = backend == "pst" and output:gsub("%%", "%%%%") or output
  local ok, err = capture(argv, interactive)
  if not ok then return nil, err end
  local st = zwei.fs.stat(output)
  if not st or not st.file or st.size == 0 then return nil end
  for name in zwei.fs.names(path) do
    local moved, reason, taken = zwei.fs.move(output, name, { exclusive = not o.path })
    if moved then return name end
    if not taken then return nil, reason end
  end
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
