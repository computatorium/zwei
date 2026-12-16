---
icon: chevron.left.forwardslash.chevron.right
summary: Write init.lua, make a package, and find the API reference.
---
# Lua Guide

Zwei is configured and extended in Lua 5.4. Commands, sources, settings, menu bar items and workflows are all Lua tables and functions.

## init.lua

Zwei runs `~/.config/zwei/init.lua` at startup and on every reload. It may `require` other files in the same folder. Use it for personal settings and small commands:

```lua
zwei.opt.appearance.theme = "glass"

zwei.command { "Say Hello", icon = "symbol:hand.wave", run = function()
  zwei.toast("Hello")
end }
```

Run **Edit Config** (alias `ec`) to open it. After saving, run `zwei reload`: it prints script errors and exits 1 when there are any. Errors also show under [Problems](problems.md).

To open a folder from the launcher, put this command outside the settings block. Change the path to a folder you use, save, reload and search for **Open Projects**.

```lua
zwei.command {
  "Open Projects",
  icon = "symbol:folder",
  run = function() zwei.open("~/Projects") end,
}
```

## The settings block

Settings and `zwei config set` write to a fenced `zwei:settings` block in `init.lua`. Don't edit that block by hand. Code outside it wins over the block: a literal assignment such as `zwei.opt.x.y = 5` is edited in place by Settings, while a computed value links back to its line. See [Settings and init.lua](settings.md).

## Write a package

A package is a folder whose `init.lua` returns a table: its name, commands, sources, options, hotkeys, menu bar items and event handlers.

1. Run `zwei pkg new weather`, or **New Package…** in the launcher. It writes `~/.local/share/zwei/plugins/weather/init.lua` and a `.luarc.json` for your editor.
2. Change the greeting in the new file, save and run `zwei reload`. Run the package’s **Say Hello** command to see the new greeting.
3. Try it with `zwei query <text>`, `zwei run "<title>"` and `zwei eval '<lua>'`.

```lua
---@type zwei.Package
return {
  name = "weather", title = "Weather", icon = "symbol:cloud.sun",
  options = { { "city", "Berlin", title = "City" } },
  commands = {
    { "Weather: Show", run = function() zwei.toast(zwei.opt.weather.city) end },
  },
}
```

Keep code that waits (shell commands, HTTP, AppleScript) inside actions, sources and tasks; they already run as tasks. Use `needs` to gate a package or command on an app, CLI or permission instead of checking at run time. To work on a folder elsewhere, link it with `zwei pkg add ./folder`. **Browse Package Examples** and **View Builtin Source** show working packages. See [Packages](packages.md) and [Develop](develop.md).

## Status items, previews and workflows

### Status items

Use `zwei.bar.add{…}` or a package's `bar` field. See [Menu Bar](menubar.md).

### Previews

Use `zwei.preview.register{ext, run}` or set a `preview` on each item.

### Workflows in Lua

Write workflows in `~/.config/zwei/flows/` with `require "zwei.flow"`. Add your own block kinds with `flow.kind`. See [Workflows](workflows.md) and the [Block Reference](blocks.md).

## Where the API is

- [Lua API Reference](api.md): every `zwei.*` function, generated from the bundled type annotations.
- [Kit Reference](kits.md): typed actions for apps and command-line tools.
- `~/.local/share/zwei/types/` holds the same annotations for your editor; `zwei editor install <editor>` sets the editor up.
- `~/.config/zwei/AGENTS.md` is a short guide for coding agents. **Agents** can open one in your config folder; see [Agents](agents.md).
