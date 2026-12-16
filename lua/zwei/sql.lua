local N <const> = _zwei_native

local M = {}
local Db = {}
Db.__index = Db
Db.__close = function(db) db:close() end

function M.open(path, o) return setmetatable({ h = N.db_open(path, o or {}) }, Db) end

function Db:query(sql, params, mode)
  if not self.h then return nil, "database closed" end
  if N.db_run_async then
    return zwei._task.await(function(done) N.db_run_async(self.h, mode or "all", sql, params, done) end)
  end
  return N.db_run(self.h, mode or "all", sql, params)
end

function Db:one(sql, params)
  local rows, err = self:query(sql, params, "one")
  return rows and rows[1], err
end

function Db:exec(sql, params) return self:query(sql, params, "exec") end

function Db:close()
  if self.h then N.db_close(self.h) end
  self.h = nil
end

function M.read(path, sql, params)
  local db <close> = M.open(path, { copy = true, readonly = true, _optional = true })
  return db:query(sql, params)
end

return M
