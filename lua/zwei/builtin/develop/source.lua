return function(dir)
  dir = zwei.path.expand(dir)
  zwei.hide()
  zwei.host_op("flows.source", { path = zwei.path.join(dir, "init.lua"), root = dir })
end
