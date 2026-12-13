-- Settings come from this table so the games (and the chess engine) load only when one is played.
local GAMES <const> = {
  { "tictactoe", "Tic-Tac-Toe", "symbol:number", looks = { "glass", "candy", "ink" } },
  { "connect4", "Connect Four", "symbol:circle.grid.3x3.fill", looks = { "glass", "classic", "mono" } },
  { "chess", "Chess", "symbol:crown", looks = { "glass", "night", "slate", "wood" },
    firsts = { "white", "black", "alternate" }, first = "Play As" },
}
local LEVELS <const> = { "easy", "medium", "hard" }

local options, commands = { { "sound", true, group = "General" } }, {}

for _, g in ipairs(GAMES) do
  local id, title = g[1], g[2]
  local firsts = g.firsts or { "you", "computer", "alternate" }
  options[#options + 1] = { id .. ".opponent", "computer", choices = { "computer", "friend" }, title = "Opponent",
                            group = title }
  options[#options + 1] = { id .. ".difficulty", "medium", choices = LEVELS, title = "Difficulty", group = title }
  options[#options + 1] = { id .. ".first", firsts[1], choices = firsts, title = g.first or "First Move", group = title }
  options[#options + 1] = { id .. ".look", g.looks[1], choices = g.looks, title = "Look", group = title }
  commands[#commands + 1] = { title, icon = g[3], keywords = { "game", "play" }, run = function()
    zwei.game.play(require("zwei.builtin.games." .. id))
  end }
end

return {
  name = "games", title = "Games", icon = "symbol:gamecontroller", order = 90,
  needs = { "host" }, options = options, commands = commands,
}
