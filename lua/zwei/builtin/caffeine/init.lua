local power, time, gfx = zwei.power, zwei.time, zwei.gfx
local saved = zwei.store("caffeine")
local S = { holds = nil, ends = nil }

local function opt() return zwei.opt.caffeine end
local function active() return S.holds ~= nil end
local function left() return S.ends and math.max(0, S.ends - os.time()) or nil end

local function label()
  if not active() then return "Caffeine is off" end
  local l = left()
  local s = l and ("Awake · " .. time.fmt(l, "long") .. " left") or "Awake until turned off"
  return S.lid and (s .. " · lid closed OK") or s
end

local function refresh() zwei.refresh("caffeine") end

local function release()
  for _, h in ipairs(S.holds or {}) do h:release() end
  S.holds = nil
  for _, k in ipairs { "timer", "poke", "watch" } do
    if S[k] then S[k]:stop() end
    S[k] = nil
  end
end

local lid_task, lid_guard

local function cancel_enable()
  if lid_guard then zwei.fs.rm(lid_guard) end
  lid_guard = nil
end

local function lid_off()
  if saved.lid then
    local ok, err = power.nosleep(false)
    if not ok then return nil, err end
    saved.lid = nil
  end
  S.lid, S.lid_until = false, nil
  return true
end

local function lid_allowed(o)
  local b = zwei.sys.battery()
  return not b or b.plugged or (o.lid.on_battery and not o.stop.on_battery
    and (o.stop.battery == 0 or b.percent > o.stop.battery))
end

local function set_lid(on)
  S.wants_lid = on
  if not on then cancel_enable() end
  if lid_task and not lid_task:done() then return end
  if on == (S.lid == true) and (on or not saved.lid) then return end
  lid_task = zwei.go(function()
    while true do
      if S.wants_lid then
        if S.lid then break end
        local cur, err = power.nosleep()
        if cur == false then
          local guard = zwei.fs.tmp()
          local ready
          ready, err = zwei.fs.write(guard, "caffeine")
          if ready then
            lid_guard = guard
            saved.lid = true
            zwei.store.flush()
            cur, err = power.nosleep(true, nil, guard)
            local cancelled = lid_guard ~= guard
            cancel_enable()
            if cancelled then cur, err = false, nil end
          end
        end
        if not cur then
          if err then
            S.wants_lid = false
            zwei.toast("Lid mode unavailable: " .. tostring(err))
          end
        else
          S.lid = true
          S.lid_until = os.time() + opt().lid.max
          if not lid_allowed(opt()) then S.wants_lid = false end
        end
      else
        local ok, err = lid_off()
        if not ok then
          zwei.toast("Could not restore lid sleep: " .. tostring(err), { kind = "error" })
          break
        end
        if not S.wants_lid then break end
      end
    end
    refresh()
  end)
end

local function shutdown()
  S.wants_lid = false
  cancel_enable()
  if lid_task and not lid_task:done() then lid_task:cancel() end
  local ok, err = lid_off()
  if not ok then zwei.log.warn("caffeine", err) end
end

local function stop(reason)
  if not active() then return end
  release()
  set_lid(false)
  S.ends, saved.ends = nil, nil
  if reason == "done" and opt().notify.done then zwei.notify { title = "Caffeine", body = "Your Mac can sleep again" } end
  if reason and reason ~= "done" and reason ~= "user" then zwei.toast("Caffeine off: " .. reason) end
  zwei.emit("caffeine.stop", reason)
  refresh()
end

local function watch()
  if S.ends and os.time() >= S.ends then return stop("done") end
  local o = opt()
  local b = zwei.sys.battery()
  if b and not b.plugged then
    if o.stop.on_battery then return stop("unplugged") end
    if o.stop.battery > 0 and b.percent <= o.stop.battery then return stop("battery low") end
  end
  if S.wants_lid and (not lid_allowed(o) or S.lid_until and os.time() >= S.lid_until) then set_lid(false) end
  refresh()
end

local function start(secs)
  release()
  local o = opt()
  local b = zwei.sys.battery()
  if b and not b.plugged and (o.stop.on_battery or o.stop.battery > 0 and b.percent <= o.stop.battery) then
    set_lid(false)
    S.ends, saved.ends = nil, nil
    zwei.toast(o.stop.on_battery and "Plug in to use Caffeine" or "Battery is too low for Caffeine")
    refresh()
    return
  end
  local holds = {}
  local function hold(kind)
    local h, err = power.hold(kind, "Zwei Caffeine")
    if h then holds[#holds + 1] = h else zwei.log.warn("caffeine", err) end
  end
  if o.keep.display then hold("display") elseif o.keep.system then hold("system") end
  if o.keep.ac then hold("ac") end
  if o.keep.disk then hold("disk") end
  if #holds == 0 and not o.keep.active then hold("system") end
  S.holds = holds
  if o.keep.active then
    power.poke("Zwei Caffeine")
    S.poke = zwei.timer.every(30, function() power.poke("Zwei Caffeine") end)
  end
  secs = secs or o.duration
  S.ends = secs > 0 and os.time() + secs or nil
  saved.ends = S.ends or 0
  if S.ends then S.timer = zwei.timer.at(S.ends, function() stop("done") end) end
  S.watch = zwei.timer.every(60, watch)
  set_lid(o.lid.awake and lid_allowed(o) and zwei.has { "hw:lid" } == true)
  zwei.emit("caffeine.start", S.ends)
  refresh()
end

local function toggle()
  if active() then stop("user") else start() end
end

local function at_hour(h, m)
  local t = os.date("*t")
  t.hour, t.min, t.sec = h, m or 0, 0
  local at = os.time(t)
  if at <= os.time() then at = at + 86400 end
  return at
end

local function presets()
  local items = {}
  for _, p in ipairs(opt().presets) do
    local secs = p == "" and 0 or time.parse(p)
    if secs then
      items[#items + 1] = { secs > 0 and ("For " .. time.fmt(secs, "long")) or "Until Turned Off",
                            run = function() start(secs) end }
    end
  end
  return items
end

local function untils()
  local out, h = {}, tonumber(os.date("%H"))
  for i = 1, 6 do
    local at = at_hour((h + i) % 24)
    out[#out + 1] = { "Until " .. time.stamp(at, "time"), detail = time.fmt(at - os.time(), "long"),
                      run = function() start(at - os.time()) end }
  end
  out[#out + 1] = "-"
  local morning = at_hour(9)
  out[#out + 1] = { "Until Tomorrow Morning", detail = os.date("%a ", morning) .. time.stamp(morning, "time"), run = function() start(morning - os.time()) end }
  return out
end

-- Restart with the new settings, keeping the time left (0 means until turned off).
local function restart() if active() then start(S.ends and math.max(1, left()) or 0) end end

local function protection(name, key)
  return { name, toggle = "caffeine." .. key, run = restart }
end

local function menu()
  local out = { { header = label() } }
  if active() then out[#out + 1] = { "Turn Off", icon = "symbol:cup.and.saucer", run = function() stop("user") end } end
  for _, p in ipairs(presets()) do out[#out + 1] = p end
  out[#out + 1] = { "Until…", items = untils }
  out[#out + 1] = "-"
  out[#out + 1] = { "Stay Awake With Lid Closed", icon = "symbol:laptopcomputer", toggle = "caffeine.lid.awake",
                    needs = { "hw:lid" }, detail = S.lid and "Active" or "Asks for your password",
                    run = restart }
  out[#out + 1] = { "Protection", icon = "symbol:shield", items = {
    protection("Keep Display Awake", "keep.display"),
    protection("Keep System Awake", "keep.system"),
    protection("Keep Disks Active", "keep.disk"),
    protection("Prevent Sleep on Power Adapter", "keep.ac"),
    protection("Simulate Activity", "keep.active"),
  } }
  out[#out + 1] = "-"
  out[#out + 1] = { "Caffeine Settings…", icon = "symbol:gearshape", run = function() zwei.settings.open("caffeine") end }
  return out
end


local FRAMES <const> = 24

local function cup(w, h, it)
  local s = it.s
  local cx, cy = w / 2 - 1, h / 2 + 1.5
  local x0, x1, top, bot = cx - 5.5, cx + 3.5, cy - 2, cy + 5
  gfx.color("text")
  gfx.width(1.5)
  gfx.cap("round")
  local body = gfx.path():move(x0, top):line(x1, top):line(x1, bot - 3):quad(x1, bot, x1 - 3, bot)
    :line(x0 + 3, bot):quad(x0, bot, x0, bot - 3):close()
  gfx.draw(s.on and "fill" or "line", body)
  gfx.arc("line", x1 + 0.3, top + 2.6, 2.2, -math.pi / 2, math.pi / 2)
  gfx.line(x0 - 1.5, bot + 2.2, x1 + 1.5, bot + 2.2)
  if s.lid then gfx.circle("fill", w - 2.6, 4.2, 1.9) end
  if not s.on then return end
  local t = (it.frame or 0) / FRAMES
  gfx.width(1.2)
  for i = 0, 2 do
    local x = x0 + 2 + i * 2.6
    local a = 0.35 + 0.65 * (0.5 + 0.5 * math.sin((t + i / 3) * math.pi * 2))
    local pts = {}
    for k = 0, 10 do
      local y = top - 1.6 - k * 0.62
      pts[#pts + 1] = x + 0.9 * math.sin(k * 0.75 - (t * math.pi * 2) + i * 2)
      pts[#pts + 1] = y
    end
    gfx.color("text", a)
    gfx.line(table.unpack(pts))
  end
end

return {
  name = "caffeine", title = "Caffeine", icon = "symbol:cup.and.saucer", order = 40,
  needs = { "host" },
  options = {
    { "duration", "1h", type = "duration", group = "Session" },
    { "presets", { "15m", "30m", "1h", "2h", "4h", "0" }, group = "Session" },
    { "start_on_launch", false, group = "Session" },
    { "restore", true, title = "Resume After Restart", group = "Session" },
    { "keep.display", true, title = "Keep Display Awake", group = "Protection" },
    { "keep.system", true, title = "Keep System Awake", group = "Protection" },
    { "keep.disk", false, title = "Keep Disks Active", group = "Protection" },
    { "keep.ac", false, title = "Prevent Sleep on Power Adapter", group = "Protection" },
    { "keep.active", false, title = "Simulate Activity", group = "Protection" },
    { "lid.awake", false, title = "Stay Awake With Lid Closed", group = "Lid" },
    { "lid.on_battery", false, title = "Allow on Battery", group = "Lid" },
    { "lid.max", "2h", type = "duration", title = "Time Limit", group = "Lid" },
    { "stop.battery", 10, min = 0, max = 90, unit = "%", title = "Stop Below Battery", group = "Stop" },
    { "stop.on_battery", false, title = "Stop When Unplugged", group = "Stop" },
    { "notify.done", true, title = "Notify When Finished", group = "Notifications" },
    { "menu.show", "always", choices = { "always", "active", "never" }, title = "Show Icon", group = "Menu Bar" },
    { "menu.title", "remaining", choices = { "none", "remaining" }, title = "Title", group = "Menu Bar" },
    { "menu.steam", true, title = "Animate Steam", group = "Menu Bar" },
    { "menu.click", "toggle", choices = { "toggle", "menu" }, title = "Click", group = "Menu Bar" },
  },
  bar = {
    id = "caffeine", order = 95, show = "caffeine.menu.show", w = 20, draw = cup, menu = menu,
    fps = 10, frames = FRAMES,
    state = function()
      local o, l = opt().menu, left()
      return {
        on = active(), active = active(), lid = S.lid or false, tooltip = label(),
        title = (active() and l and o.title == "remaining") and time.fmt(l, "hm") or nil,
        animate = active() and o.steam, every = (active() and l) and 1 or nil,
      }
    end,
    click = function()
      if opt().menu.click == "toggle" then toggle() else return "menu" end
    end,
  },
  hotkeys = { { "toggle", "", title = "Toggle Caffeine", run = function() toggle() end } },
  commands = {
    { "Caffeinate", icon = "symbol:cup.and.saucer.fill", keywords = { "awake", "sleep", "caffeine" },
      state = function() return active() and label() or nil end,
      when = function() return not active() end, run = function() start() end },
    { "Caffeinate for…", icon = "symbol:timer", keywords = { "awake", "caffeine" },
      run = function()
        local item = zwei.pick(presets(), { title = "Caffeinate", placeholder = "Duration" })
        if item then item.run() end
      end },
    { "Decaffeinate", icon = "symbol:cup.and.saucer", keywords = { "sleep", "caffeine", "off" },
      state = label, when = active, run = function() stop("user") end },
  },
  setup = function()
    local o = opt()
    if saved.lid then shutdown() end
    if o.restore and saved.ends == 0 then
      start(0)
    elseif o.restore and saved.ends and saved.ends > os.time() then
      start(saved.ends - os.time())
    elseif o.start_on_launch then
      start()
    end
    zwei.on("zwei.quit", shutdown)
    zwei.on("sys.wake", function() if active() then watch() end end)
  end,
  teardown = function()
    release()
    shutdown()
  end,
}
