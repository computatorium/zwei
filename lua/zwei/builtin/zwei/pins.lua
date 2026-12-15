return function(paths)
  local out = {}
  for _, path in ipairs(paths) do
    local stat = zwei.fs.stat(path)
    if stat then out[#out + 1] = { path = path, dir = stat.dir } end
  end
  return out
end
