local N <const> = _zwei_native

local M = {}

function M.split(s, sep, plain)
  local out, pos = {}, 1
  sep = sep or "%s+"
  while true do
    local a, b = s:find(sep, pos, plain)
    if not a or b < a then break end
    out[#out + 1] = s:sub(pos, a - 1)
    pos = b + 1
  end
  out[#out + 1] = s:sub(pos)
  return out
end

function M.lines(s) return M.split(s:gsub("\n$", ""), "\n", true) end
function M.trim(s) return (s:match("^%s*(.-)%s*$")) end
function M.starts(s, p) return s:sub(1, #p) == p end
function M.ends(s, p) return p == "" or s:sub(-#p) == p end
function M.slug(s) return (s:lower():gsub("[^%w]+", "-"):gsub("^-+", ""):gsub("-+$", "")) end
function M.title(s) return (s:gsub("[_%-]+", " "):gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)) end

function M.fmt(template, vars)
  return (template:gsub("{([%w_.]+)}", function(k)
    local v = vars
    for part in k:gmatch("[^.]+") do
      if type(v) ~= "table" then return nil end
      v = v[part]
    end
    return v ~= nil and tostring(v) or nil
  end))
end

function M.truncate(s, n)
  n = math.floor(n)
  if n <= 0 then return "" end
  if #s <= n then return s end
  local length = utf8.len(s)
  if length and length > n then return s:sub(1, utf8.offset(s, n) - 1) .. "…" end
  return s
end

M.fuzzy = N.fuzzy
---Rank matches in score order, with an optional fourth argument limiting the results.
M.rank = N.rank

local function words(s)
  local out = {}
  s = s:gsub("(%l)(%u)", "%1 %2"):gsub("(%u)(%u%l)", "%1 %2")
  for w in s:gmatch("[%w\128-\255]+") do out[#out + 1] = w:lower() end
  return out
end

local CASES <const> = {
  upper = string.upper, lower = string.lower, title = M.title,
  sentence = function(s) return (s:lower():gsub("^%s*%l", string.upper):gsub("([.!?]%s+)(%l)", function(a, b) return a .. b:upper() end)) end,
  slug = M.slug,
  snake = function(s) return table.concat(words(s), "_") end,
  kebab = function(s) return table.concat(words(s), "-") end,
  camel = function(s)
    local w = words(s)
    for i = 2, #w do w[i] = w[i]:gsub("^%l", string.upper) end
    return table.concat(w)
  end,
  pascal = function(s)
    local w = words(s)
    for i = 1, #w do w[i] = w[i]:gsub("^%l", string.upper) end
    return table.concat(w)
  end,
}

---Change case: upper, lower, title, sentence, slug, snake, kebab, camel, pascal.
function M.case(s, style)
  local f = CASES[style or "lower"]
  if not f then error("unknown case " .. tostring(style), 2) end
  return f(s)
end

local B64 <const> = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function M.b64(s)
  local out = {}
  for i = 1, #s, 3 do
    local a, b, c = s:byte(i, i + 2)
    local n = (a << 16) | ((b or 0) << 8) | (c or 0)
    out[#out + 1] = B64:sub((n >> 18) + 1, (n >> 18) + 1) .. B64:sub(((n >> 12) & 63) + 1, ((n >> 12) & 63) + 1)
      .. (b and B64:sub(((n >> 6) & 63) + 1, ((n >> 6) & 63) + 1) or "=")
      .. (c and B64:sub((n & 63) + 1, (n & 63) + 1) or "=")
  end
  return table.concat(out)
end

function M.unb64(s)
  s = s:gsub("[^%w+/=_-]", ""):gsub("-", "+"):gsub("_", "/")
  local out, bits, n = {}, 0, 0
  for ch in s:gmatch("[^=]") do
    n = (n << 6) | (B64:find(ch, 1, true) - 1)
    bits = bits + 6
    if bits >= 8 then
      bits = bits - 8
      out[#out + 1] = string.char((n >> bits) & 255)
    end
  end
  return table.concat(out)
end

local ENT <const> = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;" }
local UNENT <const> = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = "\194\160" }

function M.html(s) return (s:gsub("[&<>\"']", ENT)) end

local function char(n)
  if n and n >= 0 and n <= 0x10FFFF and (n < 0xD800 or n > 0xDFFF) then return utf8.char(n) end
end

function M.unhtml(s)
  return (s:gsub("&(#?x?)(%w+);", function(p, v)
    if p == "#" then return char(tonumber(v, 10)) end
    if p == "#x" then return char(tonumber(v, 16)) end
    return UNENT[v]
  end))
end

---`s` as one single-quoted shell word.
function M.shell(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
---`s` as an AppleScript string literal.
function M.applescript(s) return '"' .. tostring(s):gsub('[\\"]', "\\%0") .. '"' end

function M.hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
function M.unhex(s) return (s:gsub("%X", ""):gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)) end

local HASH <const> = { md5 = { "md5", "-q" }, sha1 = { "shasum", "-a", "1" }, sha256 = { "shasum", "-a", "256" },
                       sha512 = { "shasum", "-a", "512" } }

---Hex digest of `s`: md5, sha1, sha256 (default) or sha512.
function M.hash(s, algo)
  local argv = HASH[algo or "sha256"]
  if not argv then error("unknown hash " .. tostring(algo), 2) end
  local out, err = zwei.sh(argv, { stdin = s })
  if not out then error(err, 2) end
  return (out:match("^%x+"))
end

local EXTRACT <const> = {
  urls = "%a[%w+.-]*://[^%s<>\"')%]]+",
  emails = "[%w._%%+-]+@[%w.-]+%.%a%a+",
  numbers = "%-?%d[%d,]*%.?%d*",
  hashtags = "#[%w_]+",
  mentions = "@[%w_]+",
  words = "[%w\128-\255']+",
}

---Every match of a common kind in `s`: urls, emails, numbers, hashtags, mentions, words.
function M.extract(s, kind)
  local pat = EXTRACT[kind or "urls"] or kind
  local out = {}
  for m in s:gmatch(pat) do
    out[#out + 1] = kind == "numbers" and (tonumber((m:gsub(",", ""))) or m) or m
  end
  return out
end

---Parse CSV into rows; with `header`, rows are tables keyed by the first row.
function M.csv(s, o)
  o = o or {}
  local sep = o.sep or ","
  local rows, row, field, i, n, quoted = {}, {}, {}, 1, #s, false
  local had_quote = false
  while i <= n do
    local c = s:sub(i, i)
    if quoted then
      if c == '"' then
        if s:sub(i + 1, i + 1) == '"' then field[#field + 1] = '"' i = i + 1 else quoted = false end
      else
        field[#field + 1] = c
      end
    elseif c == '"' then
      quoted, had_quote = true, true
    elseif c == sep then
      row[#row + 1] = table.concat(field)
      field = {}
    elseif c == "\n" or c == "\r" then
      if c == "\r" and s:sub(i + 1, i + 1) == "\n" then i = i + 1 end
      row[#row + 1] = table.concat(field)
      rows[#rows + 1], row, field, had_quote = row, {}, {}, false
    else
      field[#field + 1] = c
    end
    i = i + 1
  end
  if had_quote or #field > 0 or #row > 0 then
    row[#row + 1] = table.concat(field)
    rows[#rows + 1] = row
  end
  if not o.header or #rows == 0 then return rows end
  local keys, out = table.remove(rows, 1), {}
  for r, vals in ipairs(rows) do
    local t = {}
    for k, key in ipairs(keys) do t[key] = vals[k] end
    out[r] = t
  end
  return out
end

---Write rows (lists or keyed tables) as CSV.
function M.tocsv(rows, o)
  o = o or {}
  local sep = o.sep or ","
  local function cell(v)
    v = v == nil and "" or tostring(v)
    if v:find('[' .. sep .. '"\n\r]') then return '"' .. v:gsub('"', '""') .. '"' end
    return v
  end
  local out, keys = {}, nil
  if rows[1] and #rows[1] == 0 and next(rows[1]) then
    keys = {}
    for k in pairs(rows[1]) do keys[#keys + 1] = k end
    table.sort(keys)
    local head = {}
    for i, k in ipairs(keys) do head[i] = cell(k) end
    out[1] = table.concat(head, sep)
  end
  for _, r in ipairs(rows) do
    local line = {}
    if keys then
      for i, k in ipairs(keys) do line[i] = cell(r[k]) end
    else
      for i, v in ipairs(type(r) == "table" and r or { r }) do line[i] = cell(v) end
    end
    out[#out + 1] = #line == 1 and line[1] == "" and '""' or table.concat(line, sep)
  end
  return table.concat(out, "\n")
end

return M
