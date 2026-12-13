-- zwei.sql: SQLite through the native db_* calls. Each connection has its own thread; queries yield in a task.
local N <const> = _zwei_native

local M = {}
local Db = {}
Db.__index = Db
Db.__close = function(db) db:close() end

---Open a database. `readonly` opens it read-only; `copy` reads a snapshot of another app's database (with its WAL).
function M.open(path, o) return setmetatable({ h = N.db_open(path, o or {}) }, Db) end

---Rows of `sql` as tables keyed by column name, or nil and the error. `params` binds `?` (a list) or `:name`.
function Db:query(sql, params, mode)
  if not self.h then return nil, "database closed" end
  if N.db_run_async then
    return zwei._task.await(function(done) N.db_run_async(self.h, mode or "all", sql, params, done) end)
  end
  return N.db_run(self.h, mode or "all", sql, params)
end

---The first row, or nil (and the error).
function Db:one(sql, params)
  local rows, err = self:query(sql, params, "one")
  return rows and rows[1], err
end

---Run a statement: `{changes, id}`, or nil and the error.
function Db:exec(sql, params) return self:query(sql, params, "exec") end

function Db:close()
  if self.h then N.db_close(self.h) end
  self.h = nil
end

---Rows from a read-only snapshot of another app's database, then close it; `{}` when there is no such file.
function M.read(path, sql, params)
  path = zwei.path.expand(path)
  if not zwei.fs.exists(path) then return {} end
  local db <close> = M.open(path, { copy = true, readonly = true })
  return db:query(sql, params)
end

return M
