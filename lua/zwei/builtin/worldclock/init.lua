local Z = {}

local function opt() return zwei.opt.worldclock end

local function offset(z)
  if z.offset == 0 then return "Same time" end
  local h = z.offset / 3600
  local s = (h > 0 and "+" or "−") .. (math.abs(h) % 1 == 0 and math.floor(math.abs(h)) or string.format("%.1f", math.abs(h))) .. "h"
  if z.day ~= 0 then s = s .. (z.day > 0 and " · Tomorrow" or " · Yesterday") end
  return s
end

local function sky(z) return (z.hour >= 7 and z.hour < 19) and "symbol:sun.max" or "symbol:moon.stars" end

return {
  name = "worldclock", title = "World Clock", icon = "symbol:globe", order = 63,
  needs = { "host" },
  options = {
    { "zones", { "America/New_York", "Europe/London", "Asia/Tokyo" }, title = "Time Zones" },
    { "title", "first", choices = { "first", "all", "icon" }, title = "Menu Bar Shows" },
  },
  bar = {
    id = "worldclock", order = 40, default = false, every = 60,
    state = function()
      Z = zwei.bar.zones(opt().zones)
      local first = Z[1]
      if not first then return { icon = "symbol:globe" } end
      local mode, parts = opt().title, {}
      if mode == "icon" then return { icon = "symbol:globe", tooltip = first.city .. " " .. first.time } end
      for i, z in ipairs(Z) do
        if mode == "all" or i == 1 then parts[#parts + 1] = z.abbr .. " " .. z.time end
      end
      return { title = table.concat(parts, "  "), icon = "", tooltip = first.city }
    end,
    menu = function()
      local out = { { header = "World Clock" } }
      for _, z in ipairs(Z) do
        out[#out + 1] = { z.city .. "  " .. z.time, icon = sky(z), detail = offset(z) .. " · " .. z.abbr,
                          run = function() zwei.clip.set(z.city .. " " .. z.time) end }
      end
      out[#out + 1] = "-"
      out[#out + 1] = { "Edit Time Zones…", icon = "symbol:gearshape", run = function() zwei.settings.open("worldclock") end }
      return out
    end,
  },
}
