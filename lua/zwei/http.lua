local N <const> = _zwei_native
local task <const> = zwei._task

local M = {}
local Response = {}
Response.__index = Response

function Response:json() return N.json_decode(self.body) end

function M.request(req, cb)
  local marker = "\nZwei HTTP response\n"
  local argv = { "curl", "-q", "-sS", "-L", "-w", "%{stderr}" .. marker .. "%{response_code}\n%{header_json}", "--globoff", "--proto", "=https,http", "--proto-redir", "=https,http", "--max-time", tostring(req.timeout or 20), "-X", req.method or "GET" }
  -- Headers can hold tokens, so they go through a private file rather than argv.
  local lines = {}
  for k, v in pairs(req.headers or {}) do lines[#lines + 1] = k .. ": " .. tostring(v):gsub("[\r\n]", " ") end
  local hfile = #lines > 0 and os.tmpname() or nil
  if hfile then
    local f <close> = assert(io.open(hfile, "w"))
    f:write(table.concat(lines, "\n"), "\n")
    argv[#argv + 1], argv[#argv + 2] = "-H", "@" .. hfile
  end
  local function clean() if hfile then os.remove(hfile) hfile = nil end end
  local body = req.body
  if type(body) == "table" then
    body = N.json_encode(body)
    argv[#argv + 1], argv[#argv + 2] = "-H", "Content-Type: application/json"
  end
  if body then argv[#argv + 1], argv[#argv + 2] = "--data-binary", "@-" end
  if req.output then argv[#argv + 1], argv[#argv + 2] = "-o", N.expand(req.output) end
  argv[#argv + 1], argv[#argv + 2] = "--", zwei.url.build(req.url, req.query)
  return task.call(function(done)
    local id = N.proc_run(argv, { stdin = body }, function(r)
      clean()
      local diagnostics, code, raw_headers = r.stderr:match("^(.-)" .. marker .. "(%d%d%d)\n(.*)$")
      if not r.ok then
        return done(nil, ((diagnostics or r.stderr):gsub("^curl: %(%d+%) ", ""):gsub("%s+$", "")))
      end
      local status = tonumber(code)
      local headers = raw_headers and N.json_decode(raw_headers)
      if not status or type(headers) ~= "table" then return done(nil, "Could not read the HTTP response headers") end
      for k, values in pairs(headers) do headers[k] = values[#values] end
      done(setmetatable({ ok = status >= 200 and status < 300, status = status, headers = headers, body = r.stdout },
                        Response))
    end)
    return function()
      N.proc_kill(id)
      clean()
    end
  end, cb)
end

function M.get(url, opts, cb)
  if type(opts) == "function" then cb, opts = opts, nil end
  local req = zwei.tbl.copy(opts or {})
  req.url = url
  return M.request(req, cb)
end

function M.post(url, body, opts, cb)
  if type(opts) == "function" then cb, opts = opts, nil end
  local req = zwei.tbl.copy(opts or {})
  req.url, req.body, req.method = url, body, "POST"
  return M.request(req, cb)
end

function M.download(url, path, cb)
  return task.call(function(done)
    local dest = N.expand(path)
    local dir = zwei.path.dir(dest)
    if dir == "" then dir = "/" elseif dir:sub(1, 1) ~= "/" then dir = "./" .. dir end
    local temp = N.proc_run_sync({ "/usr/bin/mktemp", zwei.path.join(dir, ".zwei-download.XXXXXXXX") }, {})
    if not temp.ok then done(nil, "Could not create a download in the destination folder"); return end
    local staging = temp.stdout:gsub("\n$", "")
    local cancelled = false
    local id = N.proc_run({ "curl", "-q", "-fsSL", "--globoff", "--proto", "=https,http", "--proto-redir", "=https,http",
                            "-o", staging, "--", url }, {}, function(r)
      if cancelled then os.remove(staging); return end
      local ok, err
      if r.ok then ok, err = os.rename(staging, dest) else err = r.stderr:gsub("%s+$", "") end
      if ok then done(path) else os.remove(staging); done(nil, err) end
    end)
    return function() cancelled = true; N.proc_kill(id); os.remove(staging) end
  end, cb)
end

return M
