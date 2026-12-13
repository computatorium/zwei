-- Exchange rates from the ECB via api.frankfurter.dev: https only, nothing sent but the request; cached 12 hours.
local U <const> = require "zwei.builtin.calc.units"

local URL <const> = "https://api.frankfurter.dev/v1/latest"
local TTL <const> = 43200

local M = {}

local function adopt(r)
  if type(r) == "table" and type(r.rates) == "table" and r ~= M.current then
    M.current = r
    U.set_rates(r.rates)
  end
  return M.current
end

---Rates fetched or loaded this session, applied to the unit table. Never touches the network.
function M.load() return M.current or adopt(zwei.store.peek("calc.rates")) end

function M.fresh()
  return M.current ~= nil and os.time() - (M.current.at or 0) < TTL
end

local failed = -math.huge

local function fetch()
  local res = zwei.http.get(URL, { timeout = 6 })
  local j = res and res.ok and res:json()
  if type(j) ~= "table" or type(j.rates) ~= "table" then
    failed = os.time()
    return nil
  end
  j.rates.EUR = 1
  return { at = os.time(), date = j.date, rates = j.rates }
end

---Cached rates; waits for the network only when there are none at all, otherwise refreshes in the background.
function M.get()
  if M.fresh() then return M.current end
  -- After a failed fetch (offline), wait a minute before trying again instead of fetching per keystroke.
  if os.time() - failed < 60 then return M.current end
  return adopt(zwei.store.cache("calc.rates", TTL, fetch, { stale = true }))
end

return M
