---@meta

---@alias zwei.Color string|number[]|{kind: "linear"|"radial"} `"accent"`, `"text"`, `"dim"`, `"#ff8800"`, `"#ff880080"`, `{1, .5, 0, .8}`, palette names, or a gradient

---@class zwei.Path
local Path = {}
---@return zwei.Path
function Path:move(x, y) end
---@return zwei.Path
function Path:line(x, y) end
---@return zwei.Path
function Path:curve(cx1, cy1, cx2, cy2, x, y) end
---@return zwei.Path
function Path:quad(cx, cy, x, y) end
---@return zwei.Path
function Path:arc(cx, cy, r, a1, a2) end
---@return zwei.Path
function Path:rect(x, y, w, h, r) end
---@return zwei.Path
function Path:circle(cx, cy, r) end
---@return zwei.Path
function Path:poly(...) end
---@return zwei.Path
function Path:close() end

---@class zwei.gfx
zwei.gfx = {}
---@param c zwei.Color|number
---@param a number? alpha multiplier, or green when `c` is red
function zwei.gfx.color(c, a, ...) end
function zwei.gfx.alpha(a) end
function zwei.gfx.width(w) end
function zwei.gfx.dash(on, off) end
---@param cap "butt"|"round"|"square"
function zwei.gfx.cap(cap) end
---@param join "miter"|"round"|"bevel"
function zwei.gfx.join(join) end
---@param size number|"title"|"headline"|"caption"|"mono"|"digits"|"label"
---@param weight "light"|"regular"|"medium"|"semibold"|"bold"|"heavy"?
---@param design string? "rounded", "mono", "serif" or a font name
function zwei.gfx.font(size, weight, design) end
---@param blur number? omit to turn shadows off
function zwei.gfx.shadow(blur, dx, dy, color) end
---@param palette table<string, zwei.Color>? names usable as colors until the next draw
function zwei.gfx.palette(palette) end
function zwei.gfx.push() end
function zwei.gfx.pop() end
---@param fn fun(...)
function zwei.gfx.with(fn, ...) end
function zwei.gfx.move(x, y) end
function zwei.gfx.rotate(a) end
function zwei.gfx.scale(sx, sy) end
function zwei.gfx.clip(x, y, w, h, r) end
---@param mode "fill"|"line"
function zwei.gfx.rect(mode, x, y, w, h, r) end
---@param mode "fill"|"line"
function zwei.gfx.circle(mode, x, y, r) end
---@param mode "fill"|"line"
function zwei.gfx.ellipse(mode, x, y, rx, ry) end
---@param mode "fill"|"line"
function zwei.gfx.arc(mode, x, y, r, a1, a2) end
---@param mode "fill"|"line"
function zwei.gfx.poly(mode, ...) end
function zwei.gfx.line(...) end
function zwei.gfx.curve(x1, y1, cx1, cy1, cx2, cy2, x2, y2) end
---@return zwei.Path
function zwei.gfx.path() end
---@param mode "fill"|"line"
---@param p zwei.Path
function zwei.gfx.draw(mode, p, x, y, s) end
---@param opts {w: number?, align: "left"|"center"|"right"?, valign: "top"|"middle"?, lines: integer?}?
function zwei.gfx.text(s, x, y, opts) end
---@return number w, number h
function zwei.gfx.measure(s, w, font) end
---@param opts {weight: string?}?
function zwei.gfx.symbol(name, x, y, size, opts) end
function zwei.gfx.image(src, x, y, w, h, opts) end
---@param opts {style: "regular"|"clear"?, tint: zwei.Color?}?
function zwei.gfx.glass(x, y, w, h, r, opts) end
---@return zwei.Color
function zwei.gfx.linear(from, to, angle) end
---@return zwei.Color
function zwei.gfx.radial(from, to, x, y) end
---@return number w, number h
function zwei.gfx.size() end
---@return number x, number y
function zwei.gfx.mouse() end
---@return boolean
function zwei.gfx.over(x, y, w, h) end
---@return fun(): integer?, integer, integer, number, number, number, number
function zwei.gfx.grid(x, y, w, h, cols, rows, gap) end
---@return number scale, number x, number y
function zwei.gfx.fit(w, h, bw, bh) end
---@param opts {width: number?, color: zwei.Color?, track: zwei.Color?}?
function zwei.gfx.ring(x, y, r, frac, opts) end
function zwei.gfx.redraw() end

---Use key to preserve control identity when reordering siblings. Controls with bind infer a key.
---Nodes accept w, h, grow, hidden, opacity, tip, label, enabled and disabled (boolean or reason).
---@class zwei.ui
zwei.ui = {}
---@return table
function zwei.ui.col(spec) end
---@param spec { [integer]: table|string|false, wrap: boolean?, gap: number?, pad: number|number[]?, equal: boolean?, align: string? }
function zwei.ui.row(spec) end
function zwei.ui.card(spec) end
function zwei.ui.glass(spec) end
function zwei.ui.scroll(spec) end
---A text editor with an answer column, as in the Calculator pad. `on(text)` runs on every edit.
---@param spec {value: string, answers: zwei.CalcLine[]?, spans: zwei.Span[]?, on: fun(text: string)?, focus: boolean?, grow: boolean?}
---@return table
function zwei.ui.pad(spec) end
function zwei.ui.section(spec) end
---@param spec string|{[1]: string, style: "title"|"headline"|"body"|"caption"|"label"|"mono"|"digits"?, size: number?, weight: string?, design: string?, color: zwei.Color?, selectable: boolean?, lines: integer?, align: string?}
---@return table
function zwei.ui.text(spec) end
function zwei.ui.icon(spec) end
function zwei.ui.spacer(spec) end
---@param spec table?
function zwei.ui.divider(spec) end
---@param spec {[1]: string, icon: zwei.Icon?, style: "push"|"glass"|"primary"|"plain"?, on: fun(self)?, menu: zwei.Action[]?, key: string?, label: string?, enabled: boolean?, disabled: boolean|string?}
function zwei.ui.button(spec) end
---@param spec {[1]: string?, value: boolean?, bind: string|table?, on: fun(v: boolean)?}
function zwei.ui.toggle(spec) end
---@param spec {[1]: string?, value: number?, bind: string|table?, min: number?, max: number?, step: number?, format: fun(v:number):string?, on: fun(v: number)?, enabled: boolean?}
function zwei.ui.slider(spec) end
---@param spec {[1]: string?, value: number?, bind: string|table?, min: number?, max: number?, step: number?, unit: string?, integer: boolean?, on: fun(v: number)?}
function zwei.ui.stepper(spec) end
---@param spec {[1]: string?, value: number?, bind: string|table?, min: number?, max: number?, step: number?, on: fun(secs: number)?}
function zwei.ui.duration(spec) end
function zwei.ui.picker(spec) end
function zwei.ui.segmented(spec) end
---By default on runs when editing ends. Set submit_on_return to submit only on Return.
---@param spec string|{key: string?, label: string?, focus: boolean?, placeholder: string?, value: string?, bind: string|table?, mono: boolean?, enabled: boolean?, submit_on_return: boolean?, change: fun(value:string)?, on: fun(value:string)?}
function zwei.ui.field(spec) end
---@param spec {key: string?, label: string?, focus: boolean?, value: string?, bind: string|table?, editable: boolean?, enabled: boolean?, on: fun(value:string)?}
function zwei.ui.editor(spec) end
function zwei.ui.progress(spec) end
function zwei.ui.hotkey(spec) end
function zwei.ui.color(spec) end
---@param key string any option key; renders the same native control as Settings
---@param extra table? fields merged into the control spec
---@return table
function zwei.ui.option(key, extra) end
---@param spec {draw: fun(w: number, h: number), w: number?, h: number?, animate: boolean?, focus: boolean?, menu: zwei.Action[]?, mousepressed: fun(x, y, button, e)?, dragmoved: fun(x, y, button, e):boolean?, dropped: fun(payload, x, y):boolean?}
function zwei.ui.canvas(spec) end
---@param spec {[1]: number, size: number?, label: string?, color: zwei.Color?}
function zwei.ui.ring(spec) end

---@class zwei.Game
---@field id string
---@field title string
---@field icon zwei.Icon?
---@field board {cols: integer, rows: integer, cell: number?, gap: number?, pad: number?}
---@field levels table<string, {depth: integer, noise: number?, budget: number?}>?
---@field looks table<string, table<string, zwei.Color>>?
---@field fall boolean? pieces drop in with a bounce
---@field resume boolean? resume unfinished games within this session when enabled in Settings
---@field actions fun(s: table, moves: string[]): zwei.Action[]? extra game menu actions
---@field start fun(): table
---@field moves fun(s: table): any[]
---@field play fun(s: table, move: any): table
---@field winner fun(s: table): integer?, integer[]? 1, -1, 0 for a draw, nil while playing
---@field score fun(s: table): number? heuristic for the side to move
---@field piece fun(mark: any, x: number, y: number, size: number, t: number, look: table)
---@field pick fun(s: table, cell: integer, selected: integer?): any
---@field targets fun(s: table, cell: integer): integer[]?
---@field tile fun(cell: integer, x: number, y: number, w: number, h: number, look: table)?
---@field at fun(s: table, cell: integer): any
---@field side fun(mark: integer): string?
---@field status fun(s: table): string? note after the turn line, such as "Check"
---@field reason fun(s: table): string? why the game ended, such as "Stalemate"
---@field notation fun(s: table, move: any): string? move text for the history panel
---@field cells fun(move: any, s: table): integer[]? cells a move touches, for hints
---@field alert fun(s: table): integer? cell to mark, such as a king in check
---@field choice fun(s: table, move: any, x: number, y: number, size: number, look: table)? draws one option when `pick` returns `{choose = moves}`
---@field choose_keys table<string, integer>? letter keys for those options
---@field landing fun(s: table, col: integer): integer? row a dropped piece lands on (with `fall`)
---@field work (fun(a: {state: table, depth: integer?, budget: number?, noise: number?}): any)|boolean? worker search instead of the generic one; runs in a worker, so keep it pure
---@field flip boolean? turn the board when you play the second side
---@field panel number? width of a move history panel
---@field firsts string[]? choices for who moves first: you, computer, alternate
---@field first string? title of that setting

---@class zwei.game
zwei.game = {}
---@param spec zwei.Game
---@return zwei.Game
function zwei.game.new(spec) end
---@return table
function zwei.game.board(spec) end
---@async
function zwei.game.search(opts, cb) end
---@param g zwei.Game
---@param opts {opponent: "computer"|"friend"}? choose an opponent for this game without changing the default
function zwei.game.play(g, opts) end
