# Zwei

Zwei is a keyboard launcher for macOS 26. A Rust engine embeds Lua 5.4. A Swift app (AppKit and SwiftUI with Liquid Glass) draws the UI. Lua packages provide launcher commands, views and workflows. This file is for agents working on Zwei itself. For writing plugins, read `editors/claude/AGENTS.md`, which ships to users as `~/.config/zwei/AGENTS.md`.

## Map

| Path | What |
| - | - |
| `crates/zwei-core/src/lib.rs` | `Core`: boot, reload, pump, `call(method, args)` dispatch, draw |
| `crates/zwei-core/src/api.rs` | `_zwei_native`, the natives behind the Lua library |
| `crates/zwei-core/src/engine/` | Sources, item index, views, query pipeline, ranking (`rank.rs` is pure) |
| `crates/zwei-core/src/options.rs` | Layered options: code > settings block in init.lua > theme > default |
| `crates/zwei-core/src/flow.rs` | Workflow files: parse and render graphs, preserve layout, and recognize computed settings that require editing Lua |
| `crates/zwei-core/src/packages.rs` | Installed packages under `<data>/plugins` (git or linked folder) |
| `crates/zwei-core/src/runtime.rs` | Embedded Lua, the module searcher, and type and guide materialisation at boot |
| `crates/zwei-core/src/runtime/agents.rs` | Agent guide in the config dir, `llms.txt`, LuaLS annotation search |
| `crates/zwei-core/src/ipc.rs` | Unix socket `<data>/zwei.sock`, newline-delimited JSON `{method, args}` |
| `crates/zwei-core/src/ffi.rs` | C ABI for the Swift app (main thread only) |
| `crates/zwei-core/build.rs` | Embeds `lua/**` (`FILES`) and `editors/**` (`EDITORS`) into the binary |
| `crates/zwei-cli/src/main.rs` | The `zwei` CLI. It talks to the app over IPC, or boots a headless `Core` |
| `crates/zwei-cli/src/install.rs` | Installing, updating and uninstalling the app |
| `crates/zwei-cli/src/mcp.rs` | `zwei mcp` (stdio MCP server) and MCP registration for `zwei editor install` |
| `app/Sources/Zwei/` | Swift UI: `Bridge.swift` (FFI), `HostOps.swift` (host calls from Lua), `Launcher`, `Settings`, `FlowEditor`, `Canvas`… |
| `lua/zwei/` | Lua library: `init.lua` (the `zwei` table, lazy modules), `pkg.lua`, `launcher.lua`, `view.lua`, `ui.lua`, `flow.lua`, `task.lua`, `kit/` |
| `lua/zwei/builtin/<name>/` | Builtin packages, each an `init.lua` returning a package spec |
| `lua/zwei/builtin/agents/` | Everything AI in the GUI: harness detection and launch, skill and MCP setup (via `zwei editor install`), and `ax` sessions, usage, runs and the menu bar item |
| `lua/zwei/builtin/develop/` | Code folders: config, packages, builtin source, `New Package…`, and "Open in ▸" (editors plus `agents.menu`) |
| `lua/zwei/scaffold.lua` | Template for `zwei pkg new` (`{name}`, `{title}`) |
| `lua/types/` | LuaLS annotations, written to `<data>/types` at boot |
| `editors/` | nvim, vscode, zed and claude (agent guide, skill) files, installed by `zwei editor install` |
| `scripts/bundle.sh` | Builds `dist/Zwei.app` with the CLI at `Contents/Helpers/zwei` |

## Data flow

- The Swift host calls `Core` through `ffi.rs`. Lua reaches the host through `_zwei_native.host(op, args)`, which `HostOps.swift` handles.
- The CLI and IPC go through `Core::call`. Methods the engine doesn't handle fall through to Lua `zwei._rpc[method]` (or `zwei._deferred` for async replies).
- Boot runs `runtime::install`, `api::install`, `canvas::install`, `require "zwei"`, then `zwei._boot()`. That loads builtins, installed packages and `init.lua`, then materialises types.

## Build, test, verify

```sh
cargo build --release
cargo test --release
find lua -name '*.lua' -exec luac -p {} +
swift build -c release --package-path app
scripts/bundle.sh
```

`bundle.sh` builds the full app into `dist/Zwei.app`.

- Run against a scratch engine: `ZWEI_CONFIG_DIR=/tmp/z/config ZWEI_DATA_DIR=/tmp/z/data target/release/zwei <cmd>`. With no app on that socket, the CLI boots headless.
- `ZWEI_RUNTIME=$PWD/lua` loads the Lua runtime from disk instead of the embedded copy, so Lua changes need no rebuild.
- Smoke check:
  - `zwei reload` (exit 1 on script errors)
  - `zwei eval '<lua>'`, `zwei query <text>`, `zwei doctor`
  - `zwei flow check <file>`
- MCP check: pipe JSON-RPC lines into `zwei mcp`: `initialize`, `tools/list`, then `tools/call` for `eval`.
- Never point tests at the real `~/.config/zwei` or `~/.local/share/zwei`. To test `zwei editor install`, set `HOME` to a scratch dir.

## Code style

- Keep code terse: short names, small functions, no ceremony. Lua uses `local x <const> = …`.
- Comment rarely. Keep a one-line `//!` module doc, and `///` only where the name doesn't say it.
- Don't add docs files, READMEs or changelogs unless asked. Don't add dependencies without need; `serde_json`, `mlua` and `clap` are there.
- User-facing text is plain and short. Errors say what to do.
- Lua API changes go in three places: `lua/zwei/*.lua`, `lua/types/*.lua` (the LuaLS annotations feed completion, `llms.txt` and the MCP `types_search`), and, when the shape changes, `editors/claude/AGENTS.md`.
- Keep the plugin guide under about 400 lines and derive it from the code and types.
