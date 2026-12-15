---@meta

---@class zwei.BarMenuItem: zwei.Action
---@field detail string? secondary text
---@field badge string?
---@field toggle string? option key; shows a checkmark and flips the option when chosen
---@field slider number|string|fun(): number? inline slider value, or an option key it reads and writes
---@field min number?
---@field max number?
---@field step number?
---@field on fun(value: number, item: zwei.BarItem)? slider moved
---@field view zwei.View|fun(item: zwei.BarItem): table? inline `ui` tree or gfx view
---@field w number? inline view width
---@field needs zwei.Needs?

---@alias zwei.BarMenu (zwei.BarMenuItem|string)[] `"-"` is a separator, any other string a header

---@class zwei.BarState
---@field title string? text beside the icon (monospaced digits)
---@field icon zwei.Icon? SF Symbol (`symbol:name`) or any icon
---@field tooltip string?
---@field hidden boolean? overrides `show`
---@field active boolean? for `show` options set to `"active"`
---@field every number|false? re-evaluate every n seconds (wall-clock aligned, coalesced); nil stops
---@field animate boolean|number? keep drawing frames (at `fps`, or this many per second)
---@field frames integer? the animation loops over this many frames; each frame is drawn once and cached
---@field color boolean? draw in colour instead of as a template image
---@field w number? drawn width in points (0 hides the drawing)
---@field mono boolean? monospaced digits (default true)
---@field [string] any anything else is handed to `draw` as `item.s`; changes there redraw

---@class zwei.BarSpec: zwei.BarState
---@field id string? defaults to the package name
---@field name string? label in Settings › Menu Bar
---@field order number? lower sits further left on first launch (Cmd-drag to rearrange)
---@field default boolean? shown by default (true)
---@field show string|fun(item: zwei.BarItem): boolean? option key (bool, or "always"/"active"/"never") or predicate
---@field state fun(item: zwei.BarItem): zwei.BarState? re-run when options of the package, `on` events or `every` fire
---@field on string|string[]? events that re-run `state`
---@field opts string[]? extra option keys that re-run `state`
---@field every number|fun(item: zwei.BarItem): number?
---@field draw fun(w: number, h: number, item: zwei.BarItem): boolean? draw the icon with `zwei.gfx`; return true for another frame
---@field fps number? frame rate while animating (default 30)
---@field menu zwei.BarMenu|fun(item: zwei.BarItem): zwei.BarMenu?
---@field panel zwei.View|fun(item: zwei.BarItem): (zwei.View|table)? popover; a `ui` tree or gfx view
---@field click "menu"|"panel"|fun(item: zwei.BarItem, e: table): ("menu"|"panel")? left click (default: panel, else menu)
---@field right "menu"|"panel"|fun(item: zwei.BarItem, e: table): ("menu"|"panel")? right or control click (default: menu)
---@field scroll fun(dy: number, item: zwei.BarItem)?

---@class zwei.BarItem
---@field id string
---@field s table last `state` result
---@field t number seconds, monotonic, while drawing
---@field frame integer? frame index for looping animations
---@field pulse number? 0…1 progress of `item:animate()`
local BarItem = {}
---@param t zwei.BarState
---@return zwei.BarItem
function BarItem:set(t) end
---Re-run `state` (coalesced).
function BarItem:update() end
function BarItem:redraw() end
---Animate for `secs`; `draw` reads `item.pulse`.
function BarItem:animate(secs) end
function BarItem:open() end
function BarItem:close() end
function BarItem:remove() end

---@class zwei.bar
zwei.bar = {}
---@param spec zwei.BarSpec
---@return zwei.BarItem
function zwei.bar.add(spec) end
---@return zwei.BarItem?
function zwei.bar.get(id) end
---Redraw an item; nothing when it isn't there.
function zwei.bar.update(id) end
---@return {id: string, name: string, pkg: string?, shown: boolean, every: number?}[]
function zwei.bar.list() end
---Publish a transient status item (e.g. from a workflow); `nil` removes it.
---@param t {title: string?, icon: zwei.Icon?, tooltip: string?, progress: number?, menu: zwei.BarMenu?, run: fun()?, ttl: number?}?
---@return zwei.BarItem?
function zwei.bar.status(id, t) end
---@return {cpu: number?, mem: number?, used: number?, total: number?, rx: number?, tx: number?}
function zwei.bar.stats() end
---@return {percent: integer, charging: boolean, charged: boolean, plugged: boolean, empty: integer?, full: integer?, health: number?, cycles: integer?, temp: number?, condition: string?}?
function zwei.bar.battery() end
---@return {on: boolean?, mode: string?, name: string?, symbol: string?, error: string?}
function zwei.bar.focus() end
---@param ids string[] IANA zone names
---@return {id: string, city: string, time: string, abbr: string, offset: number, day: integer, hour: integer}[]
function zwei.bar.zones(ids) end
