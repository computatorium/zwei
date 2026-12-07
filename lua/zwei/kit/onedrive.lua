local u = require("zwei.kit").util

local ID <const> = "com.microsoft.OneDrive"

local function folder()
  local dirs = zwei.fs.glob(zwei.path.expand("~/Library/CloudStorage/OneDrive*"))
  table.sort(dirs)
  return dirs[1]
end

return {
  name = "onedrive", title = "OneDrive", app = ID, url = "https://www.microsoft.com/microsoft-365/onedrive/download",
  summary = "Find and reveal the OneDrive folder",
  actions = {
    { "open", "Open OneDrive", run = function() u.open(ID) end },
    { "folder", "Folder Path", returns = "path of the OneDrive folder or nil", run = folder },
    { "reveal", "Show Folder", run = function()
      local f = folder()
      if not f then error("no OneDrive folder in ~/Library/CloudStorage", 0) end
      zwei.open(f)
    end },
  },
  sources = {
    { "folders", "Synced Folders", returns = "{path}", ttl = 300,
      run = function()
        return zwei.tbl.map(zwei.fs.glob(zwei.path.expand("~/Library/CloudStorage/OneDrive*")),
                            function(p) return { path = p, title = zwei.path.base(p) } end)
      end,
      item = function(f) return { title = f.title, file = f.path, icon = "symbol:cloud", run = function() zwei.open(f.path) end } end },
  },
}
