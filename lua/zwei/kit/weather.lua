local u = require("zwei.kit").util

local ID <const> = "com.apple.weather"

local function fetch(place, units)
  local r, err = zwei.http.get("https://wttr.in/" .. zwei.url.encode(place or "") .. "?format=j1", { timeout = 10 })
  if not r or not r.ok then error("weather lookup failed: " .. tostring(err or (r and r.status)), 0) end
  local data = r:json()
  if type(data) ~= "table" or not data.current_condition then error("weather lookup failed", 0) end
  local us = units == "us"
  return data, us and "F" or "C", us
end

local function area(data)
  local a = data.nearest_area and data.nearest_area[1]
  return a and a.areaName and a.areaName[1] and a.areaName[1].value or nil
end

return {
  name = "weather", title = "Weather", app = ID, summary = "Current conditions and a short forecast",
  actions = {
    { "open", "Open Weather", run = function() u.open(ID) end },
    { "now", "Current Weather", returns = "{place, temp, feels, desc, humidity, wind, unit}",
      params = { { "place", "string", opt = true, hint = "city; blank for your location" },
                 { "units", "enum", choices = { "metric", "us" }, default = "metric" } },
      run = function(p)
        local data, unit, us = fetch(p.place, p.units)
        local c = data.current_condition[1]
        return {
          place = area(data), unit = unit, desc = c.weatherDesc[1].value, humidity = tonumber(c.humidity),
          temp = tonumber(us and c.temp_F or c.temp_C), feels = tonumber(us and c.FeelsLikeF or c.FeelsLikeC),
          wind = tonumber(us and c.windspeedMiles or c.windspeedKmph),
        }
      end },
  },
  sources = {
    { "forecast", "Forecast", returns = "{date, high, low, desc, unit}", ttl = 900,
      params = { { "place", "string", opt = true }, { "units", "enum", choices = { "metric", "us" }, default = "metric" } },
      run = function(p)
        local data, unit, us = fetch(p.place, p.units)
        local out = {}
        for i, d in ipairs(data.weather or {}) do
          local mid = d.hourly and d.hourly[5] or (d.hourly or {})[1]
          out[i] = { date = d.date, unit = unit, high = tonumber(us and d.maxtempF or d.maxtempC),
                     low = tonumber(us and d.mintempF or d.mintempC), desc = mid and mid.weatherDesc[1].value or "" }
        end
        return out
      end,
      item = function(d)
        return { title = string.format("%s  %s° / %s°%s", d.date, d.high or "?", d.low or "?", d.unit), subtitle = d.desc,
                 icon = "symbol:cloud.sun" }
      end },
  },
}
