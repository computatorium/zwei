return function(dir)
  dir = zwei.path.expand(dir)
  if dir:sub(1, 1) ~= "/" then
    local cwd, err = zwei.proc.sh { "/bin/pwd" }
    if not cwd then error(err, 0) end
    dir = zwei.path.join(cwd, dir)
  end
  zwei.hide()
  zwei.host_op("flows.source", { path = zwei.path.join(dir, "init.lua"), root = dir })
end
