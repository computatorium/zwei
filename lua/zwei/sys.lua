local N <const> = _zwei_native

local M = {}

local function sh(argv)
  if zwei._task.current() then return zwei.proc.run(argv, { timeout = 5 }) end
  return N.proc_run_sync(argv, { timeout = 5 })
end
local function osa(script) return zwei.auto.osa(script, { timeout = 5 }) end

local bin
---Path of the zwei command: the app's bundled helper, else PATH.
function M.cli()
  if bin then return bin end
  local bundle = not zwei.headless and N.host("app.bundle", {})
  local helper = bundle and (bundle .. "/Contents/Helpers/zwei")
  bin = helper and N.fs_exists(helper) and helper or N.which("zwei")
  return bin
end

---Run the zwei command with `args`: its stdout, or nil and the error. `o` goes to `zwei.proc.run` (60 s timeout).
function M.zwei(args, o)
  local b = M.cli()
  if not b then return nil, "Needs the zwei command" end
  local argv = { b }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local r = zwei.proc.run(argv, zwei.tbl.merge({ timeout = 60 }, o or {}))
  if r.ok then return r.stdout end
  local err = zwei.str.trim(r.stderr)
  return nil, err ~= "" and err or ("zwei " .. tostring(args[1]) .. " failed")
end

function M.dark(on)
  if on == nil then
    return sh({ "defaults", "read", "-g", "AppleInterfaceStyle" }).stdout:find("Dark") ~= nil
  end
  osa("tell application \"System Events\" to tell appearance preferences to set dark mode to " .. (on and "true" or "false"))
  return on and true or false
end

function M.battery()
  local out = sh({ "pmset", "-g", "batt" }).stdout
  local pct = out:match("(%d+)%%")
  if not pct then return nil end
  local h, m = out:match("(%d+):(%d+) remaining")
  return {
    percent = tonumber(pct), charging = out:find("; charging") ~= nil, plugged = out:find("AC Power") ~= nil,
    minutes = h and (tonumber(h) * 60 + tonumber(m)) or nil,
  }
end

function M.lid()
  local out = sh({ "ioreg", "-r", "-k", "AppleClamshellState", "-d", "1" }).stdout
  local state = out:match('"AppleClamshellState" = (%a+)')
  if not state then return nil end
  return state == "Yes" and "closed" or "open"
end

function M.idle()
  local out = sh({ "ioreg", "-c", "IOHIDSystem", "-d", "4" }).stdout
  local ns = out:match('"HIDIdleTime" = (%d+)')
  return ns and tonumber(ns) / 1e9 or 0
end

function M.thermal() return N.host("sys.thermal", {}) or "nominal" end

function M.wifi(on)
  local dev = sh({ "networksetup", "-listallhardwareports" }).stdout:match("Wi%-Fi\nDevice: (%w+)")
  if not dev then return nil end
  if on ~= nil then sh { "networksetup", "-setairportpower", dev, on and "on" or "off" } end
  local power = sh({ "networksetup", "-getairportpower", dev }).stdout:find(": On") ~= nil
  local ssid = sh({ "ipconfig", "getsummary", dev }).stdout:match("\n%s+SSID : ([^\n]+)")
  return { on = power, ssid = ssid, device = dev }
end

function M.bluetooth(on)
  if not N.which("blueutil") then return nil, "Needs blueutil" end
  if on ~= nil then sh { "blueutil", "--power", on and "1" or "0" } end
  return sh({ "blueutil", "--power" }).stdout:match("1") ~= nil
end

---Step the display brightness ("up"/"down"), or set it to 0–1. Returns the level when the
---`brightness` command line tool is installed.
function M.brightness(v)
  local cli = N.which("brightness")
  if type(v) == "number" and cli then
    sh { cli, tostring(math.max(0, math.min(1, v))) }
  elseif v == "up" or v == "down" then
    N.host("media.key", { key = v == "up" and "brightup" or "brightdown" })
  elseif type(v) == "number" then
    for _ = 1, 16 do N.host("media.key", { key = "brightdown" }) end
    for _ = 1, math.floor(math.max(0, math.min(1, v)) * 16 + 0.5) do N.host("media.key", { key = "brightup" }) end
  end
  if cli then return tonumber(sh({ cli, "-l" }).stdout:match("brightness (%d[%d.]*)")) end
end

---Turn a Focus (Do Not Disturb) on or off through a Shortcut, which receives "on" or "off".
function M.focus(on, shortcut)
  return zwei.auto.shortcut(shortcut or "Set Focus", on and "on" or "off")
end

---Current location `{lat, lon}` from the CoreLocationCLI tool, when installed.
function M.location()
  local cli = N.which("CoreLocationCLI")
  if not cli then return nil, "Needs CoreLocationCLI (brew install corelocationcli)" end
  local out = sh({ cli, "-once", "-format", "%latitude %longitude %address" }).stdout
  local lat, lon, addr = out:match("^(%S+) (%S+) ?(.*)$")
  if not lat then return nil, out end
  return { lat = tonumber(lat), lon = tonumber(lon), address = addr ~= "" and addr:gsub("%s+$", "") or nil }
end

function M.info()
  local function v(argv) return (sh(argv).stdout:gsub("%s+$", "")) end
  return {
    os = v { "sw_vers", "-productVersion" }, build = v { "sw_vers", "-buildVersion" },
    model = v { "sysctl", "-n", "hw.model" }, chip = v { "sysctl", "-n", "machdep.cpu.brand_string" },
    memory = tonumber(v { "sysctl", "-n", "hw.memsize" }), host = v { "scutil", "--get", "ComputerName" },
    user = os.getenv("USER"),
  }
end

function M.lock() return N.host("sys.lock", {}) end
function M.sleep() return sh { "pmset", "sleepnow" } end
function M.displaysleep() return sh { "pmset", "displaysleepnow" } end
function M.screensaver() return sh { "open", "-a", "ScreenSaverEngine" } end
function M.logout() return osa('tell application "System Events" to log out') end
function M.restart() return osa('tell application "System Events" to restart') end
function M.shutdown() return osa('tell application "System Events" to shut down') end
function M.emptytrash() return osa('tell application "Finder" to empty trash') end

function M.admin(cmd, cb)
  local script = "do shell script " .. zwei.str.applescript(cmd) .. " with administrator privileges"
  return zwei.proc.sh({ "osascript", "-e", script }, { timeout = 120 }, cb)
end

function M.perm(name) return N.host("perm", { name = name }) or "unknown" end

return M
