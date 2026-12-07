local game <const> = zwei.game
local IDS <const> = { "tictactoe", "connect4", "chess" }

local options, commands = { { "sound", true, group = "General" } }, {}

local function keys(t, order)
  local out = {}
  for k in pairs(t) do out[#out + 1] = k end
  table.sort(out, function(a, b) return (order and order[a] or 9) .. a < (order and order[b] or 9) .. b end)
  return out
end

for _, id in ipairs(IDS) do
  local mod = "zwei.builtin.games." .. id
  local G = require(mod)
  G.module = mod
  local levels = keys(G.levels, { easy = 1, medium = 2, hard = 3 })
  local looks = keys(G.looks, { glass = 0 })
  options[#options + 1] = { id .. ".difficulty", "medium", choices = levels, title = "Difficulty", group = G.title }
  options[#options + 1] = { id .. ".first", "you", choices = { "you", "computer", "alternate" }, title = "First Move", group = G.title }
  options[#options + 1] = { id .. ".look", looks[1], choices = looks, title = "Look", group = G.title }
  commands[#commands + 1] = { G.title, icon = G.icon, keywords = { "game", "play" }, run = function() game.play(G) end }
end

return {
  name = "games", title = "Games", icon = "symbol:gamecontroller", order = 90,
  needs = { "host" }, options = options, commands = commands,
}
