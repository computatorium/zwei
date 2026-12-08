---@meta

---@alias zwei.Icon string `symbol:name` · `app:/path.app` · `file:/path` · `bundle:id` · `type:ext` · `color:#hex` · `emoji:😀` · `zwei:`
---@alias zwei.Chord string e.g. `"cmd+shift+k"`, `"alt+space"`
---@alias zwei.Needs string|string[]|{any: string[]} `app:` `cli:` `perm:` `hw:` `os:` `host` `pkg:` `opt:` `shortcut:` `kit:`
---@alias zwei.LauncherActions (zwei.Action|false)[]|fun(): (zwei.Action|false)[] A false entry is a separator; functions are evaluated once per table.
---@alias zwei.Results (zwei.Item|string)[]
---@alias zwei.PreviewValue zwei.Preview|string
---@alias zwei.ItemPreview zwei.PreviewValue|fun(item: zwei.Item): zwei.PreviewValue?

---@class zwei.QueryContext
---@field query string
---@field source string
---@field set fun(items: zwei.Results) publish results for this query

---@class zwei.Action
---@field [1] string? name
---@field name string?
---@field title string?
---@field icon zwei.Icon?
---@field key zwei.Chord?
---@field run (async fun(item: zwei.Item): boolean?)?
---@field items zwei.LauncherActions? nested submenu
---@field checked boolean?
---@field disabled string|boolean? reason shown when unavailable
---@field keep_open boolean?
---@field header string? section header row

---@class zwei.Item
---@field drill (async fun(item: zwei.Item))? open a nested view on Right Arrow
---@field drill_title string? action menu label (defaults to Options…)
---@field title string
---@field subtitle string?
---@field icon zwei.Icon?
---@field badge string?
---@field section string?
---@field keywords string|string[]?
---@field alias string|string[]? exact-match shortcuts
---@field id string?
---@field score number? rank boost
---@field disabled string|boolean? reason the item cannot run here
---@field fix fun()? runs when a disabled item is chosen
---@field action string? label of the primary action
---@field run (async fun(item: zwei.Item): boolean?)? return false before yielding to keep the launcher open
---@field actions zwei.LauncherActions?
---@field preview zwei.ItemPreview?
---@field file string? path; makes the row draggable and previewable
---@field url string?
---@field text string?
---@field image string?
---@field drag zwei.Payload? override the item payload
---@field keep_open boolean?
---@field mark "running"|"on"?

---@class zwei.Source
---@field drill (async fun(item: zwei.Item))? open a nested view on Right Arrow
---@field drill_title string? action menu label (defaults to Options…)
---@field name string
---@field title string?
---@field icon zwei.Icon?
---@field prefix string? only queried when the text starts with this
---@field root boolean? appears in the main search (default true)
---@field items (zwei.Results|async fun(): zwei.Results)? static items, fuzzy matched natively
---@field query (async fun(text: string, ctx: zwei.QueryContext): zwei.Results?)? per keystroke
---@field ttl number? seconds before `items` reloads
---@field debounce number? seconds to wait before calling `query`
---@field min_query integer?
---@field weight number?
---@field fallback boolean? shown as "Use “text” with…"
---@field empty zwei.Empty? placeholder when a view on this source has no items
---@field frecency boolean?
---@field action string? default primary action label
---@field actions zwei.LauncherActions? shared by every item
---@field run (async fun(item: zwei.Item): boolean?)? default primary action
---@field preview zwei.ItemPreview?

---@class zwei.Command
---@field drill (async fun(item: zwei.Item))? open a nested view on Right Arrow
---@field drill_title string? action menu label (defaults to Options…)
---@field [1] string? title
---@field title string?
---@field id string? slug override
---@field icon zwei.Icon?
---@field subtitle string?
---@field keywords (string|string[])?
---@field alias string|string[]?
---@field needs zwei.Needs?
---@field when (fun(): boolean)? shown only while this returns true
---@field state (fun(): string?)? live subtitle
---@field run (async fun(item: zwei.Item, args: table?): boolean?)?
---@field view (zwei.View|fun(): zwei.View)? push this view instead of running
---@field action string?
---@field actions zwei.LauncherActions?
---@field preview zwei.ItemPreview?
---@field score number?
---@field keep_open boolean?

---@class zwei.OptionChoice
---@field value string Stable ID stored in configuration
---@field title string Display label in Settings

---@alias zwei.OptionChoices (string|zwei.OptionChoice)[]
---@alias zwei.OptionType "bool"|"int"|"number"|"duration"|"string"|"text"|"enum"|"multiselect"|"color"|"hotkey"|"list"|"map"|"app"|"sound"|"font"|"path"|"credential"
---@alias zwei.OptionProvider "apps"|"app_names"|"packages"|"sources"
---@alias zwei.OptionOrigin "default"|"theme"|"settings"|"code"

---@class zwei.OptionSpec
---@field [1] string? key, relative to the package
---@field [2] any default
---@field key string? fully qualified key, overrides the relative key
---@field default any named default, overrides the positional value
---@field type zwei.OptionType?
---@field title string?
---@field choices (zwei.OptionChoices|fun(): zwei.OptionChoices)? Allowed IDs for enum and multiselect
---@field provider (zwei.OptionProvider|string)? Suggestions for a list, or the command that saves a credential
---@field min number?
---@field max number?
---@field step number?
---@field unit string?
---@field group string? heading in Settings
---@field order integer?
---@field page string? Settings page ID
---@field tab string?
---@field subgroup string?

---@class zwei.OptionInfo
---@field key string
---@field type zwei.OptionType
---@field title string
---@field default any
---@field value any
---@field origin zwei.OptionOrigin
---@field choices string[]
---@field choice_titles table<string, string>
---@field provider string
---@field editable boolean
---@field min number?
---@field max number?
---@field step number?
---@field unit string
---@field page string
---@field tab string
---@field group string
---@field subgroup string
---@field order integer

---@class zwei.PayloadAction
---@field [1] string? title
---@field title string?
---@field icon zwei.Icon?
---@field subtitle string?
---@field accepts ("files"|"text"|"url"|"image")[]
---@field needs zwei.Needs?
---@field when (fun(payload: zwei.Payload): boolean)?
---@field run async fun(payload: zwei.Payload): boolean?

---@class zwei.Package
---@field name string
---@field title string?
---@field icon zwei.Icon?
---@field summary string?
---@field group string? family in Settings › Packages: Search, System, Time & Tasks, App Integrations or Develop & Automate
---@field version string?
---@field author string?
---@field homepage string?
---@field weight number?
---@field order integer?
---@field needs zwei.Needs?
---@field options zwei.OptionSpec[]?
---@field commands zwei.Command[]?
---@field sources zwei.Source[]?
---@field hotkeys {[1]: string, [2]: zwei.Chord?, title: string?, run: fun()}[]?
---@field actions zwei.PayloadAction[]?
---@field menus zwei.MenuSpec[]?
---@field bar zwei.BarSpec|zwei.BarSpec[]? menu bar items; see `zwei.bar`
---@field events table<string, fun(...)>?
---@field apps table<string, table>? adapters active when the bundle id is installed
---@field setup (async fun(pkg: table))?
---@field teardown fun(pkg: table)?

---@class zwei.Payload
---@field files string[]?
---@field file string? singular path accepted by zwei.drag.open
---@field text string?
---@field url string?
---@field image string?
---@field title string?

---@class zwei.Empty
---@field icon string? SF Symbol name
---@field title string?
---@field subtitle string?
---@field action {[1]: string?, title: string?, run: async fun()}?

---@class zwei.View
---@field drill (async fun(item: zwei.Item))? open a nested view on Right Arrow in a list view
---@field drill_title string? action menu label (defaults to Options…)
---@field limit integer? maximum launcher results in this view
---@field title string?
---@field icon zwei.Icon?
---@field placeholder string?
---@field text string? initial query
---@field source string? registered source for a list view
---@field sources string[]? registered sources for a list view
---@field empty zwei.Empty? shown natively when the list has no items
---@field items (zwei.Results|async fun(): zwei.Results)? list view
---@field query (async fun(text: string, ctx: zwei.QueryContext): zwei.Results?)? list view
---@field pick (async fun(item: zwei.Item): boolean?)? list view fallback primary action
---@field action string? list view default primary action label
---@field actions zwei.LauncherActions? shared actions for locally produced items
---@field run (async fun(item: zwei.Item): boolean?)? list view default primary action
---@field preview zwei.ItemPreview?
---@field size ({[1]: number, [2]: number?}|{w: number, h: number?}|fun(self): table)? mini-app size
---@field search boolean? keep the search field in a mini-app
---@field live boolean? redraw every frame
---@field escape boolean? handle Escape yourself
---@field load (async fun(self, args: any))? receives the second argument to zwei.push in a mini-app
---@field update fun(self, dt: number)?
---@field draw fun(self, w: number, h: number)?
---@field ui (fun(self): table)? component tree
---@field menu (fun(self): zwei.Action[])? right-click menu
---@field keypressed (fun(self, key: zwei.Chord, e: table): boolean?)?
---@field mousepressed fun(self, x: number, y: number, button: integer, e: table)?
---@field mousereleased fun(self, x: number, y: number, button: integer, e: table)?
---@field mousemoved fun(self, x: number, y: number, button: integer, e: table)?
---@field wheelmoved fun(self, dx: number, dy: number, e: table)?
---@field drop fun(self, payload: zwei.Payload, x: number, y: number)?
---@field close fun(self)?
---@field redraw (fun(self))? provided on mini-app instances

---@class zwei.Task
---@field cancel fun(self)
---@field done fun(self): boolean
---@field join async fun(self): ... yields while pending; returns nil and an error on failure

---@class zwei.Cancel
---@field cancel fun() cancel a callback-style operation

---@alias zwei.TaskInput zwei.Task|async fun(): any

---@class zwei
zwei = {}
---@type string
zwei.version = ""
---@type boolean
zwei.headless = false
---@type {config: string, data: string, plugins: string, state: string, types: string, store: string, init: string, log: string, socket: string}
zwei.paths = {}

---@param spec zwei.Command
---@return zwei.Item
function zwei.command(spec) end
---@param spec zwei.Source
---@return zwei.Source
function zwei.source(spec) end
---@param spec zwei.Package
function zwei.package(spec) end
---@generic V : zwei.View
---@param view V
---@param args? any value passed to a mini-app's load callback
---@return V instance for a mini-app, original spec for a list view
function zwei.push(view, args) end
---@param n integer?
function zwei.pop(n) end
---@param query string?
function zwei.show(query) end
function zwei.hide() end
---@return boolean
function zwei.visible() end
function zwei.toggle() end
function zwei.reload() end
---@param name string? source name; all when nil
function zwei.refresh(name) end
---@param text string? replace the search text
---@return string
function zwei.query(text) end
---@async
---@param items (zwei.Item|string)[]
---@param opts {title: string?, placeholder: string?, icon: zwei.Icon?, preview: any, multi: boolean?, prompt: string?}?
---@return zwei.Item|zwei.Item[]|nil chosen item, or the chosen items with `multi`
function zwei.pick(items, opts) end
---Ask for several values at once; nil when cancelled
---@async
---@param fields (string|{[1]: string, [2]: any?, type: "text"|"number"|"bool"?, choices: string[]?, key: string?, hint: string?})[]
---@param opts {title: string?, prompt: string?, ok: string?, icon: zwei.Icon?}?
---@return table<string, any>?
function zwei.form(fields, opts) end
---@async
---@param prompt string
---Set verbatim to keep leading and trailing spaces.
---@param opts {default: string?, placeholder: string?, secret: boolean?, verbatim: boolean?, title: string?, ok: string?, icon: zwei.Icon?}?
---@return string?
function zwei.ask(prompt, opts) end
---`default = "cancel"` lists Cancel first, so Return declines.
---@async
---@param text string
---@param opts {ok: string?, danger: boolean?, default: "cancel"?}?
---@return boolean
function zwei.confirm(text, opts) end
---@param text string
---@param opts {icon: zwei.Icon?, kind: "ok"|"warn"|"error"?, secs: number?}?
function zwei.toast(text, opts) end
---@param text string
function zwei.largetype(text) end
---@param target string path, URL, app name or bundle id
---@param opts {with: string?, reveal: boolean?, background: boolean?}?
function zwei.open(target, opts) end
---@param path string
---@param line integer?
function zwei.edit(path, line) end
---@param path string
function zwei.quicklook(path) end
---@async
---@return zwei.Payload?
function zwei.selection() end
---@param fn async fun(...)
---@return zwei.Task
function zwei.go(fn, ...) end
---@async
---@param secs number
function zwei.wait(secs) end
---@async
---@param fn fun(...) receives the completion callback as its last argument
---@return ...
function zwei.await(fn, ...) end
---@async
---@param list zwei.TaskInput[]
---@return table<integer, any> results, table<integer, any>? errors
function zwei.all(list) end
---@async
---@param list zwei.TaskInput[] non-empty list
---@return any result, integer index 1-based winner; other tasks are cancelled
function zwei.race(list) end
---@async
---@param secs number
---@param fn async fun(...): ...
---@return ... result returns nil, "timeout" when the deadline elapses
function zwei.timeout(secs, fn, ...) end
---@async
---@overload fun(module: string, cb: fun(value: any, err: string?)): zwei.Cancel
---@overload fun(module: string, args: any, cb: fun(value: any, err: string?)): zwei.Cancel
---@param module string pure Lua module returning `function(args) … end`
---@param args? any
---@return any value, string? err
function zwei.worker(module, args) end

---@param event string `app.launch` `app.quit` `app.focus` `sys.wake` `sys.sleep` `sys.lock` `sys.unlock` `sys.dark` `clip.change` `screen.change` `space.change` `zwei.show` `zwei.hide` `zwei.ready` `opt.change` …
---@param fn fun(...)
---@return fun() off
function zwei.on(event, fn) end
---@param event string
function zwei.emit(event, ...) end

---Checks `needs` such as `"cli:git"`, `"app:com.apple.Music"`, `"perm:accessibility"`, `{ any = {…} }`.
---@class zwei.has
---@overload fun(req: zwei.Needs): boolean, string?, table?
zwei.has = {}
---@param req zwei.Needs
---@return boolean ok, string? reason, table? fix `{ title, fn }`
function zwei.has.all(req) end
---Why `x` is unavailable: its first unmet `needs`, else its own `disabled`; nil when available.
---@param x {needs: zwei.Needs?, disabled: (string|boolean)?}
---@return string? reason, table? fix
function zwei.has.why(x) end
---Add a requirement kind: `fn(value)` returns ok, reason, fix.
---@param kind string
---@param fn fun(value: string): boolean, string?, table?
function zwei.has.define(kind, fn) end
---Forget cached results, for one kind or all.
---@param kind string?
function zwei.has.reset(kind) end
---@param v any
---@param depth integer?
---@return string
function zwei.inspect(v, depth) end
---@overload fun(...)
zwei.log = { debug = function(...) end, warn = function(...) end, error = function(...) end }

---@class zwei.option
---@overload fun(spec: zwei.OptionSpec): string
zwei.option = {}
---@param key string
---@param value any
---@param opts {save: boolean?}?
function zwei.option.set(key, value, opts) end
---@param key string
function zwei.option.reset(key) end
---@param key string
---@return any
function zwei.option.get(key) end
---@param key string
---@return zwei.OptionOrigin
function zwei.option.origin(key) end
---@return {pages: {id: string, title: string, icon: zwei.Icon, group: string, options: zwei.OptionInfo[]}[]}
function zwei.option.schema() end
---@param key string key or prefix
---@param fn async fun(value: any, key: string)
---@return fun() off
function zwei.option.watch(key, fn) end

---Define a theme: full setting names as keys, plus an optional `title` shown in Settings.
---@param name string
---@param values table<string, any>
function zwei.theme(name, values) end

---@class zwei.settings
---@overload fun(tree: table)
zwei.settings = {}
---@param page string?
function zwei.settings.open(page) end

---@class zwei.timer
zwei.timer = {}
---@return {stop: fun(self), reset: fun(self, secs: number?)}
function zwei.timer.after(secs, fn) end
---@return {stop: fun(self), reset: fun(self, secs: number?)}
function zwei.timer.every(secs, fn) end
---@return fun(...)
function zwei.timer.debounce(secs, fn) end
---@return fun(...)
function zwei.timer.throttle(secs, fn) end

---@alias zwei.ProcessCommand string|string[] shell command or argv
---@class zwei.ProcessOptions
---@field cwd string?
---@field env table<string, string>?
---@field stdin string?
---@field timeout number? seconds

---@class zwei.ProcessResult
---@field ok boolean
---@field code integer
---@field stdout string
---@field stderr string

---@class zwei.proc
zwei.proc = {}
---@async
---@overload fun(cmd: zwei.ProcessCommand, cb: fun(result: zwei.ProcessResult)): zwei.Cancel
---@overload fun(cmd: zwei.ProcessCommand, opts: zwei.ProcessOptions?, cb: fun(result: zwei.ProcessResult)): zwei.Cancel
---@param cmd zwei.ProcessCommand
---@param opts zwei.ProcessOptions?
---@return zwei.ProcessResult
function zwei.proc.run(cmd, opts) end
---@overload fun(cmd: zwei.ProcessCommand, cb: fun(stdout: string?, err: string?)): zwei.Cancel
---@overload fun(cmd: zwei.ProcessCommand, opts: zwei.ProcessOptions?, cb: fun(stdout: string?, err: string?)): zwei.Cancel
---@param cmd zwei.ProcessCommand
---@param opts zwei.ProcessOptions?
---@return string? stdout, string? err
function zwei.proc.sh(cmd, opts) end
---Alias for `zwei.proc.sh`.
---@overload fun(cmd: zwei.ProcessCommand, cb: fun(stdout: string?, err: string?)): zwei.Cancel
---@overload fun(cmd: zwei.ProcessCommand, opts: zwei.ProcessOptions?, cb: fun(stdout: string?, err: string?)): zwei.Cancel
---@param cmd zwei.ProcessCommand
---@param opts zwei.ProcessOptions?
---@return string? stdout, string? err
function zwei.sh(cmd, opts) end
---`detach` drops the pipes and keeps the command running through reloads and after Zwei quits; `kill` doesn't reach it.
---@param opts {cwd: string?, env: table?, on_out: fun(line: string)?, on_err: fun(line: string)?, on_exit: fun(code: integer)?, detach: boolean?}?
---@return {pid: integer, write: fun(self, s: string), kill: fun(self, sig: integer?)}
function zwei.proc.spawn(cmd, opts) end
---@return string?
function zwei.proc.which(name) end
---The search path for commands: the login shell's PATH (cached; re-read at launch when over an hour old) plus common tool dirs
---@return string
function zwei.proc.path() end
---@return {pid: integer, name: string, cpu: number, mem: integer}[]
function zwei.proc.list() end

---@class zwei.fs
zwei.fs = {}
---@return string? data, string? err
function zwei.fs.read(path) end
---@return boolean? ok, string? err
function zwei.fs.write(path, data, opts) end
---@return boolean
function zwei.fs.exists(path) end
---@return {size: integer, dir: boolean, link: boolean, mtime: integer}?
function zwei.fs.stat(path) end
---A path in the temp folder: `name`, or a fresh unique name.
---@param name string?
---@return string
function zwei.fs.tmp(name) end
---The type identifier for the path's extension, e.g. "com.adobe.pdf"; "public.data" when unknown (app only).
---@return string?
function zwei.fs.kind(path) end
---@return {name: string, path: string, dir: boolean}[] entries, string? err
function zwei.fs.list(path, opts) end
---@return string[]
function zwei.fs.glob(pattern) end
function zwei.fs.mkdir(path) end
function zwei.fs.rm(path) end
function zwei.fs.move(a, b) end
function zwei.fs.copy(a, b) end
function zwei.fs.trash(path) end
---@return {stop: fun(self)}
function zwei.fs.watch(path, fn, opts) end
---@async
---@return string[] paths, string? err
function zwei.fs.search(spec, cb) end
---Ask for a file or folder in the open panel; nil when cancelled
---@async
---@param opts {folder: boolean?, multiple: boolean?, prompt: string?, types: string[]?, at: string?}?
---@return string|string[]|nil
function zwei.fs.choose(opts) end

---@class zwei.path
---@field home string
zwei.path = {}
function zwei.path.join(...) end
function zwei.path.dir(p) end
function zwei.path.base(p) end
function zwei.path.stem(p) end
function zwei.path.ext(p) end
---@param p string
---@return string
function zwei.path.expand(p) end
function zwei.path.short(p) end

---@class zwei.json
zwei.json = {}
---@return string
function zwei.json.encode(v, pretty) end
---@return any value, string? err
function zwei.json.decode(s) end

---@class zwei.http
zwei.http = {}
---@async
---@return {ok: boolean, status: integer, headers: table, body: string, json: fun(self): any}?, string? err
function zwei.http.get(url, opts, cb) end
---@async
function zwei.http.post(url, body, opts, cb) end
---@async
function zwei.http.request(req, cb) end
---@async
function zwei.http.download(url, path, cb) end

---@class zwei.url
zwei.url = {}
function zwei.url.encode(s) end
function zwei.url.decode(s) end
function zwei.url.build(base, query) end
---True for `scheme://…` and bare domains such as `example.com/a`; file names like `setup.py` are not URLs.
---@return boolean
function zwei.url.is(s) end
---`s` as a full URL: bare domains get `https://`, other schemes pass through; nil when not a URL.
---@param loose boolean? also domains that look like file names, such as `docs.rs`
---@return string?
function zwei.url.full(s, loose) end
---@return {scheme: string, host: string, path: string, query: table<string, string>}? host and path percent-decoded
function zwei.url.parse(s) end
---Zwei asks the user before each `zwei://route` link reaches `fn`. `run` and `help` are reserved.
---@param route string handles `zwei://route?…`, the host part case-insensitive
---@param fn fun(query: table<string, string>, url: table)
---@return fun() unregister this handler
function zwei.url.handle(route, fn) end

---@class zwei.store
---@overload fun(ns: string?): table persistent table, saved automatically
zwei.store = {}
function zwei.store.save(t) end
function zwei.store.flush() end
---@async
function zwei.store.cache(key, ttl, fn) end
---@return string?
function zwei.store.secret(key, value) end

---@class zwei.str
zwei.str = {}
function zwei.str.split(s, sep, plain) end
function zwei.str.lines(s) end
function zwei.str.trim(s) end
function zwei.str.starts(s, p) end
function zwei.str.ends(s, p) end
function zwei.str.slug(s) end
function zwei.str.title(s) end
function zwei.str.fmt(template, vars) end
function zwei.str.truncate(s, n) end
---@param style "upper"|"lower"|"title"|"sentence"|"slug"|"snake"|"kebab"|"camel"|"pascal"
---@return string
function zwei.str.case(s, style) end
---@return string
function zwei.str.b64(s) end
---@return string
function zwei.str.unb64(s) end
---@return string
function zwei.str.html(s) end
---@return string
function zwei.str.unhtml(s) end
---@return string `s` as one single-quoted shell word
function zwei.str.shell(s) end
---@return string `s` as an AppleScript string literal
function zwei.str.applescript(s) end
---@return string
function zwei.str.hex(s) end
---@return string
function zwei.str.unhex(s) end
---Hex digest via md5/shasum
---@param algo "md5"|"sha1"|"sha256"|"sha512"?
---@return string
function zwei.str.hash(s, algo) end
---Every match of a common kind, or of a Lua pattern
---@param kind "urls"|"emails"|"numbers"|"hashtags"|"mentions"|"words"|string
---@return any[]
function zwei.str.extract(s, kind) end
---@param opts {header: boolean?, sep: string?}?
---@return table[] rows, keyed by the header row when `header`
function zwei.str.csv(s, opts) end
---@param rows table[]
---@param opts {sep: string?}?
---@return string
function zwei.str.tocsv(rows, opts) end
---@return integer? score, integer[]? positions
function zwei.str.fuzzy(pattern, text) end
---@param key string? table field (defaults to title)
---@param limit integer? maximum results, omitted for all matches
---@return any[]
function zwei.str.rank(pattern, list, key, limit) end

---@class zwei.tbl
zwei.tbl = {}
function zwei.tbl.map(t, f) end
function zwei.tbl.filter(t, f) end
function zwei.tbl.find(t, f) end
function zwei.tbl.index(t, v) end
function zwei.tbl.keys(t) end
function zwei.tbl.sort(t, key) end
function zwei.tbl.uniq(t, key) end
function zwei.tbl.merge(a, b) end
function zwei.tbl.copy(t, deep) end
function zwei.tbl.slice(t, a, b) end
function zwei.tbl.sum(t, f) end
---Value at a path: `"a.b.1"`, `"$.a.b[0]"` (zero-based) or `"items.*.name"`
---@return any
function zwei.tbl.get(t, path) end
---Set a dotted path, creating tables on the way
---@return table
function zwei.tbl.set(t, path, value) end
---@return integer[]
function zwei.tbl.range(from, to, step) end
function zwei.tbl.reverse(t) end
---@param deep boolean?
function zwei.tbl.flatten(t, deep) end
function zwei.tbl.shuffle(t) end
---@return any[] values ordered by key
function zwei.tbl.values(t) end
---@param f fun(v: any, i: integer): boolean?
---@return integer
function zwei.tbl.count(t, f) end
---@param key string|fun(v: any): any?
---@return any item, any value
function zwei.tbl.min(t, key) end
---@param key string|fun(v: any): any?
---@return any item, any value
function zwei.tbl.max(t, key) end
---@param key string|fun(v: any): any
---@return table<any, any[]>
function zwei.tbl.group(t, key) end

---@class zwei.time
zwei.time = {}
---@return number monotonic seconds
function zwei.time.now() end
---@return integer seconds since 1970
function zwei.time.unix() end
---@return number? seconds from "1h30m", "25:00", 90
function zwei.time.parse(v) end
---@param style "clock"|"short"|"long"?
function zwei.time.fmt(secs, style) end
function zwei.time.ago(unix) end
---Unix time from a number, "now", ISO 8601, `12/25/2026`, `Dec 25`, `tomorrow 9am`, `friday`, `in 2h`, `3 days ago`, `14:30`
---@param hour integer? time of day for a bare date such as `today` or `2026-12-25` (0)
---@return integer?
function zwei.time.date(v, hour) end
---Format a date: a strftime pattern or "iso"|"date"|"time"|"datetime"|"long"|"short"|"rfc"|"stamp"|"ago"|"unix"
---@return string
function zwei.time.stamp(unix, fmt) end

---@class zwei.CalcResult
---@field value number the number shown, in `unit`
---@field unit string? compact unit: "ft", "km/h", "EUR"
---@field title string display text: "5.90551 feet", "1,024", "25%"
---@field plain string copyable value: "5.90551"
---@field short string value with its compact unit: "5.90551 ft"
---@field subtitle string? the source or a counterpart: "1.8 meters"
---@field kind string "number", "percent", "currency", or a unit kind such as "length" or "speed"

---@class zwei.calc
zwei.calc = {}
---Evaluate calculator text as the launcher does: arithmetic, functions, percentages, units and conversions
---(`1.8 m to ft`, `180 cm in ft and in`, `15% of 80`, `0xff + 1`, `255 in hex`). Currency uses stored rates only.
---@param expr string
---@param opts {places: integer?, group: boolean?, dec: "."|","?, money: boolean?}? override the calc settings
---@return zwei.CalcResult? result
---@return string? reason, such as "Can't convert kilograms to meters"
function zwei.calc.eval(expr, opts) end

---@class zwei.clip
zwei.clip = {}
---@param kind "text"|"html"|"url"|"files"|"image"?
function zwei.clip.get(kind) end
---`transient` and `concealed` tell clipboard managers, Zwei's history included, to skip the copy.
---`clear` empties the clipboard after that many seconds unless something else was copied since.
---@param value string|{text: string?, image: string?, files: string[]?}
---@param opts {transient: boolean?, concealed: boolean?, clear: number?}?
function zwei.clip.set(value, opts) end
---@param opts {transient: boolean?, concealed: boolean?, clear: number?}?
function zwei.clip.paste(value, opts) end
function zwei.clip.files() end
function zwei.clip.image() end
---Pasteboard type identifiers on the clipboard now, such as `public.utf8-plain-text`.
---@return string[]
function zwei.clip.types() end
---Changes whenever anything is copied; compare two readings to see a new copy.
---@return integer
function zwei.clip.count() end

---@class zwei.notify
---@overload fun(n: string|{title: string?, body: string?, subtitle: string?, sound: string?, actions: string[]?, click: fun(action: string?)?}): string
zwei.notify = {}
function zwei.notify.clear(id) end

---@class zwei.App
---@field name string
---@field id string?
---@field path string?
---@field pid integer?
---@field running boolean
local App = {}
function App:quit(force) end
function App:hide() end
function App:show() end
function App:focus() end
function App:reveal() end
---@return {title: string, path: string[], key: string?, enabled: boolean}[]
function App:menu() end
---@param path string[]
function App:click(path) end
---@return zwei.Win[]
function App:windows() end

---@class zwei.app
zwei.app = {}
---@return zwei.App[]
function zwei.app.list(refresh) end
---@return zwei.App[]
function zwei.app.running() end
---@return zwei.App?
function zwei.app.front() end
---@return zwei.App?
function zwei.app.find(name_or_id) end
---@async
---@return zwei.App?, string? err
function zwei.app.open(target, opts, cb) end

---@class zwei.Win
---@field id integer
---@field title string
---@field app string
---@field pid integer
---@field frame {x: number, y: number, w: number, h: number}
local Win = {}
function Win:focus() end
function Win:close() end
function Win:minimize(on) end
function Win:fullscreen(on) end
---@param to "left"|"right"|"top"|"bottom"|"max"|"center"|"top-left"|"top-right"|"bottom-left"|"bottom-right"|"left-third"|"center-third"|"right-third"|"left-two-thirds"|"right-two-thirds"|"next-screen"|"prev-screen"|number[]
function Win:move(to, opts) end

---@class zwei.win
zwei.win = {}
---@return zwei.Win[]
function zwei.win.list(opts) end
---@return zwei.Win?
function zwei.win.front() end

---@class zwei.SwitchItem
---@field kind "app"|"window"|"tab"|"launch"
---@field title string
---@field app string
---@field id string? bundle id
---@field path string
---@field pid integer
---@field wid integer?
---@field badge string? Dock badge
---@field pinned boolean
---@field minimized boolean
---@field hidden boolean
---@field tab integer[]? browser window index or native window ID, followed by the tab index

---@class zwei.SwitchState
---@field active boolean
---@field visible boolean
---@field enabled boolean
---@field tap boolean event tap installed
---@field index integer
---@field count integer
---@field query string
---@field mode string
---@field layout string
---@field selected zwei.SwitchItem?
---@field accessibility boolean
---@field screen boolean Screen Recording granted

---@class zwei.switcher
zwei.win.switcher = {}
---Opens the switcher; it stays open until Esc, Return or a click.
---@param opts? {mode: "apps"|"windows"|"grouped"?, layout: "grid"|"list"|"previews"?, search: boolean?, query: string?, back: boolean?}
---@return boolean
function zwei.win.switcher.show(opts) end
function zwei.win.switcher.hide() end
---@return zwei.SwitchState
function zwei.win.switcher.state() end
---Items in switcher order (most recent first); the open switcher's items when visible.
---@param opts? {mode: "apps"|"windows"|"grouped"?, fresh: boolean?}
---@return zwei.SwitchItem[]
function zwei.win.switcher.items(opts) end
---Running apps, most recently used first.
---@return zwei.App[]
function zwei.win.switcher.mru() end
---@return integer? index
function zwei.win.switcher.step(n) end
---@param i integer 1-based
function zwei.win.switcher.select(i) end
---Sends a key to the open switcher, e.g. "tab", "shift+tab", "`", "q", "/".
---@param chord string
function zwei.win.switcher.key(chord) end
---@param text string
function zwei.win.switcher.query(text) end
---Activates the selected item, or item `i`.
---@param i? integer
function zwei.win.switcher.activate(i) end
---@return boolean
function zwei.win.switcher.enabled() end
---Turns Command-Tab replacement on or off (flips it when `on` is nil).
---@param on? boolean
---@return boolean
function zwei.win.switcher.toggle(on) end
function zwei.win.switcher.reload() end
---Saves a PNG of the open switcher (needs Screen Recording).
---@param path string
---@return boolean
function zwei.win.switcher.snapshot(path) end

---@class zwei.screen
zwei.screen = {}
function zwei.screen.list() end
function zwei.screen.main() end
function zwei.screen.at(x, y) end
---Take a screenshot to a file (or the clipboard with `clip`); "region" and "window" are interactive
---@async
---@param opts {mode: "screen"|"window"|"region"?, path: string?, clip: boolean?, cursor: boolean?}?
---@return string|boolean|nil path, string? err
function zwei.screen.shot(opts) end
---Recognise text in an image with Vision
---@async
---@param opts {fast: boolean?}?
---@return string? text, string? err
function zwei.screen.ocr(path, opts) end

---@class zwei.key
zwei.key = {}
---@return {off: fun(self)}
function zwei.key.bind(chord, fn, opts) end
function zwei.key.tap(chord, opts) end
function zwei.key.type(text) end
function zwei.key.paste(text) end
function zwei.key.mods() end
---@return string glyphs such as ⌘⇧K
function zwei.key.display(chord) end

---@class zwei.mouse
zwei.mouse = {}
function zwei.mouse.pos() end
function zwei.mouse.move(x, y) end
function zwei.mouse.click(x, y, button, clicks) end
function zwei.mouse.scroll(dx, dy) end

---@class zwei.auto
zwei.auto = {}
---@async
---@param opts {lang: "applescript"|"js"?, args: string[]?, timeout: number?}?
function zwei.auto.osa(script, opts, cb) end
---@async
function zwei.auto.jxa(script, args, cb) end
---@async
function zwei.auto.tell(app, body, cb) end
---@async
function zwei.auto.shortcut(name, input, cb) end
---@return string[]
function zwei.auto.shortcuts() end
---The front (or named) browser's current tab
---@async
---@return {url: string, title: string, app: string}?, string? err
function zwei.auto.tab(app) end

---App and tool kits: `zwei.kit.safari.tabs()`, `zwei.kit.music.play()`; see types/kit.lua
---@type zwei.kit
zwei.kit = {}

---@class zwei.sys
zwei.sys = {}
---@return string? path of the zwei command: the app's bundled helper, else PATH
function zwei.sys.cli() end
function zwei.sys.dark(on) end
function zwei.sys.battery() end
function zwei.sys.lid() end
function zwei.sys.idle() end
function zwei.sys.thermal() end
function zwei.sys.wifi(on) end
function zwei.sys.bluetooth(on) end
function zwei.sys.info() end
---Step brightness "up"/"down" or set 0–1; returns the level with the `brightness` CLI
---@param v "up"|"down"|number
---@return number?
function zwei.sys.brightness(v) end
---Turn a Focus on or off through a Shortcut (default "Set Focus") that receives "on"/"off"
---@async
function zwei.sys.focus(on, shortcut) end
---@return {lat: number, lon: number, address: string?}?, string? err
function zwei.sys.location() end
function zwei.sys.lock() end
function zwei.sys.sleep() end
function zwei.sys.displaysleep() end
function zwei.sys.screensaver() end
function zwei.sys.logout() end
function zwei.sys.restart() end
function zwei.sys.shutdown() end
function zwei.sys.emptytrash() end
---@async
function zwei.sys.admin(cmd, cb) end
function zwei.sys.perm(name) end

---@class zwei.audio
zwei.audio = {}
function zwei.audio.volume(v) end
function zwei.audio.mute(on) end
function zwei.audio.devices(kind) end
function zwei.audio.output(dev) end
function zwei.audio.input(dev) end
function zwei.audio.play(name, opts) end
function zwei.audio.sounds() end
function zwei.audio.say(text, opts) end

---@class zwei.media
zwei.media = {}
function zwei.media.now() end
function zwei.media.toggle() end
function zwei.media.play() end
function zwei.media.pause() end
function zwei.media.next() end
function zwei.media.prev() end

---@class zwei.power
zwei.power = {}
---@param kind "display"|"system"|"ac"|"disk"
---@return {release: fun(self)}?, string? err
function zwei.power.hold(kind, reason) end
function zwei.power.poke(reason) end
function zwei.power.holds() end
function zwei.power.source() end
---@async
function zwei.power.nosleep(on, cb) end

---@class zwei.MenuSpec
---@field id string?
---@field title string?
---@field icon zwei.Icon?
---@field tooltip string?
---@field items zwei.Action[]|fun(menu: table): zwei.Action[]?
---@field click fun(menu: table, e: table)?
---@field right_click fun(menu: table, e: table)?
---@field scroll fun(dy: number, menu: table)?
---@field draw fun(w: number, h: number, dt: number, menu: table)? draw the menu bar title with `zwei.gfx`
---@field w number?

---@class zwei.menu
zwei.menu = {}
---@param spec zwei.MenuSpec
---@return {set: fun(self, t: table), redraw: fun(self), open: fun(self), remove: fun(self)}
function zwei.menu.add(spec) end

---@class zwei.drag
zwei.drag = {}
---@param payload zwei.Payload
function zwei.drag.start(payload) end
---@param payload zwei.Payload
---@return zwei.Item[]
function zwei.drag.actions(payload) end
---@param payload zwei.Payload
function zwei.drag.open(payload) end

---@class zwei.anim
zwei.anim = {}
---@param ease "linear"|"in"|"out"|"inout"|"back"|"bounce"|"elastic"|fun(t: number): number?
---@return {stop: fun(self), done: fun(self, fn: fun())}
function zwei.anim.tween(obj, to, secs, ease) end
function zwei.anim.spring(obj, to, opts) end
function zwei.anim.ease(name, t) end
function zwei.anim.busy() end

---@class zwei.dev
zwei.dev = {}
function zwei.dev.profile(fn, n, ...) end
function zwei.dev.watch(on) end
function zwei.dev.test(name, fn) end
function zwei.dev.problems() end

---A preview: an optional header (`title`, `subtitle`, `icon`, `meta`) and one body. With `file` and no body, Zwei
---shows its built-in preview of the file (metadata plus content, or Quick Look) and adds your header fields.
---@class zwei.Preview
---@field title string?
---@field subtitle string?
---@field icon zwei.Icon?
---@field meta ({[1]: string, [2]: string})[]|table<string, string>? key/value rows, in order when given as pairs
---@field text string? text body; highlighted with line numbers when `lang` or `mono` is set
---@field lang string? language name, alias or extension: "swift", "ts", "sh", "yaml", "diff", "log"…
---@field mono boolean?
---@field markdown string? rendered Markdown body
---@field table {columns: string[], rows: string[][]}|string[][]? table body; a plain list uses its first row as the header
---@field list ({title: string, detail: string?, icon: zwei.Icon?}|string)[]? list body
---@field image string? image path or icon spec
---@field quicklook string? path shown with Quick Look
---@field file string? path previewed natively

---@class zwei.PreviewSpec
---@field name string|string[]? file names, case-insensitive ("package.json")
---@field ext string|string[]? extensions
---@field kind string? UTI prefix ("public.image")
---@field run fun(path: string): zwei.Preview|string|nil nil falls through; a header-only result decorates the built-in preview

---@class zwei.preview
zwei.preview = {}
---@param spec zwei.PreviewSpec
---@return zwei.PreviewSpec
function zwei.preview.register(spec) end
---@param spec zwei.PreviewSpec
function zwei.preview.unregister(spec) end
---@param path string
---@return zwei.Preview
function zwei.preview.file(path) end
---@param o zwei.Preview? header fields
---@return zwei.Preview
function zwei.preview.text(s, lang, o) end
---@return zwei.Preview
function zwei.preview.markdown(s, o) end
---@param columns string[]
---@param rows string[][]
---@return zwei.Preview
function zwei.preview.table(columns, rows, o) end
---@return zwei.Preview
function zwei.preview.list(items, o) end
---@return zwei.Preview
function zwei.preview.image(path, o) end
---@return zwei.Preview
function zwei.preview.quicklook(path, o) end

---@alias zwei.FileType "any"|"file"|"folder"|"app"|"bundle"|"image"|"video"|"audio"|"pdf"|"archive"|"font"|"json"|"markdown"|"code"|"text"|"dmg"|"pkg"|"svg"|string a kind or an extension

---@class zwei.FileAction
---@field [1] string title
---@field types zwei.FileType[]? default {"any"}
---@field group string? submenu ("Image", "PDF", "Video"…)
---@field icon zwei.Icon?
---@field key zwei.Chord?
---@field needs zwei.Needs? greyed out with the reason when unmet
---@field when fun(path: string): boolean? shown only when true
---@field run fun(path: string, paths: string[])? errors become toasts
---@field items fun(path: string): zwei.Action[]? a submenu instead of `run`

---@class zwei.Progress
---@field set fun(value: number?, detail: string?) 0…1, nil for indeterminate
---@field done fun()
---@field cancelled boolean

---@class zwei.files
zwei.files = {}
---Add an action to the file actions menu for matching types.
---@param spec zwei.FileAction
---@return zwei.FileAction
function zwei.files.action(spec) end
---@param spec zwei.FileAction
function zwei.files.unregister(spec) end
---@return table<string, boolean>
function zwei.files.types(path, dir) end
---@return zwei.Action[]
function zwei.files.typed(path, dir) end
---@param on_cancel fun()?
---@return zwei.Progress
function zwei.files.progress(text, on_cancel) end
---Run a command with a progress HUD that can cancel it.
---@param o {title: string?, detail: string?, cwd: string?, total: integer?, percent: boolean?, parse: fun(line: string): number?}?
---@return boolean ok, string? err
function zwei.files.run(argv, o) end
---@param format "zip"|"tar.gz"|"tar.zst"|"tar.xz"|"7z"|"keka"?
---@return string? archive
function zwei.files.compress(paths, format) end
---@param o {into: string?}?
---@return string? dest, string? tool
function zwei.files.extract(path, o) end
---@return {tool: string, argv: fun(dest: string): string[], percent: boolean?}[]
function zwei.files.extractors(path) end
function zwei.files.tools() end
---@return string
function zwei.files.free(path) end
---@return integer moved
function zwei.files.trash(paths) end
---@return integer restored, string? err
function zwei.files.untrash() end
function zwei.files.can_untrash() end
---@return {name: string, path: string, default: boolean}[]
function zwei.files.apps(path) end
---@async
---@param o {files: boolean?, multi: boolean?, prompt: string?, message: string?, start: string?}?
---@return string|string[]|nil
function zwei.files.choose(o) end
function zwei.files.edit(path, line) end
function zwei.files.terminal(dir) end
