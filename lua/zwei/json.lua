local N <const> = _zwei_native
local array <const> = { __array = true }
local M = { encode = N.json_encode, null = N.json_null }

function M.decode(s) return N.json_decode(s, array) end

---`format(text)` pretty-prints JSON text: the result, or nil and why it isn't JSON.
function M.format(s) return N.text_transform("json", s) end

return M
