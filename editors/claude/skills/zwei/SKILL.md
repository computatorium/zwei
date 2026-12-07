---
name: zwei
description: Write and debug Zwei launcher plugins, workflows and mini-apps in Lua (packages, commands, sources, options, menus, flows, ui/gfx views, kits). Use when the user mentions Zwei, ~/.config/zwei, a zwei package or plugin, a workflow in ~/.config/zwei/flows, or wants a launcher command, menu bar item or small app on macOS built with Zwei.
---

# Zwei plugins, workflows and mini-apps

Zwei is a macOS launcher whose engine embeds Lua 5.4. Everything users build is Lua. The full guide is `guide.md` in this folder, which is also written to `~/.config/zwei/AGENTS.md`. Read it before writing code. It covers the package spec, the API by module, mini-apps, workflows, kits, async rules and conventions.

## Look things up, don't guess

- Use the `zwei` MCP server when it's connected: `types_search` finds a function's signature, and `guide` and `runtime_read` show the docs and the builtin packages as examples.
- Without MCP, look in `~/.local/share/zwei/types/` (`llms.txt` for a summary, `zwei.lua`, `gfx.lua`, `zwei/flow.lua`, `options.lua`) and run `zwei config path`.

## Loop

1. Scaffold: `zwei pkg new <name>` (MCP `pkg_new`). This writes `~/.local/share/zwei/plugins/<name>/init.lua`, which returns a `zwei.Package` spec. For a quick personal command, add `zwei.command{...}` to `~/.config/zwei/init.lua` instead.
2. Edit the files. Keep code terse, gate on `needs`, put settings in `options`, and call `async` functions only inside a task.
3. Reload: `zwei reload` (MCP `reload`). Fix every reported error before going on.
4. Exercise it:
   - `zwei eval '<lua>'` (MCP `eval`; errors come back with a traceback)
   - `zwei query <text>` and `zwei run "<title>"` (MCP `query`, `commands`, `run`)
   - `zwei.dev.test(name, fn)` for assertions
5. Check: `zwei log` and `zwei doctor` (MCP `log`, `problems`, `doctor`).
6. Workflows (`~/.config/zwei/flows/<name>.lua`): `zwei flow fmt <file>`, then `zwei flow check <file>`, then `zwei flow run <file>` (MCP `flow_fmt`, `flow_check`, `flow_run`, and `flow_trace` to see block inputs and outputs until a private step runs). Keep the round-trip shape from the guide so the visual editor can open the file.
7. Repeat until reload is clean and the behaviour is verified. Then tell the user what you changed and how to trigger it, including any hotkey or command title.

## MCP tools (server `zwei`, started with `zwei mcp`)

These tools only read: `status`, `doctor`, `query`, `commands`, `config_list`, `config_get`, `config_schema`, `pkg_list`, `log`, `problems`, `flow_list`, `types_search`, `types_read`, `help_search`, `guide`, `runtime_read`.

These tools change state: `eval`, `run`, `config_set`, `config_unset`, `pkg_enable`, `pkg_disable`, `pkg_install`, `pkg_new`, `pkg_remove`, `reload`, `flow_fmt`, `flow_check`, `flow_run`, `flow_trace`. Checking a workflow executes its top-level Lua. Check only files you trust.

Resources: `zwei://guide`, `zwei://help/<page>`, `zwei://llms.txt`, `zwei://types/<file>`, `zwei://config/init.lua` (read-only), `zwei://flows/<file>`, `zwei://packages/<name>/<file>`, `zwei://runtime/<path>`.

## Rules

- Never edit the `zwei:settings` block in `init.lua`. Use `zwei config set <key> <value>`.
- Don't touch `.luarc.json`, the types folder, or files outside the Zwei config and data dirs unless asked.
- If the app isn't running, the tools fall back to a headless engine. UI, windows and hotkeys do nothing there, so say so instead of claiming they work.
