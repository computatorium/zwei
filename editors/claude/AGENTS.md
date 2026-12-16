# Writing Zwei plugins

Zwei is a macOS 26 launcher. A Rust engine embeds Lua 5.4. Commands, sources, settings, workflows and small apps are all Lua. This file is for coding agents working in the Zwei config dir. Zwei writes it at startup. Once you edit it, Zwei stops updating it.

## Where things live

| What | Path |
| - | - |
| User config | `~/.config/zwei/init.lua` (`$ZWEI_CONFIG_DIR`). It may `require` other files in the same dir. |
| Workflows | `~/.config/zwei/flows/*.lua` |
| Installed packages | `~/.local/share/zwei/plugins/<name>/init.lua` (`$ZWEI_DATA_DIR/plugins`) |
| Types (LuaLS) | `~/.local/share/zwei/types/` (`zwei.lua`, `gfx.lua`, `kit.lua`, `bar.lua`, `zwei/flow.lua`, `zwei/designer.lua`, generated `options.lua`) |
| API summary | `~/.local/share/zwei/types/llms.txt` |
| Persistent data | `~/.local/share/zwei/store/<ns>.json` (through `zwei.store`) |
| Log | `~/.local/share/zwei/zwei.log` |

Run `zwei config path` to print the real locations. The builtin packages and the runtime (`zwei/builtin/*`, `zwei/kit/*`) are compiled into the binary, and they are the best examples. To read them:

- `zwei editor source` writes a read-only copy to `<data>/source`.
- The MCP resources `zwei://runtime/<path>` and the `runtime_read` tool serve them directly.
- `help_search` searches the bundled docs.

## Workflow

1. Look up the API. Use `types_search` (MCP), or read `llms.txt` and the types folder. Don't guess signatures.
2. Scaffold: run `zwei pkg new <name>` (MCP `pkg_new`). It writes `<data>/plugins/<name>/init.lua` and `.luarc.json`. To work on a folder elsewhere, link it with `zwei pkg add ./folder`.
3. Edit, then run `zwei reload` (MCP `reload`). It prints script errors and exits 1 if there are any.
4. Exercise the package with `zwei eval '<lua>'`, `zwei query <text>` and `zwei run "<title or id>"`. Then check `zwei log` and `zwei doctor` (MCP: `eval`, `query`, `run`, `log`, `problems`).
5. For workflows, run `zwei flow fmt <file>` and `zwei flow check <file>` before `zwei flow run <file>`.

When the app isn't running, the CLI and MCP server boot a headless engine on the same files. UI, windows, keys and menus require the running app. `zwei.headless` is true, and `needs = "host"` gates them.

## A package

An installed package's `init.lua` returns a spec. The same table passed to `zwei.package{}` works from `init.lua`. Annotate it with `---@type zwei.Package`.

```lua
local ui = zwei.ui

local Panel = { title = "Counter", icon = "symbol:plus.circle", size = { 360, 200 } }
function Panel:load() self.n = 0 end
function Panel:ui()
  return ui.col { pad = 20, gap = 12,
    ui.text { "Clicked " .. self.n, style = "title" },
    ui.button { "Add", style = "glass", on = function() self.n = self.n + 1 end },
  }
end

---@type zwei.Package
return {
  name = "demo", title = "Demo", icon = "symbol:sparkles",
  needs = "cli:jq",
  options = { { "greeting", "Hello", title = "Greeting" }, { "limit", 20, type = "int", min = 1, max = 100 } },
  commands = {
    { "Demo: Greet", run = function() zwei.toast(zwei.opt.demo.greeting) end },
    { "Demo: Counter", view = Panel },
  },
  setup = function(pkg) end,
}
```

Spec fields (`zwei.Package`):

- `name`, `title`, `icon`, `summary`, `order`, `group`, `version`, `author`, `homepage`, `weight`. `group` files the package under a family in Settings › Packages: `Search`, `System`, `Time & Tasks`, `App Integrations` or `Develop & Automate`; without one it shows under Installed.
- `needs` gates the whole package. It takes a string, a list (all of them), or `{ any = {...} }`. Kinds: `app:Name|bundle.id`, `cli:tool`, `perm:accessibility|screen|automation|disk|contacts|calendar|reminders|notifications`, `hw:…`, `os:…`, `host`, `pkg:name`, `opt:key`, `shortcut:Name`, `kit:name`. Unmet needs show the item disabled with a reason and a fix. Don't check for these at runtime yourself.
- `options` is a list of `{ key, default, type=?, title=?, choices=?, provider=?, min=?, max=?, step=?, unit=?, group=? }`. The positional key becomes `<name>.<key>`. Use named `key = "full.key"` to supply a fully qualified key. Types: `bool int number duration string text enum multiselect color hotkey list map app sound font path credential`. A credential uses an empty default and a command name as its provider. Its Settings button runs that command to collect the value with a secret prompt and save it in the Keychain. Each option appears in Settings automatically. Use `tab`, `group`, `subgroup` and `order` to arrange controls within the package page.
- Give `enum` and `multiselect` options a list of string IDs or `{ value = "id", title = "Display Label" }` choices. A function returning the list runs when the option is registered. A multiselect stores an array of IDs and displays checkboxes. Use a `list` with `provider = "apps"` for bundle IDs, `"app_names"` for app names, `"packages"` for package names, or `"sources"` for source IDs. These lists also accept custom strings.
- `commands` is a list of `zwei.Command`: `{ "Title", icon, subtitle, keywords, alias, needs, when=fn→bool, state=fn→subtitle, run=fn(item, args), view=View|fn→View, actions, keep_open }`. The id is `<name>.<slug(title)>`. Returning `false` before yielding keeps the launcher open. Set `keep_open = true` for an action that yields and needs the launcher to stay open.
- `sources` is a list of `zwei.Source`: `{ name, title, icon, prefix, root, items=list|fn, query=fn(text, ctx), ttl, debounce, min_query, weight, fallback, frecency, actions, run, preview }`. Zwei fuzzy-matches `items` natively. `query` runs on every keystroke. Set `debounce` and `min_query` to manage work (list views take `debounce` too). Return a list of items or publish it with `ctx.set(items)`. An error raised in `items` or `query` shows as one disabled row.
- `spans = fn(text) → {{i, j, kind}}` highlights root queries the package answers (1-based inclusive bytes; kinds `number operator unit function variable keyword date entity prefix comment`). A list view's `spans` field does the same for its own queries.
- `hotkeys` is a list of `{ "id", "cmd+shift+k"?, title=?, run=fn }`. Each one becomes the rebindable option `<name>.hotkey.<id>`.
- `actions` is a list of `zwei.PayloadAction` specs: `{ "Title", accepts = { "files"|"text"|"url"|"image" }, icon, subtitle, needs, when=fn(payload)→bool, run=fn(payload) }`. They are offered for drags, clipboard content, the selection, and launcher items with a payload. Check optional payload fields before using them, and keep `when` synchronous.
- `menus` is a list of `zwei.MenuSpec` for menu bar extras: `{ id, title, icon, tooltip, items=list|fn(menu), click, right_click, scroll, draw=fn(w,h,dt,menu), w }`.
- `bar` is a `zwei.BarSpec` or a list of them: a menu bar status item `{ id, name, order, default, show, state=fn→{icon, title, tooltip, hidden}, on=events, every=secs, menu=list|fn, panel, draw=fn(w,h), click }`. Settings › Menu Bar gets a switch for each. `zwei.bar.add(spec)` adds one from code; `zwei.bar.get(id):update()` re-runs `state`.
- `events` is a table: `{ ["app.launch"] = fn, ... }` (see `zwei.on`).
- `intents` is a list of natural-language intents `{ "focus for {duration}", id, title, run=fn(slots, match) }` (see `zwei.nl.define`). `zwei.nl.date("Friday 2–3pm", {past=false})` returns `{t, time, finish?, allday?, recur?, rel?}` or nil. `zwei.nl.duration("90m")` returns seconds. Set `actions` and `preview` directly or compute them with `fn(slots, match)`. Schedule a phrase with `zwei.nl.later(text, when)`, then use `scheduled()`, `reschedule(id, when)` or `cancel(id)` on the same module. Allow at least a minute for the first run and each interval.
- `setup(pkg)` runs in a task after every package has loaded. `teardown(pkg)` runs before a reload or quit.

An item (`zwei.Item`) has `title subtitle icon badge section keywords alias id score disabled fix action run actions preview file url text keep_open mark`. An action (`zwei.Action`) has `{ "Name", icon, key, run=fn(item), items, checked, disabled, keep_open, header }`.

Launcher `actions` and submenu `items` accept a list or a synchronous function that builds it once per owning table. Use `false` for a separator and `items = { ... }` for a submenu. A nested action receives the original launcher item when run.

Icons: `symbol:<SF Symbol>`, `app:/path.app`, `file:/path`, `bundle:<id>`, `type:<ext>`, `color:#hex`, `emoji:😀`.

Options at runtime:

- Read with `zwei.opt.<pkg>.<key>`. Use brackets for keys such as `zwei.opt["project-folders"]["repeat"]`. Read on every use so that changes take effect.
- Set for this session only with `zwei.opt.x.y = v`.
- Set and save with `zwei.option.set(key, v)`.
- `zwei.option.get(key, default?)` (the default when the key isn't defined), `zwei.option.toggle(key, value, on?)` for list options. `zwei.option.watch(prefix, fn)` calls `fn(value, key)` and returns a function that stops watching. `zwei.option.origin(key)` returns `default`, `theme`, `settings` or `code`. Use `zwei.option.schema().pages` to inspect registered option definitions and effective values.
- In `init.lua`, never hand-edit the fenced `zwei:settings` block. Use `zwei config set` instead.

## Core API

Signatures are summarised here. `llms.txt` and the types are authoritative. Functions marked `async` yield, and most of them also accept a trailing callback `cb`.

- **launcher**:
  - `zwei.command(spec) → item`, `zwei.source(spec)`, `zwei.package(spec)`
  - `zwei.push(view, args?)`, `zwei.pop(n?)`, `zwei.show(query?)`, `zwei.hide({instant}?)` (skip animation with `instant = true`, waits in a task until the previous app is in front), `zwei.visible() → bool`, `zwei.toggle()`, `zwei.reload()`, `zwei.refresh(source_or_package?)`, `zwei.query(text?) → string`
- **Async prompts** include `zwei.pick(items, {title, placeholder, icon, preview}) → item?`, `zwei.ask(prompt, {default, placeholder, secret, verbatim}) → string?` and `zwei.confirm(text, {ok, danger, default = "cancel"}) → bool`. With `danger = true`, Cancel is the default. `zwei.form({{"Label", default, type="text"|"number"|"bool"|"hotkey"}}, opts)` returns a table keyed by field key or label, or nil on cancel.
- **output**: `zwei.toast(text, {icon, kind="ok"|"warn"|"error", secs})`, `zwei.fail(msg)` (stop with a message for the user), `zwei.largetype(text)`, `zwei.notify(str|{title, body, subtitle, sound, click}) → id`, `zwei.notify.clear(id)`
- **open**: `zwei.open(target, {with, reveal, background})`, `zwei.edit(path, line?)` (the user's editor), `zwei.term(cmd|argv?, {dir, app})` (the user's terminal), `zwei.quicklook(path)`, async `zwei.selection() → payload?, error?`
- **tasks**:
  - `zwei.go(fn, ...) → task` (`:cancel() :done() :join()`)
  - async `zwei.wait(secs)`, `zwei.await(fn, ...)` (a function `fn` returns runs on cancel), `zwei.all(list) → results, errs`, `zwei.race(list)`, `zwei.timeout(secs, fn, ...)`, `zwei.worker(module, args, cb?)`
- **events**: `zwei.on(event, fn) → off`, `zwei.emit(event, ...)`. Events include `app.launch app.quit app.focus sys.wake sys.sleep sys.clock sys.lock sys.unlock sys.dark clip.change screen.change space.change zwei.show zwei.hide zwei.ready opt.change pkg.change`, plus any name you emit.
- **misc**: `zwei.has(needs) → ok, reason, fix` (also `.why(item) → reason?`, `.define(kind, fn)`, `.reset(kind?)`), `zwei.inspect(v, depth?)`, `zwei.log(...)` and `.debug .warn .error` (`print` is `zwei.log`), `zwei.theme(name, values)`, `zwei.settings.open(page?, focus?)`, `zwei.version`, `zwei.paths`, `zwei.headless`
- **zwei.timer**: `after(secs, fn)`, `every(secs, fn) → {stop, reset}`, `at(unix, fn)` (wall clock, survives sleep), `wall()`, `debounce(secs, fn)`, `throttle(secs, fn)`
- **zwei.proc**:
  - async `run(cmd, opts) → {ok, code, stdout, stderr}`. With `run(cmd, opts, cb)` or `run(cmd, cb)`, the callback receives the result and the call returns a handle with `cancel()`.
  - `sh(cmd, opts) → stdout?, err`; `check = true` raises instead. It blocks when called outside a task. `json(cmd, {lines, check}) → value?, err`.
  - `spawn(cmd, {cwd, env, on_out, on_err, on_exit, detach}) → {pid, write, kill}`, `which(name)`, `list()`. Use `spawn` for streams over 16 MiB. `write` returns false when busy or above 1 MiB. Detached commands have no pipes and survive quit and reload.
  - `top(n?)` sorts processes by CPU. Pass the captured entry to `kill(entry.pid, force, entry)` to recheck the start time and executable.
  - `zwei.sh` is `proc.sh`. `cmd` is a string (run by sh) or an argv list.
- **zwei.fs**:
  - Give file operations a specific name without `..` components or a trailing slash. `rm` removes a file, link or empty folder. Use `trash` for a nonempty folder. `tmp` accepts a single name.
  - `read(p, {max}) → data?, err`, `write(p, data, {append, atomic})` (atomic unless `atomic = false`), `exists`, `stat → {size, dir, file, link, mtime}`, `list(p, opts) → {name, path, dir}[]`, `glob(pat)`, `stamp(dir)`
  - `mkdir rm trash`, `move(a, b, {exclusive})`, `copy(a, b, {clone})`, `free(p)` (a name like `p` not yet taken), `tmp(name?)`, `watch(p, fn, {recursive}) → {stop}`, async `search(spec)`, async `choose{folder, multiple, prompt, types, at}`
- **zwei.sql**: `open(path, {readonly, copy}) → db` with `db:query db:one db:exec db:close`, `read(path, sql, params)`
- **zwei.path**: `join dir base stem ext split expand short home`
- **zwei.json**: `encode(v, pretty?)`, `decode(s) → v, err`, `format(text)`. Decoding preserves empty arrays and represents JSON null as `zwei.json.null`.
- **zwei.http** (async):
  - `get(url, opts)`, `post(url, body, opts)`, `request{url, method, headers, body, query, timeout, output}`, `download(url, path, cb?, exclusive?)` (exclusive preserves existing files)
  - These return `{ok, status, headers, body, json()}`.
- **zwei.url**: `encode decode build(base, query) file(path)`, `parse(s) → {scheme, host, path, query, fragment?}`, `is(s)`, `full(s, loose?)` (adds https:// to bare domains, including `docs.rs` in loose mode), `handle(route, fn)` for `zwei://route?…`. It returns a function that unregisters the handler. The user confirms every link and sees its arguments before `fn` runs. `zwei://run/<command>` asks too. Only `zwei://help/<page>` opens directly. One link prompt at a time, Cancel first. `run` and `help` are reserved.
- **zwei.store**:
  - `zwei.store(ns?, defaults?)` returns a persistent table that saves itself (nested changes at reload, or call `save(t)`). Also `flush()`, `clear(ns)`.
  - async `cache(key, ttl, fn, {stale, mem}) → value?, err` (one call shared by concurrent callers), `secret(key, value?, {ns})` (Keychain)
- **zwei.str**: `split(s, sep, plain) lines trim starts ends slug title case fmt(tpl, vars) truncate(s, n) oneline(s, max) plural(n, word) join(sep, ...) bytes compact mdlink(title, url) reverse len`, `shell(s)` and `applescript(s)` quote for those languages, `fuzzy(pat, text) → score, positions`, `rank(pat, list, key?, limit?)` (also in workers)
- **zwei.tbl**: `map filter find index keys sort(t, key) uniq merge copy(t, deep) slice sum`
- **zwei.time**: `now()` (monotonic), `unix()`, `parse("1h 30m"|"1:30"|90, {min, max}) → secs?, err`, `fmt(secs, "clock"|"hm"|"short"|"long", {sign})`, `ago(unix)`, `date("tomorrow 9am", hour?) → unix?`, `stamp(unix, fmt)` (`"time"` follows the 12/24-hour setting), `countdown{secs, on_done, persist, keep} → {left running pause resume extend stop}`, `zone.{find at offset here city all wall}`
- **zwei.calc**: `eval(expr, {env}?) → {value, unit, title, plain, short, subtitle, kind}?, reason?` evaluates launcher calculator text such as `1.8 m to ft` or `15% of 80`, offline; `env = {vars = {}, funcs = {}}` keeps `x = 5` and `f(t) = …` between calls. `pad(text) → {lines = {{kind, text, short, plain, err}}, spans}` works out a pad line by line (`prev`, `line3`, `total`, `average`); `zwei.ui.pad{value, answers, spans, on}` shows one.
- **zwei.clip**: `get(kind?) set(v, {concealed, clear}) copy(v, {toast, paste, concealed, clear}) paste(v) files() image()`. Use `safe_text()` for suggestions, previews and actions. It skips private, temporary or ignored copies, verification links and headless reads. For other formats check `protected()` and compare `count()` before and after reading.
- **zwei.app**:
  - `list() running(id?) front() prev() self() find(name|id)`, async `open(target, {files, wait})`, async `keys(id, chord, opts?)`. Set `restore = false` to leave the target in front.
  - An app has `:quit({wait, force}) :restart :hide :show :focus :reveal :menu :click(path) :windows`.
- **zwei.win**:
  - `list({pid, layout}?) front()`. List rows include `onscreen`. Use `layout = true` to read `fullscreen` when available.
  - A window has `:focus :close :minimize :fullscreen :move(to)`.
  - `to` is `left right top bottom max center top-left … left-third … next-screen` or `{x, y, w, h}`.
- **zwei.screen**: `list main at(x, y)`. Screens include a display UUID in `id` when available.
  - Async `shot{mode, backend, path, dir, clip, im, cursor}` returns a file path, true for clipboard or viewer, nil on cancel, or `nil, err` on failure. Modes are `screen`, `region` and `window`. The backend defaults to `native`. Use `backend = "pst"` for pst or `im = true` to open in im through pst.
- **zwei.key**: `bind(chord, fn, opts) → {off}`, `tap(chord)`, `type(text)`, `paste(text)`, `mods()`, `display(chord) → "⌘⇧K"`
- **zwei.mouse**: `pos move click scroll`
- **zwei.auto** (async): `osa(script, {lang, args, fill, timeout, check})` (`fill` passes `{placeholder}` values as script arguments), `jxa(script, opts)`, `tell(app|bundle_id, body, opts)`, `shortcut(name, input)`. They return `nil, err` with a readable message (Automation denials say how to allow them); `check = true` raises. `shortcuts()` and `rows(out, keys)` are not async.
- **zwei.sys**:
  - `dark(on?) battery lid idle thermal wifi(on?) bluetooth(on?) info perm(name)`. State changes return the observed value or `nil, err`.
  - `lock sleep displaysleep screensaver logout restart shutdown emptytrash`
  - async `admin(cmd)`, `cli() → path?` of the zwei command
- **zwei.audio**: `volume(v?) mute(on?) devices(kind) output(dev) input(dev) play(name) sounds() say(text)`
- **zwei.media** offers `player(app?) now(app?) toggle(app?) play(app?) pause(app?) next(app?) prev(app?) skip(seconds, app?)`. Pass `"Music"` or `"Spotify"` to control a specific player. Explicit play and pause require a running player.
- **zwei.power**: `hold("display"|"system"|"ac"|"disk", reason) → {release}`, `poke holds source`, async `nosleep(on)`
- **zwei.menu**: `add(spec) → {set, redraw, open, remove}`. `zwei.bar.update(id)` redraws a bar item. `zwei.bar.focus()` returns `{on, mode?, name?, symbol?}` or `{error}` if the status is unavailable.
- **zwei.pkg**: `list get open run install remove enable disable`; **zwei.flow**: `list() run(path, input?)`
- **zwei.anim**: `tween(obj, to, secs, ease) → {stop, done}`, `spring(obj, to, {stiffness=, damping=})`, `stop(obj)`, `after(secs, fn)`, `ease(name, t)`, `busy()`. Call `stop(obj)` on close to release animations without running their callbacks.
- **zwei.preview**: `register{ext, kind, run=fn(path) → text|{text, lang, image, file, mono}}`, `file(path)`, `dictionary(word, header?)`
- **zwei.drag**: `actions(payload)`, `open(payload)`. Set an item's `drag` payload to drag it out of the launcher.
- **zwei.dev**: `test(name, fn)` logs `pass` or `FAIL` with a traceback. Also `problems()`, `profile(fn, n, ...) → secs, label`, `watch(on)` (reload on save).
- **zwei.game**: `new(spec)`, `board(spec)`, `play(g, {opponent="friend"})` (omit options for the default opponent), async `search(opts)`. Set `resume=true` to keep unfinished boards in the session and provide `actions(state, moves)` for extra menu items. See `zwei.Game` in `gfx.lua`.

## Mini-apps

A view is a table that you push, or that you set as a command's `view`. A view with `ui` or `draw` is a mini-app. Pushing a mini-app returns a fresh instance, so keep state on `self`. For example, `zwei.push(Details, item)` passes the selected item to `Details:load(item)`. Pushing a list view returns its spec:

```lua
zwei.push { title = "Pick", items = { ... }, pick = fn }
```

List views can set `limit` to override the launcher result cap while that view is open.
Commands, sources, list views and individual items can set `drill = function(item) zwei.push { ... } end` to open a nested view on Right Arrow. Set `drill_title` for the action's menu label. Return still uses `run`.

You can also give a list view `query = fn(text, ctx)`.

View fields:

- `title icon placeholder`, and `size = { w, h }` (or a function).
- `search = true` keeps the search field, and calls `self:query(text)`. A newer query cancels the previous one. Closing cancels a pending load or query.
- `live = true` redraws every frame.
- `escape = true` means you handle Escape yourself.
- Callbacks: `load(self, args)`, `close(self)`, `menu(self) → actions` (right-click), `keypressed(self, chord, e) → handled`, `mousepressed/mousereleased/mousemoved(self, x, y, button, e)`, `wheelmoved(self, dx, dy, e)`, `drop(self, payload, x, y)`.
- Set `shortcuts = { "cmd+enter", "shift+cmd+enter" }` to receive listed Command, Option or Control shortcuts while editing a field. Return `false` before waiting to let the control handle the key. Text composition takes priority.
- `self:redraw()` requests a render after state changes outside a callback, for example from a timer or task. A UI event already re-renders.

**Component tree (`ui(self)`)**: return a tree built from `zwei.ui`. Children are positional, and a string child becomes `text`. Components accept `w h grow hidden tip opacity enabled`. Give siblings a stable string `key` if their order can change. Bound controls infer it. Use `label` to name controls for VoiceOver and `disabled = "reason"` to explain a disabled action.

- Layout:
  - `col{gap, pad, align, equal, ...}` and `row{...}` (use `wrap = true` to continue onto another line as space runs out)
  - `card{style, radius, gap, pad, color, axis, align, ...}` and `glass{...}`
  - `scroll{gap, pad, ...}`, `section{title=, ...}`, `spacer{grow=true}`, `divider()`
- `text{"s", style="title|headline|body|caption|label|mono|digits", size, weight, design, color, lines, align, selectable}`, `icon{"symbol:x", size, color}`
- `button{"Label", icon, style="push|glass|primary|plain", on=fn(self), menu=actions}`
- Controls take `{ "Label"?, value=, bind=, on=fn(v) }`. `bind` is an option key, or `{ tbl, "field" }` for two-way binding. The controls are `toggle`, `slider{min, max, step}`, `stepper{min, max, step, integer, unit}`, `picker{choices}`, `segmented{choices}`, `duration{min, max, step}`, `hotkey` and `color`.
- `field{placeholder, value, bind, focus=true, change=fn(v), on=fn(submitted), submit_on_return=true}`, `editor{value, editable, bind, focus, on}`, `progress{frac, ring=bool}`, `ring{frac, size, label, color}`
- `option("pkg.key")` renders the same native control as Settings.
- `canvas{draw=fn(w, h), w, h, animate, mousepressed, menu, ...}` embeds a gfx canvas. Handle `dropped(payload, x, y)` to accept drops. Return false from `dragmoved(x, y)` or `dropped` to reject a drop.

**Immediate-mode drawing (`draw(self, w, h)`)** works like LÖVE: `update(self, dt)` then `draw`. Use `zwei.gfx`:

- Style: `color(c, a?)`, `alpha`, `width`, `dash`, `cap`, `join`, `font(size|"title"|"headline"|"caption"|"mono"|"digits"|"label", weight?, design?)`, `shadow(blur, dx, dy, color)`, `palette{}`
- Transforms: `push pop with(fn) move rotate scale clip(x, y, w, h, r)`
- Shapes: `rect(mode, x, y, w, h, r)`, `circle(mode, x, y, r)`, `ellipse`, `arc`, `poly(mode, ...)`, `line(...)`, `curve`, `path():move():line():curve():close()` with `draw(mode, path, x, y, s)`
- `text(s, x, y, {w, align, valign, lines})`, `measure(s, w, font) → w, h`, `symbol(name, x, y, size)`, `image(src, x, y, w, h)`, `glass(x, y, w, h, r, {style, tint})`, `ring(x, y, r, frac, {width, color, track})`
- Gradients: `linear(from, to, angle)`, `radial(from, to, x, y)`
- Helpers: `size() mouse() over(x, y, w, h) grid(x, y, w, h, cols, rows, gap) fit(w, h, bw, bh) redraw()`

`mode` is `"fill"` or `"line"`. Colors are `"accent" "text" "dim" "faint" "#rrggbb[aa]"`, `{r, g, b, a}`, or names from the palette. `require("zwei.love")` gives a `love.graphics`/`love.mouse` shim for ported code. `ui` and `draw` must not yield or block; compute in `load`, `update` or a task.

## Workflows

A workflow is a Lua file in `<config>/flows/`. The visual editor and `zwei flow fmt` both round-trip it.

```lua
local flow = require "zwei.flow"
local f = flow.new { name = "Clean Downloads", icon = "folder" }

local key = f:hotkey { "cmd+alt+d" }
local list = f:shell { "ls ~/Downloads" }
local sure = f:confirm { "Trash {count} files?" }
local done = f:toast { "Done" }

f:wire(key, list, sure, done)
f:wire(sure.no, f:toast { "Cancelled" })

return f
```

### Designed forms

Start from **Collect Project Brief** in the workflow template gallery. Each workflow supports one `designer_form` block with a literal `design` table. Open Design to initialize an empty block. Forms allow up to 256 components and 24 levels, with a 16,384-byte UTF-8 limit on text fields. Submit and Continue pass a table of bound values to `out`. Cancel and Back pass the incoming value to `no`. In the next block, use a value such as `{input.project}`.

Each component is `{ id, kind, props, children }`. Set `props.bind` on a control to share its state with compatible controls and include the value in the result. An input supplies the initial value for its displays. Inputs sharing a key use matching defaults and value limits. A button's `on_click` and a text field's `on_submit` take `none`, `continue`, `submit` or `cancel`. Text fields submit on Return when configured.

The tree is stored as Lua in the block's `design` argument (older files keep a `zwei:designer v1` JSON comment, which still reads and moves into the block on the next write). Use `zwei.designer.catalog()` for supported components and properties. `read(source)` reads the tree as data, and `write(source, tree)` updates only that data. `write("", tree, { scaffold = true })` generates a runnable workflow named for the root panel. `preview(tree)` opens a local Stage and returns an app ID you can pass to `result(app)`.

Node kinds and their positional field `[1]` (named fields use `key =`):

- **Triggers**:
  - `start`, `hotkey{chord, app=, except=false, input="none"|"app name"|"bundle id"}`, `command{title, icon=, alias=, id=}`, `schedule{every="1h"}`, `event{name}`
  - `copied`, `watch{path}`, `link{route}` for `zwei://route`
- **Inputs** include `selection` (wire `.no` for an empty selection), `clipboard`, `ask{prompt}`, `pick{title}`, `confirm{text}` (ports `out`, `no`), `text{"{input}"}`
- **Logic**:
  - `when{test}` and `filter{test}` (ports `out`, `no`; `test` is a Lua expression or `fn(input)`), `map{with}`
  - `replace{find=, with=, plain=}`, `split{sep}`, `join{sep}`, `tablekeys` (sorted field names), `json{mode="decode"|"encode"}`, `delay{secs}`, `set{name, value=}`
  - `lua{fn(input, ctx)}`
- **Actions**:
  - `shell{cmd, each=}`, `open{target}`, `reveal`, `launch{app}`, `quit{app}`, `applescript{script}`, `shortcut{name}`
  - `keys{chord}`, `type{text}`, `paste{text}`, `http{url, method=}`, `window{position}`, `dnd{on, shortcut=, managed=}`, `run{command}`, `write{path, append=}`
- **Outputs**: `notify{text, title=}`, `toast`, `largetype`, `copy`, `show{title}`, `say`, `sound{name}`, `emit{event}`

How data moves:

- Each node gets the previous node's output as `input`. Returning `nil` ends the branch. Returning `value, "port"` picks a port.
- Errors go to the `err` port when it is wired, and are reported otherwise.
- Strings expand `{input} {count} {clip} {date} {time} {var.name}` and any field name.
- Define a new kind with `require("zwei.flow").kind(name, { title, icon, group, fields = { {"label", default, key=?, type=?} }, ports = {"out", "no"}, run = fn(input, cfg, ctx), trigger = bool, start = fn(cfg, emit) → stop })`. In `run`, `ctx.text(s)` expands templates and `ctx.vars` holds the variables.

Round-trip rules:

- The file must have this shape: `local flow = require "zwei.flow"`, then `local f = flow.new { literal meta }`, then nodes, then wires, then `return f`.
- Write one node per statement: `local <id> = f:<kind> { ... }`. The `id` must be a Lua identifier and `kind` a registered kind. Put positional args first, then `key = value`.
- Literal args are parsed. Any other expression, such as a function, is kept verbatim as code.
- Wires are only `f:wire(a, b, c)` chains of node ids. `a.no`, `a.err` and `a["port"]` pick an output port. A chain may contain an inline `f:<kind>{}` only if you accept that `fmt` will hoist it into a named node.
- Any other statement is kept verbatim. It stays attached before the next node.
- Zwei manages the trailing `--[[ zwei:layout … ]]` comment, which holds node positions. Leave it alone.
- `zwei flow fmt` rewrites the file in canonical form: args inline up to 100 columns, otherwise one per line. `zwei flow check` fails when a file is not canonical. Run `fmt`, then `check`.

## Kits

`require("zwei.kit")` holds typed adapters for apps and CLIs (Music, Safari, Notes, Reminders, Finder, git, brew and others). The kits and their actions are typed in `kit.lua`. Browser kits share builders in `zwei/kit/browser.lua`; tab actions take an optional `app` bundle id. The module is still changing, so confirm the current API in `zwei://runtime/zwei/kit/init.lua`. The main calls:

- `kit.list()`, `kit.meta(name)` (actions with params and returns), `kit.available(name?)`
- `kit.get(name).<action>(params)` and `kit.run(name, action, params)`
- `kit.source(name, src, {prefix, query="param", params, ttl})` returns a `zwei.Source` spec
- `kit.define{ name, app="bundle.id"|{…}, cli=, title, summary, needs, actions = { {"name", "Title", params = { {"p", "string|number|bool|enum|file|url|date|duration", "Title", default=, choices=, opt=} }, returns="…", run=fn(p)} }, sources = { {…, run=fn(p) → rows, item=fn(row) → item, row_type="table"|"string", ttl} } }`

Gate on `needs = "kit:<name>"`. Kit calls yield inside a task.

## Agents and editors

Two builtin packages own coding-agent and editor support. Reuse them; don't re-implement them.

- `require("zwei.builtin.agents")` covers coding agents:
  - `targets() → {id, title, icon, ok, reason}[]` lists the harnesses: claude, codex, pi, omp, hermes, opencode, cursor-agent and gemini.
  - `launch(id, dir, prompt?)` starts one in the user's terminal. It uses existing project instructions. Only call `prepare(dir)` to add missing Zwei guides when requested.
  - `menu(dir) → actions` gives the harness entries for an "Open in" menu.
  - `install(id)` installs supported integrations. `registered(id)` checks setup and returns a boolean, or nil on failure or unsupported harnesses. `today()` returns available usage.
  - `ax(args)` runs async and returns agent tricks' JSON.
- `require("zwei.builtin.develop")` covers editors:
  - `menu(dir, prep?) → actions` is the full "Open in ▸" list: Finder, editors, then the agent harnesses.
  - `open(name, dir)` opens a folder in one of them.

## Async rules

- Lua runs on the main thread. Never block it: no busy or spin-wait loops, no `os.execute` or `io.popen`, and no long synchronous `zwei.sh` outside a task.
- `async` functions must run inside a task. Actions, package `setup`, event handlers, timers, hotkeys, menu clicks, mini-app `load` and control events, and a source's `items` and `query` already run in one. Keep predicates, menu builders, drawing, key handlers and mini-app `close` synchronous. In other callbacks, start a task with `zwei.go(function() ... end)` or use the operation's callback form.
- Yielding outside a task raises `can't wait here: wrap the call in zwei.go(function() ... end)`.
- Use `zwei.all`, `zwei.race` and `zwei.timeout` for parallel and bounded work. Cancel stale work with `task:cancel()`. A source's `query` cancels its previous run on each keystroke.
- Move CPU-heavy pure Lua to `zwei.worker("mod", args)`, which runs a separate Lua state. The module returns `function(args) … end`. Pass JSON-compatible values, with `zwei.json.null` for gaps in arrays.
- Use `zwei.store.cache(key, ttl, fn)` for slow lookups. Pass `{stale=true, on_refresh=updated}` as the fourth argument to receive `updated(value, err)` after a background refresh. Use `ttl` on sources to reuse `items` across keystrokes.
- After background work, call `self:redraw()` or `zwei.refresh(source)`.

## Testing

| CLI | MCP tool | Use |
| - | - | - |
| `zwei eval '<expr or chunk>'`, `-f file.lua` | `eval` | Run Lua in the app (or headless). Errors include the traceback. |
| `zwei reload` | `reload` | Reload, then print script errors (exit 1 when there are any). |
| `zwei log [-f]` | `log`, `problems` | Show the log and the collected script errors. |
| `zwei query <text>` | `query`, `commands` | See what the launcher shows. |
| `zwei run <title or id>` | `run` | Run a command (needs the app). |
| `zwei config list/get/set/schema` | `config_*` | Work with options. |
| `zwei pkg new/add/rm/enable/disable` | `pkg_*` | Manage packages. Removal unlinks local sources or returns a recovery path. |
| `zwei flow fmt/check/run <file>` | `flow_*` | Workflows. `flow_trace` shows block inputs and outputs until a private prompt or secret block runs. |
| `zwei doctor` | `doctor`, `status` | Check installation, permissions and errors. |
| none | `help_search`, `guide` | Search the bundled docs, or read this guide. |

Put assertions in `zwei eval`, for example:

```sh
zwei eval 'zwei.dev.test("greet", function() assert(zwei.opt.demo.greeting == "Hello") end)'
```

Then read `zwei log`.

## Conventions

- Keep code terse. Use short local names and `local x <const> = …`. Comment only where the code can't say it. Don't write docs or README files unless asked.
- Each package lives in one folder: `init.lua` returns the spec, and helpers are `require("<name>.util")`. Never call `zwei.package` from an installed package.
- Put user-facing constants in `options`, not in literals. Read them live.
- Prefix command titles with the package title (`"Demo: Greet"`) when they could collide. Use SF Symbols for icons.
- Gate on `needs`; don't fail at runtime. Let errors raise: an action's error shows as a toast with the package icon, and only bugs (errors with a file:line) go to Problems. Use `zwei.fail(msg)` or `error(msg, 0)` for messages meant for the user. Don't wrap `run` in pcall.
- Keep state in `zwei.store(ns)` and secrets in `zwei.store.secret`. Don't write files outside the config and data dirs unless the user asks.
- Don't edit the `zwei:settings` block, `.luarc.json`, or the types folder. Zwei regenerates them.
