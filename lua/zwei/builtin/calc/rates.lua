-- Exchange rates from the ECB via api.frankfurter.dev: https only, nothing sent but the request; cached 12 hours.
local U <const> = require "zwei.builtin.calc.units"

local URL <const> = "https://api.frankfurter.dev/v1/latest"
local TTL <const> = 43200

local M = {}
local waiting

local function save() return zwei.store("calc") end

---Stored rates, applied to the unit table; nil until the first fetch. Never touches the network.
function M.load()
  if M.current then return M.current end
  local r = save().rates
  if type(r) == "table" and type(r.rates) == "table" then
    M.current = r
    U.set_rates(r.rates)
  end
  return M.current
end

function M.fresh()
  local r = M.load()
  return r ~= nil and os.time() - (r.at or 0) < TTL
end

local function fetch(done)
  if waiting then waiting[#waiting + 1] = done return end
  waiting = { done }
  zwei.go(function()
    local ok, res = pcall(zwei.http.get, URL, { timeout = 6 })
    local j = ok and res and res.ok and res:json()
    if type(j) == "table" and type(j.rates) == "table" then
      j.rates.EUR = 1
      M.current = { at = os.time(), date = j.date, rates = j.rates }
      save().rates = M.current
      U.set_rates(j.rates)
    end
    local w = waiting
    waiting = nil
    for _, f in ipairs(w) do f(M.current) end
  end)
end

---Fetched or stored rates; waits for the network only when there are none at all.
function M.get()
  if M.load() then
    if not M.fresh() and not waiting then fetch(function() end) end
    return M.current
  end
  return zwei.await(fetch)
end

return M
