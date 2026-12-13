//! `zwei mcp`: a Model Context Protocol server on stdio, and registering it
//! with agent tools.
use crate::engine::Engine;
use serde_json::{json, Map, Value as JV};
use std::io::{BufRead, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::rc::Rc;
use std::time::{Duration, Instant, UNIX_EPOCH};
use zwei_core::{flow, ipc, packages, paths::Paths, runtime, Client, Core};

const VERSIONS: &[&str] = &[
    "2026-07-28",
    "2025-11-25",
    "2025-06-18",
    "2025-03-26",
    "2024-11-05",
];
const LEGACY: &str = "2025-11-25";
const VKEY: &str = "io.modelcontextprotocol/protocolVersion";

const INSTRUCTIONS: &str = "Zwei is a macOS launcher scripted in Lua 5.4. Before writing code, read the guide \
(`guide` tool or zwei://guide) and look functions up with `types_search`; don't guess signatures. Loop: pkg_new -> \
edit files -> reload -> problems -> eval/query/run -> log. Workflows: flow_fmt -> flow_check -> flow_run or flow_trace. \
Each tool says whether it changes state. When the Zwei app isn't running, calls go to a headless engine on the same \
files, where UI, windows and hotkeys do nothing.";

type R = Result<JV, String>;

struct Srv {
    e: Engine,
    stamp: u64,
}

impl std::ops::Deref for Srv {
    type Target = Engine;
    fn deref(&self) -> &Engine {
        &self.e
    }
}

impl std::ops::DerefMut for Srv {
    fn deref_mut(&mut self) -> &mut Engine {
        &mut self.e
    }
}

fn walk(dir: &Path, depth: usize, out: &mut Vec<PathBuf>) {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
    let mut list: Vec<PathBuf> = rd.flatten().map(|e| e.path()).collect();
    list.sort();
    for p in list {
        if p.file_name()
            .is_some_and(|n| n.to_string_lossy().starts_with('.'))
        {
            continue;
        }
        if p.is_dir() {
            if depth > 0 {
                walk(&p, depth - 1, out);
            }
        } else {
            out.push(p);
        }
    }
}

fn is_text(p: &Path) -> bool {
    matches!(
        p.extension().and_then(|e| e.to_str()),
        Some("lua" | "md" | "json" | "txt" | "toml")
    )
}

/// Changes whenever a Lua file under the config or packages dir changes.
fn stamp(paths: &Paths) -> u64 {
    let mut files = Vec::new();
    walk(&paths.config, 3, &mut files);
    walk(&paths.plugins, 3, &mut files);
    files
        .iter()
        .filter(|p| p.extension().is_some_and(|e| e == "lua"))
        .fold(files.len() as u64, |h, p| {
            let m = std::fs::metadata(p)
                .and_then(|m| m.modified())
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_nanos() as u64)
                .unwrap_or(0);
            h.wrapping_mul(31).wrapping_add(m)
        })
}

fn lua_str(s: &str) -> String {
    let mut eq = String::new();
    let tail = format!("{s}]");
    while tail.contains(&format!("]{eq}]")) {
        eq.push('=');
    }
    format!("[{eq}[\n{s}]{eq}]")
}

fn safe(rel: &str) -> bool {
    !rel.is_empty()
        && Path::new(rel)
            .components()
            .all(|c| matches!(c, Component::Normal(_)))
}

fn pretty(v: &JV) -> String {
    serde_json::to_string_pretty(v).unwrap_or_default()
}

fn arg<'a>(a: &'a JV, k: &str) -> &'a str {
    a.get(k).and_then(|v| v.as_str()).unwrap_or("")
}

fn need<'a>(a: &'a JV, k: &str) -> Result<&'a str, String> {
    Some(arg(a, k))
        .filter(|s| !s.is_empty())
        .ok_or_else(|| format!("missing `{k}`"))
}

fn num(a: &JV, k: &str, d: f64) -> f64 {
    a.get(k).and_then(|v| v.as_f64()).unwrap_or(d)
}

impl Srv {
    fn live(&self) -> bool {
        self.running()
    }

    fn engine(&self) -> &'static str {
        if self.live() {
            "app"
        } else {
            "headless"
        }
    }

    /// The headless engine, restarted when a Lua file under the config or packages dir changed.
    fn core(&mut self) -> Rc<Core> {
        let s = stamp(&self.paths);
        if s != self.stamp {
            self.close();
            self.stamp = s;
        }
        self.headless()
    }

    fn call(&mut self, method: &str, args: JV) -> R {
        if !self.live() {
            self.core();
        }
        self.rpc(method, args)
    }

    fn settle(&mut self, secs: f64) {
        let d = Duration::from_secs_f64(secs.clamp(0.0, 10.0));
        match (&self.core, self.live()) {
            (Some(c), false) => c.pump_for(d),
            _ => std::thread::sleep(d),
        }
    }

    /// Run Lua that returns a JSON string.
    fn lua_json(&mut self, code: &str) -> R {
        match self.call("eval", json!({ "code": code }))? {
            JV::String(s) => serde_json::from_str(&s).map_err(|e| format!("bad reply: {e}")),
            other => Ok(other),
        }
    }

    fn reload(&mut self) -> R {
        if self.live() {
            ipc::request(
                &self.paths,
                "reload",
                JV::Null,
                Some(Duration::from_secs(30)),
            )?;
        } else {
            self.close();
        }
        self.problems()
    }

    fn problems(&mut self) -> R {
        let st = self.call("status", JV::Null)?;
        Ok(json!({ "engine": self.engine(), "errors": st["errors"] }))
    }

    fn flow_path(&self, p: &str) -> PathBuf {
        let p = p.trim();
        if p.starts_with(['/', '~']) {
            return zwei_core::paths::expand(p);
        }
        let name = if p.ends_with(".lua") {
            p.to_string()
        } else {
            format!("{p}.lua")
        };
        self.paths.config.join("flows").join(name)
    }

    fn flows(&self, one: &str) -> Vec<PathBuf> {
        if !one.is_empty() {
            return vec![self.flow_path(one)];
        }
        let mut out = Vec::new();
        walk(&self.paths.config.join("flows"), 0, &mut out);
        out.retain(|p| p.extension().is_some_and(|e| e == "lua"));
        out
    }

    fn type_sources(&self) -> Vec<(String, String)> {
        let mut files = runtime::type_files();
        if let Ok(s) = std::fs::read_to_string(self.paths.types.join("options.lua")) {
            files.push(("options.lua".into(), s));
        }
        files
    }
}

fn read(p: &Path) -> Result<String, String> {
    std::fs::read_to_string(p).map_err(|e| format!("{}: {e}", p.display()))
}

fn ids(g: &JV) -> Vec<(String, String)> {
    g["nodes"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|n| {
            (
                n["id"].as_str().unwrap_or("?").to_string(),
                n["kind"].as_str().unwrap_or("?").to_string(),
            )
        })
        .collect()
}

const TRACE_START: &str = r#"
local N, fl = _zwei_native, require "zwei.flow"
local T = rawget(_G, "_zwei_mcp_trace")
if not T then
  T = { host = N.host, was = fl.tracing }
  _G._zwei_mcp_trace = T
end
T.events = {}
N.host = function(m, a, ...)
  if m == "flow.trace" and a.flow == P then T.events[#T.events + 1] = a end
  return T.host(m, a, ...)
end
fl.tracing = true
zwei._rpc["flow.run"] { path = P, input = INPUT }
return "0"
"#;

const TRACE_POLL: &str = r#"
local T = _zwei_mcp_trace
local open = 0
for _, e in ipairs(T.events) do
  if e.state == "run" then open = open + 1 else open = open - 1 end
end
return zwei.json.encode { n = #T.events, open = open }
"#;

const TRACE_END: &str = r#"
local T = _zwei_mcp_trace
if not T then return "[]" end
_zwei_native.host = T.host
require("zwei.flow").tracing = T.was
_G._zwei_mcp_trace = nil
return #T.events == 0 and "[]" or zwei.json.encode(T.events)
"#;

const COMMANDS: &str = r#"
local out = {}
for id, e in pairs(require("zwei.pkg").commands()) do
  local it = e.item
  if Q == "" or (id .. " " .. it.title):lower():find(Q, 1, true) then
    out[#out + 1] = { id = id, title = it.title, package = e.pkg.name, subtitle = it.subtitle,
                      disabled = it.disabled or nil, view = e.spec.view ~= nil or nil }
  end
end
table.sort(out, function(a, b) return a.id < b.id end)
return #out == 0 and "[]" or zwei.json.encode(out)
"#;

const EVAL: &str = r#"
local f, e = load("return " .. SRC, "=eval")
if not f then f, e = load(SRC, "=eval") end
if not f then error(e, 0) end
local r = table.pack(xpcall(f, debug.traceback))
if not r[1] then error(r[2], 0) end
return table.unpack(r, 2, r.n)
"#;

fn bind(code: &str, vars: &[(&str, String)]) -> String {
    let mut out = String::new();
    for (k, v) in vars {
        out.push_str(&format!("local {k} = {v}\n"));
    }
    out + code
}

fn tool(name: &str, title: &str, desc: &str, props: JV, req: &[&str], ro: bool, kill: bool) -> JV {
    json!({
        "name": name, "title": title, "description": desc,
        "inputSchema": { "type": "object", "properties": props, "required": req, "additionalProperties": false },
        "annotations": { "title": title, "readOnlyHint": ro, "destructiveHint": kill, "idempotentHint": ro, "openWorldHint": name == "flow_check" },
    })
}

/// Checks tool arguments against the tool's input schema; a null counts as absent.
fn check_args(schema: &JV, a: &JV) -> Result<(), String> {
    let a = a.as_object().ok_or("arguments must be an object")?;
    let props = &schema["properties"];
    for (k, v) in a.iter().filter(|(_, v)| !v.is_null()) {
        let Some(p) = props.get(k) else {
            let known: Vec<&str> = props
                .as_object()
                .into_iter()
                .flat_map(|o| o.keys().map(String::as_str))
                .collect();
            return Err(format!(
                "unknown argument `{k}`; expected {}",
                if known.is_empty() {
                    "none".into()
                } else {
                    known.join(", ")
                }
            ));
        };
        let ok = match p["type"].as_str() {
            Some("string") => v.is_string(),
            Some("number") => v.is_number(),
            Some("boolean") => v.is_boolean(),
            _ => true,
        };
        if !ok {
            return Err(format!(
                "`{k}` must be a {}",
                p["type"].as_str().unwrap_or("value")
            ));
        }
    }
    for k in schema["required"].as_array().into_iter().flatten() {
        let k = k.as_str().unwrap_or("");
        if a.get(k).is_none_or(JV::is_null) {
            return Err(format!("missing `{k}`"));
        }
    }
    Ok(())
}

fn tools() -> Vec<JV> {
    let s = |d: &str| json!({ "type": "string", "description": d });
    let n = |d: &str| json!({ "type": "number", "description": d });
    let none = json!({});
    vec![
        tool("status", "Status", "Read-only. Version, whether the app is running (otherwise a headless engine answers), source and item counts, Lua heap, host info, paths and script errors.", none.clone(), &[], true, false),
        tool("doctor", "Doctor", "Read-only. Health checks: app installed and running, CLI path, types and llms.txt written, agent guide current or edited, permissions the app reports, script errors.", none.clone(), &[], true, false),
        tool("query", "Query launcher", "Read-only. Search the launcher as if the user typed `text`. Returns ranked items with title, subtitle, badge and any disabled reason.", json!({ "text": s("search text, including prefixes such as `'` or `>`"), "limit": n("max items, default 12") }), &["text"], true, false),
        tool("commands", "List commands", "Read-only. Registered commands with id, title, package and disabled reason. `run` accepts the ids.", json!({ "filter": s("substring of id or title") }), &[], true, false),
        tool("run", "Run command", "Changes state: runs a command by id or exact title, as if the user picked it. Needs the running app; pass headless=true to run it in the headless engine (no UI).", json!({ "name": s("command id (pkg.slug) or title"), "args": { "description": "optional args passed to run(item, args)" }, "headless": { "type": "boolean" } }), &["name"], false, false),
        tool("eval", "Eval Lua", "Can change state (arbitrary Lua). Evaluates an expression or chunk in the app, or in a headless engine when the app isn't running. Returns the values (tables via zwei.inspect), or the error with a Lua traceback. Async calls need zwei.go(fn); `wait` keeps the engine running that many seconds (max 10) so tasks can finish; read their output with `log`.", json!({ "code": s("Lua expression or chunk"), "wait": n("seconds to let tasks run, default 0") }), &["code"], false, false),
        tool("config_list", "List options", "Read-only. Every option with key, value, origin (default/theme/settings/code), type and title, optionally limited to a key prefix such as `launcher.`.", json!({ "prefix": s("key prefix") }), &[], true, false),
        tool("config_get", "Get option", "Read-only. One option with its value, default, origin, type, choices and limits.", json!({ "key": s("option key, e.g. appearance.theme") }), &["key"], true, false),
        tool("config_set", "Set option", "Changes state: sets an option and saves it to the settings block in init.lua. `value` is any JSON value of the option's type. If origin is `code`, init.lua code still overrides it.", json!({ "key": s("option key"), "value": { "description": "new value (JSON)" } }), &["key", "value"], false, false),
        tool("config_unset", "Reset option", "Changes state: restores an option's default and saves.", json!({ "key": s("option key") }), &["key"], false, false),
        tool("config_schema", "Options schema", "Read-only. The settings schema (pages, groups, option definitions with types and choices). Pass a key prefix to keep it short.", json!({ "prefix": s("key prefix") }), &[], true, false),
        tool("pkg_list", "List packages", "Read-only. Builtin and installed packages: enabled, unavailable reason, command count, and for installed ones path, source and whether linked.", none.clone(), &[], true, false),
        tool("pkg_enable", "Enable package", "Changes state: enables a package (saved in packages.disabled) and reloads.", json!({ "name": s("package name") }), &["name"], false, false),
        tool("pkg_disable", "Disable package", "Changes state: disables a package (saved in packages.disabled) and reloads.", json!({ "name": s("package name") }), &["name"], false, false),
        tool("pkg_install", "Install package", "Changes state: installs a package from user/repo or a git URL, or links a local folder, then reloads. Downloads with git.", json!({ "source": s("user/repo, git URL, or folder path") }), &["source"], false, false),
        tool("pkg_new", "Scaffold package", "Changes state: creates <data>/plugins/<name>/init.lua (a package with an option and a command) plus .luarc.json, reloads, and returns the path and the file. Edit that file, then call reload.", json!({ "name": s("package name (lowercase, underscores)") }), &["name"], false, false),
        tool("pkg_remove", "Remove package", "Changes state, destructive: deletes an installed package's folder (a linked folder is only unlinked) and reloads.", json!({ "name": s("package name") }), &["name"], false, true),
        tool("reload", "Reload", "Changes state: reloads init.lua, packages and workflows, then returns the script errors (empty when clean).", none.clone(), &[], false, false),
        tool("log", "Read log", "Read-only. The last lines of the Zwei log (print/zwei.log output, errors, reloads).", json!({ "lines": n("default 80"), "grep": s("only lines containing this") }), &[], true, false),
        tool("problems", "Script errors", "Read-only. Script errors collected since the last reload, each as `origin: message` with a traceback.", none.clone(), &[], true, false),
        tool("flow_list", "List workflows", "Read-only. Workflow files in <config>/flows with name, path, node and wire counts.", none.clone(), &[], true, false),
        tool("flow_check", "Check workflows", "Executes the top-level Lua in each selected workflow and can change state. Check only trusted workflows. Reports Lua errors, invalid nodes or connections, and formatting problems.", json!({ "path": s("file path or name in <config>/flows; all when omitted") }), &[], false, true),
        tool("flow_fmt", "Format workflows", "Changes state unless write=false: rewrites workflow files in the canonical form the visual editor writes. With write=false, returns each file's formatted source instead.", json!({ "path": s("file path or name; all when omitted"), "write": { "type": "boolean", "description": "default true" } }), &[], false, false),
        tool("flow_run", "Run workflow", "Changes state: fires every trigger of a workflow with an optional input, as if triggered, runs its actions and waits for them. Returns the result, the run error, and `running` if it did not finish within `wait`.", json!({ "path": s("file path or name"), "input": { "description": "value passed to the first nodes" }, "wait": n("most seconds to wait for it to finish, default 30") }), &["path"], false, false),
        tool("flow_trace", "Trace workflow", "Changes state (runs the workflow): runs it like flow_run and returns each node's run/done/error event with node id, kind and value. Stops when idle or after `timeout` seconds.", json!({ "path": s("file path or name"), "input": { "description": "value passed to the first nodes" }, "timeout": n("seconds, default 5") }), &["path"], false, false),
        tool("types_search", "Search API", "Read-only. Searches the LuaLS annotations (zwei.lua, gfx.lua, bar.lua, kit.lua, zwei/flow.lua, zwei/designer.lua, options.lua). Returns signatures with file:line and the annotation block. Every word must match.", json!({ "query": s("e.g. `toast`, `fs read`, `Package`, `gfx text`"), "limit": n("default 10") }), &["query"], true, false),
        tool("types_read", "Read types", "Read-only. Reads a LuaLS type file (zwei.lua, gfx.lua, bar.lua, kit.lua, zwei/flow.lua, zwei/designer.lua, options.lua) or llms.txt. Without `file`, lists them.", json!({ "file": s("file name") }), &[], true, false),
        tool("guide", "Plugin guide", "Read-only. The plugin-author guide (AGENTS.md). Covers the package spec, API, mini-apps, workflows, kits, async rules, testing and conventions. `section` returns the `##` sections whose heading contains it.", json!({ "section": s("heading substring, e.g. Workflows") }), &[], true, false),
        tool("help_search", "Search help", "Read-only. Full-text search over Zwei's documentation: the Lua guide, API reference, kit and flow catalogues bundled in the app, plus the plugin guide. Returns the matching sections; every word must match.", json!({ "query": s("e.g. `menu bar`, `kit music`, `flow shell`"), "limit": n("default 5") }), &["query"], true, false),
        tool("runtime_read", "Read runtime", "Read-only. Reads the Lua runtime embedded in Zwei, including builtin packages as examples (zwei/builtin/pomodoro/init.lua) and kits (zwei/kit/init.lua). A prefix or no path lists files.", json!({ "path": s("file path or prefix") }), &[], true, false),
    ]
}

impl Srv {
    fn tool(&mut self, name: &str, a: &JV) -> Result<String, String> {
        let out: JV = match name {
            "status" => {
                let mut st = self.call("status", JV::Null)?;
                st["engine"] = json!(self.engine());
                st
            }
            "doctor" => self.doctor()?,
            "query" => {
                let limit = num(a, "limit", 12.0) as u64;
                let r = self.call("query", json!({ "text": arg(a, "text"), "limit": limit }))?;
                let items: Vec<JV> = r["items"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|i| {
                        let mut o = Map::new();
                        for k in ["title", "subtitle", "badge", "section", "disabled", "id"] {
                            if let Some(v) = i.get(k).filter(|v| !v.is_null() && *v != "") {
                                o.insert(k.into(), v.clone());
                            }
                        }
                        JV::Object(o)
                    })
                    .collect();
                json!({ "engine": self.engine(), "total": r["total"], "items": items })
            }
            "commands" => {
                let q = lua_str(&arg(a, "filter").to_lowercase());
                self.lua_json(&bind(COMMANDS, &[("Q", q)]))?
            }
            "run" => {
                let n = need(a, "name")?;
                let args = json!({ "name": n, "args": a.get("args") });
                if !self.live() && a.get("headless") != Some(&JV::Bool(true)) {
                    return Err("Zwei isn't running. Start it with `zwei app start`, or pass headless=true to run the command in a headless engine without UI.".into());
                }
                self.call("run", args)?;
                self.settle(0.3);
                json!({ "ran": n, "engine": self.engine() })
            }
            "eval" => {
                let code = need(a, "code")?;
                let src = lua_str(code);
                let v = self
                    .call("eval", json!({ "code": bind(EVAL, &[("SRC", src)]) }))
                    .map_err(|e| {
                        let e = e.strip_prefix("runtime error: ").unwrap_or(&e);
                        let cut = e
                            .find("\n\t[C]: in function 'xpcall'")
                            .or_else(|| e.find("\nstack traceback:"))
                            .unwrap_or(e.len());
                        e[..cut].to_string()
                    })?;
                let wait = num(a, "wait", 0.0);
                if wait > 0.0 {
                    self.settle(wait);
                }
                return Ok(match v {
                    JV::String(s) => s,
                    JV::Null => "nil".into(),
                    other => pretty(&other),
                });
            }
            "config_list" => {
                let schema = self.call("config.schema", JV::Null)?;
                let p = arg(a, "prefix");
                let mut rows = Vec::new();
                for page in schema["pages"].as_array().into_iter().flatten() {
                    for o in page["options"].as_array().into_iter().flatten() {
                        if o["key"].as_str().is_some_and(|k| k.starts_with(p)) {
                            rows.push(json!({ "key": o["key"], "value": o["value"], "origin": o["origin"], "type": o["type"], "title": o["title"] }));
                        }
                    }
                }
                JV::Array(rows)
            }
            "config_get" => self.call("config.get", json!({ "key": need(a, "key")? }))?,
            "config_set" => {
                let v = a.get("value").cloned().ok_or("missing `value`")?;
                self.call("config.set", json!({ "key": need(a, "key")?, "value": v }))?
            }
            "config_unset" => self.call("config.unset", json!({ "key": need(a, "key")? }))?,
            "config_schema" => {
                let mut schema = self.call("config.schema", JV::Null)?;
                let p = arg(a, "prefix");
                if !p.is_empty() {
                    if let Some(pages) = schema["pages"].as_array_mut() {
                        for page in pages.iter_mut() {
                            if let Some(opts) = page["options"].as_array_mut() {
                                opts.retain(|o| {
                                    o["key"].as_str().is_some_and(|k| k.starts_with(p))
                                });
                            }
                        }
                        pages.retain(|pg| pg["options"].as_array().is_some_and(|o| !o.is_empty()));
                    }
                }
                schema
            }
            "pkg_list" => {
                let mut list = self.call("packages", JV::Null)?;
                let disk = packages::list(&self.paths);
                for p in list.as_array_mut().into_iter().flatten() {
                    let installed = p["install_name"]
                        .as_str()
                        .unwrap_or_else(|| p["name"].as_str().unwrap_or_default());
                    if let Some(d) = disk
                        .as_array()
                        .into_iter()
                        .flatten()
                        .find(|d| d["name"] == installed)
                    {
                        for k in ["path", "source", "rev", "linked"] {
                            p[k] = d[k].clone();
                        }
                    }
                }
                list
            }
            "pkg_enable" | "pkg_disable" => {
                let m = if name == "pkg_enable" {
                    "packages.enable"
                } else {
                    "packages.disable"
                };
                let r = self.call(m, json!({ "name": need(a, "name")? }))?;
                // The app reloads before it answers the next request; headless restarts.
                if !self.live() {
                    self.close();
                }
                json!({ "result": r, "reload": self.problems()? })
            }
            "pkg_install" => {
                let r = packages::install(&self.paths, need(a, "source")?)?;
                json!({ "installed": r, "reload": self.reload()? })
            }
            "pkg_remove" => {
                let name = need(a, "name")?;
                let catalog = if packages::is_installed(&self.paths, name)? {
                    JV::Null
                } else {
                    self.call("packages", JV::Null)?
                };
                let id = packages::installed_alias(&catalog, name).unwrap_or(name);
                let r = packages::remove(&self.paths, id)?;
                json!({ "removed": r, "reload": self.reload()? })
            }
            "pkg_new" => {
                runtime::materialize(&self.paths, "");
                let r = packages::scaffold(&self.paths, need(a, "name")?)?;
                let dir = PathBuf::from(r["path"].as_str().unwrap_or(""));
                let init = read(&dir.join("init.lua"))?;
                let rl = self.reload()?;
                return Ok(format!(
                    "Created {}\nreload: {}\n\n--- init.lua ---\n{init}",
                    dir.join("init.lua").display(),
                    pretty(&rl)
                ));
            }
            "reload" => self.reload()?,
            "log" => return self.log(a),
            "problems" => self.problems()?,
            "flow_list" => {
                let rows: Vec<JV> = self
                    .flows("")
                    .iter()
                    .map(|p| {
                        let g = flow::parse(&std::fs::read_to_string(p).unwrap_or_default());
                        json!({
                            "path": p, "name": g["meta"]["name"],
                            "nodes": g["nodes"].as_array().map_or(0, |a| a.len()),
                            "wires": g["wires"].as_array().map_or(0, |a| a.len()),
                        })
                    })
                    .collect();
                JV::Array(rows)
            }
            "flow_check" => {
                let mut rows = Vec::new();
                for p in self.flows(arg(a, "path")) {
                    rows.push(self.check(&p)?);
                }
                JV::Array(rows)
            }
            "flow_fmt" => {
                let write = a.get("write") != Some(&JV::Bool(false));
                let mut rows = Vec::new();
                for p in self.flows(arg(a, "path")) {
                    let src = read(&p)?;
                    let out =
                        flow::format(&src).map_err(|err| format!("{}: {err}", p.display()))?;
                    if !write {
                        rows.push(json!({ "path": p, "source": out }));
                        continue;
                    }
                    let changed = out != src;
                    if changed {
                        zwei_core::writer::atomic(&p, out.as_bytes()).map_err(|e| e.to_string())?;
                    }
                    rows.push(json!({ "path": p, "changed": changed }));
                }
                JV::Array(rows)
            }
            "flow_run" => {
                let p = self.flow_path(need(a, "path")?);
                read(&p)?;
                let p = p
                    .canonicalize()
                    .map_err(|e| format!("{}: {e}", p.display()))?;
                self.call("flow.run", json!({ "path": p, "input": a.get("input") }))?;
                let end = Instant::now()
                    + Duration::from_secs_f64(num(a, "wait", 30.0).clamp(0.0, 120.0));
                let busy = |s: &mut Self| {
                    Ok::<_, String>(s.call("flow.busy", JV::Null)?.as_u64().unwrap_or(0) > 0)
                };
                while busy(self)? && Instant::now() < end {
                    self.settle(0.05);
                }
                let running = busy(self)?;
                let error = self.call("flow.run_error", json!({ "path": p }))?;
                let result = self.call("flow.result", json!({ "path": p }))?;
                let st = self.call("status", JV::Null)?;
                json!({ "ran": p, "engine": self.engine(), "running": running, "result": result,
                        "error": error, "errors": st["errors"] })
            }
            "flow_trace" => self.trace(a)?,
            "types_search" => {
                let all = runtime::entries(&self.type_sources());
                let hits = runtime::search(&all, need(a, "query")?, num(a, "limit", 10.0) as usize);
                if hits.is_empty() {
                    return Ok("no matches; try one word, e.g. a function or class name".into());
                }
                let mut out = String::new();
                for e in hits {
                    out.push_str(&format!("{}\n  {}:{}\n", e.sig, e.file, e.line));
                    for d in e.doc.iter().take(30) {
                        out.push_str(&format!("  {d}\n"));
                    }
                    out.push('\n');
                }
                return Ok(out);
            }
            "types_read" => {
                let f = arg(a, "file");
                if f == "llms.txt" {
                    return Ok(runtime::llms());
                }
                let files = self.type_sources();
                if let Some((_, s)) = files
                    .iter()
                    .find(|(n, _)| n == f || n.ends_with(&format!("/{f}")))
                {
                    return Ok(s.clone());
                }
                let mut names: Vec<String> = files
                    .iter()
                    .map(|(n, s)| format!("{n} ({} lines)", s.lines().count()))
                    .collect();
                names.push("llms.txt".into());
                let head = if f.is_empty() {
                    String::new()
                } else {
                    format!("no type file `{f}`; files:\n")
                };
                return Ok(head + &names.join("\n"));
            }
            "guide" => return Ok(section(runtime::guide(), arg(a, "section"))),
            "help_search" => {
                return self.help_search(need(a, "query")?, (num(a, "limit", 5.0) as usize).max(1))
            }
            "runtime_read" => {
                let p = arg(a, "path");
                if !p.is_empty() {
                    if let Some(s) = runtime::file(p) {
                        return Ok(s.into_owned());
                    }
                }
                let names: Vec<&str> = runtime::runtime_files()
                    .into_iter()
                    .filter(|n| n.starts_with(p) && !n.starts_with("types/"))
                    .collect();
                if names.is_empty() {
                    return Err(format!("no runtime file `{p}`"));
                }
                return Ok(names.join("\n"));
            }
            other => return Err(format!("unknown tool `{other}`")),
        };
        Ok(match out {
            JV::String(s) => s,
            v => pretty(&v),
        })
    }

    fn check(&mut self, p: &Path) -> R {
        let src = read(p)?;
        let found = self.call("flow.check", json!({ "path": p }))?;
        let mut problems: Vec<String> = found
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|v| v.as_str().map(String::from))
            .collect();
        let (nodes, wires, problem) = flow::lint(&src, "the `flow_fmt` tool");
        problems.extend(problem);
        Ok(
            json!({ "path": p, "ok": problems.is_empty(), "problems": problems, "nodes": nodes, "wires": wires }),
        )
    }

    fn trace(&mut self, a: &JV) -> R {
        let p = self.flow_path(need(a, "path")?);
        let names = ids(&flow::parse(&read(&p)?));
        let input = serde_json::to_string(a.get("input").unwrap_or(&JV::Null)).unwrap_or_default();
        let vars = [
            ("P", lua_str(&p.to_string_lossy())),
            ("INPUT", format!("zwei.json.decode({})", lua_str(&input))),
        ];
        let start = Instant::now();
        let limit = Duration::from_secs_f64(num(a, "timeout", 5.0).clamp(0.2, 60.0));
        let res = self.lua_json(&bind(TRACE_START, &vars));
        let mut last = (u64::MAX, 0);
        while res.is_ok() && start.elapsed() < limit {
            self.settle(0.15);
            let Ok(v) = self.lua_json(TRACE_POLL) else {
                break;
            };
            let now = (
                v["n"].as_u64().unwrap_or(0),
                v["open"].as_i64().unwrap_or(0),
            );
            if now == last && now.1 <= 0 && now.0 > 0 {
                break;
            }
            last = now;
        }
        let events = self.lua_json(TRACE_END)?;
        res?;
        let rows: Vec<JV> = events
            .as_array()
            .into_iter()
            .flatten()
            .map(|e| {
                let i = e["node"].as_u64().unwrap_or(0) as usize;
                let (id, kind) = names.get(i.wrapping_sub(1)).cloned().unwrap_or_default();
                json!({ "node": id, "kind": kind, "state": e["state"], "value": e["value"] })
            })
            .collect();
        let st = self.call("status", JV::Null)?;
        Ok(json!({ "path": p, "engine": self.engine(), "events": rows, "errors": st["errors"] }))
    }

    fn log(&mut self, a: &JV) -> Result<String, String> {
        let mut lines: Vec<String> = Vec::new();
        if self.live() {
            if let Ok(v) = self.call("log", JV::Null) {
                lines = v
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|l| match l {
                        JV::String(s) => s.clone(),
                        o => o.to_string(),
                    })
                    .collect();
            }
        } else {
            if let Ok(s) = std::fs::read_to_string(&self.paths.log) {
                lines.extend(s.lines().map(String::from));
            } else if let Ok(v) = self.core().call(Client::Remote, "log", JV::Null) {
                lines.extend(v.into_json().as_array().into_iter().flatten().map(|l| {
                    l.as_str()
                        .map(String::from)
                        .unwrap_or_else(|| l.to_string())
                }));
            }
        }
        let g = arg(a, "grep");
        lines.retain(|l| g.is_empty() || l.contains(g));
        let n = num(a, "lines", 80.0) as usize;
        let skip = lines.len().saturating_sub(n);
        Ok(lines[skip..].join("\n"))
    }

    fn doctor(&mut self) -> R {
        let live = self.live();
        let st = self.call("status", JV::Null)?;
        let p = &self.paths;
        let guide = match std::fs::read_to_string(p.config.join("AGENTS.md")) {
            Ok(s) if runtime::pristine(&s) => "current",
            Ok(_) => "edited by you; Zwei no longer updates it",
            Err(_) => "missing (written at the next start)",
        };
        let errors = st["errors"].as_array().map_or(0, |e| e.len());
        let checks = json!([
            { "check": "app installed", "ok": crate::install::app_path().is_some(), "detail": crate::install::app_path() },
            { "check": "app running", "ok": live, "detail": if live { "tools talk to the app" } else { "tools use a headless engine" } },
            { "check": "cli", "ok": true, "detail": exe() },
            { "check": "types", "ok": p.types.join("zwei.lua").exists(), "detail": p.types },
            { "check": "llms.txt", "ok": p.types.join("llms.txt").exists(), "detail": p.types.join("llms.txt") },
            { "check": "agent guide", "ok": guide == "current", "detail": format!("{} ({guide})", p.config.join("AGENTS.md").display()) },
            { "check": "script errors", "ok": errors == 0, "detail": st["errors"] },
        ]);
        Ok(json!({ "version": st["version"], "checks": checks, "host": st["host"] }))
    }

    fn help_call(&mut self, method: &str, args: JV) -> R {
        match self.call(method, args.clone()) {
            Ok(value) => Ok(value),
            Err(_) => {
                self.call("eval", json!({ "code": "require('zwei.help') and true" }))?;
                self.call(method, args)
            }
        }
    }

    fn help_search(&mut self, query: &str, limit: usize) -> Result<String, String> {
        let hits = self.help_call("help.search", json!({ "query": query, "limit": limit }))?;
        let mut sections = hits
            .as_array()
            .into_iter()
            .flatten()
            .map(|hit| {
                let page = arg(hit, "page");
                let anchor = arg(hit, "anchor");
                let uri = if anchor.is_empty() {
                    format!("zwei://help/{page}")
                } else {
                    format!("zwei://help/{page}#{anchor}")
                };
                let title = arg(hit, "title");
                let body: String = arg(hit, "md").chars().take(2000).collect();
                format!("## {title}\n{uri}\n\n{body}")
            })
            .collect::<Vec<_>>();
        let words: Vec<String> = query
            .to_lowercase()
            .split_whitespace()
            .map(String::from)
            .collect();
        if !words.is_empty() {
            for part in runtime::guide().split("\n## ") {
                let text = part.to_lowercase();
                if words.iter().all(|word| text.contains(word)) {
                    let body: String = part.chars().take(2000).collect();
                    sections.push(format!(
                        "[AGENTS.md] ## {}",
                        body.trim_start_matches('#').trim_start()
                    ));
                }
            }
        }
        if sections.is_empty() {
            return Ok(
                "no matching help section; try fewer words, or types_search for a signature".into(),
            );
        }
        sections.truncate(limit);
        Ok(sections.join("\n\n---\n\n"))
    }

    fn resources(&mut self) -> Vec<JV> {
        let r = |uri: String, name: String, mime: &str, desc: &str| json!({ "uri": uri, "name": name, "mimeType": mime, "description": desc });
        let mut out = vec![
            r(
                "zwei://guide".into(),
                "AGENTS.md".into(),
                "text/markdown",
                "Guide for agents writing Zwei plugins, workflows and mini-apps",
            ),
            r(
                "zwei://llms.txt".into(),
                "llms.txt".into(),
                "text/plain",
                "Compact signatures of the whole Lua API",
            ),
        ];
        for (n, _) in self.type_sources() {
            out.push(r(
                format!("zwei://types/{n}"),
                n.clone(),
                "text/x-lua",
                "LuaLS type definitions",
            ));
        }
        if let Ok(JV::Array(pages)) = self.help_call("help.pages", JV::Null) {
            for page in &pages {
                out.push(r(
                    format!("zwei://help/{}", arg(page, "id")),
                    arg(page, "title").into(),
                    "text/markdown",
                    arg(page, "summary"),
                ));
            }
        }
        let mut cfg = Vec::new();
        walk(&self.paths.config, 0, &mut cfg);
        for f in cfg
            .iter()
            .filter(|f| f.extension().is_some_and(|e| e == "lua"))
        {
            let n = f.file_name().unwrap().to_string_lossy();
            out.push(r(
                format!("zwei://config/{n}"),
                n.to_string(),
                "text/x-lua",
                "User config (read-only here)",
            ));
        }
        for f in self.flows("") {
            let n = f.file_name().unwrap().to_string_lossy();
            out.push(r(
                format!("zwei://flows/{n}"),
                n.to_string(),
                "text/x-lua",
                "Workflow",
            ));
        }
        let mut pk = Vec::new();
        walk(&self.paths.plugins, 3, &mut pk);
        for f in pk.iter().filter(|f| is_text(f)).take(300) {
            if let Ok(rel) = f.strip_prefix(&self.paths.plugins) {
                let rel = rel.to_string_lossy();
                out.push(r(
                    format!("zwei://packages/{rel}"),
                    rel.to_string(),
                    if rel.ends_with(".lua") {
                        "text/x-lua"
                    } else {
                        "text/plain"
                    },
                    "Installed package file",
                ));
            }
        }
        out
    }

    fn resource(&mut self, uri: &str) -> Result<(String, &'static str), String> {
        let rest = uri.strip_prefix("zwei://").ok_or("not a zwei:// URI")?;
        let (kind, rel) = rest.split_once('/').unwrap_or((rest, ""));
        let file = |base: &Path| -> Result<String, String> {
            if !safe(rel) {
                return Err(format!("bad path in {uri}"));
            }
            read(&base.join(rel))
        };
        Ok(match kind {
            "guide" => (runtime::guide().to_string(), "text/markdown"),
            "help" if rel == "AGENTS.md" => (runtime::guide().to_string(), "text/markdown"),
            "help" => {
                let (name, anchor) = rel.split_once('#').unwrap_or((rel, ""));
                let pages = self.help_call("help.pages", JV::Null)?;
                let page = pages
                    .as_array()
                    .into_iter()
                    .flatten()
                    .find(|p| {
                        arg(p, "id") == name
                            || arg(p, "file").strip_prefix("zwei/help/") == Some(name)
                    })
                    .ok_or_else(|| format!("no help page {name}"))?;
                let id = arg(page, "id");
                let text = if id == "cli" {
                    crate::cli_markdown()
                } else {
                    let data = self.help_call("help.page", json!({ "id": id }))?;
                    arg(&data, "text").to_string()
                };
                if anchor.is_empty() {
                    (text, "text/markdown")
                } else {
                    let section = crate::section(&text, anchor)
                        .ok_or_else(|| format!("no section {anchor} in {name}"))?;
                    (section, "text/markdown")
                }
            }
            "llms.txt" => (runtime::llms(), "text/plain"),
            "types" => (
                self.type_sources()
                    .into_iter()
                    .find(|(n, _)| n == rel)
                    .map(|(_, s)| s)
                    .ok_or_else(|| format!("no type file {rel}"))?,
                "text/x-lua",
            ),
            "config" => (file(&self.paths.config)?, "text/x-lua"),
            "flows" => (file(&self.paths.config.join("flows"))?, "text/x-lua"),
            "packages" => (file(&self.paths.plugins)?, "text/plain"),
            "runtime" => (
                runtime::file(rel)
                    .map(|s| s.into_owned())
                    .ok_or_else(|| format!("no runtime file {rel}"))?,
                "text/x-lua",
            ),
            _ => return Err(format!("unknown resource {uri}")),
        })
    }
}

fn section(doc: &str, want: &str) -> String {
    if want.is_empty() {
        return doc.to_string();
    }
    let w = want.to_lowercase();
    let parts: Vec<String> = doc
        .split("\n## ")
        .skip(1)
        .filter(|s| {
            s.lines()
                .next()
                .is_some_and(|h| h.to_lowercase().contains(&w))
        })
        .map(|s| format!("## {s}"))
        .collect();
    if parts.is_empty() {
        let heads: Vec<&str> = doc
            .split("\n## ")
            .skip(1)
            .filter_map(|s| s.lines().next())
            .collect();
        return format!(
            "no section matching `{want}`; sections: {}",
            heads.join(", ")
        );
    }
    parts.join("\n")
}

fn prompts() -> JV {
    let p = |name: &str, desc: &str| json!({ "name": name, "description": desc, "arguments": [{ "name": "idea", "description": "what it should do", "required": true }] });
    json!([
        p(
            "new_package",
            "Build a Zwei package (commands, sources, options) and verify it"
        ),
        p(
            "new_workflow",
            "Build a Zwei workflow file and verify it round-trips and runs"
        ),
        p(
            "new_miniapp",
            "Build a Zwei mini-app view (ui tree or gfx canvas) inside a package"
        ),
    ])
}

fn prompt(name: &str, idea: &str) -> Result<JV, String> {
    let task = match name {
        "new_package" => format!("Build a Zwei package that does this: {idea}\n\nRead the `guide` tool (sections: A package, Core API, Async rules, Conventions). Look up every API you use with `types_search`. Then scaffold with `pkg_new`, edit the init.lua it returns, call `reload` until there are no errors, check the commands with `commands` and `query`, exercise the logic with `eval`, and read `log`. Finish by saying what you built and how to trigger it."),
        "new_workflow" => format!("Build a Zwei workflow that does this: {idea}\n\nRead `guide` section Workflows and keep its round-trip shape. Write <config>/flows/<name>.lua, then run `flow_fmt`, `flow_check` (fix every problem), and `flow_trace` to confirm each node's output. Finish by saying how it is triggered."),
        "new_miniapp" => format!("Build a Zwei mini-app that does this: {idea}\n\nRead `guide` section Mini-apps, and look at `runtime_read` zwei/builtin/pomodoro/init.lua or zwei/scaffold.lua for patterns. Scaffold a package with `pkg_new`, add the view as a command's `view`, keep state on `self`, never yield in ui/draw, `reload` until clean, and check with `eval`/`log`."),
        other => return Err(format!("unknown prompt `{other}`")),
    };
    Ok(
        json!({ "description": name, "messages": [{ "role": "user", "content": { "type": "text", "text": task } }] }),
    )
}

fn error(id: &JV, code: i64, msg: &str, data: Option<JV>) -> JV {
    let mut e = json!({ "code": code, "message": msg });
    if let Some(d) = data {
        e["data"] = d;
    }
    json!({ "jsonrpc": "2.0", "id": id, "error": e })
}

impl Srv {
    fn handle(&mut self, m: &JV) -> Option<JV> {
        let id = m.get("id").cloned();
        let Some(method) = m.get("method").and_then(JV::as_str) else {
            // A reply from the client carries `result` or `error` and needs no answer.
            let reply = m.get("result").is_some() || m.get("error").is_some();
            return id
                .filter(|_| !reply)
                .map(|id| error(&id, -32600, "invalid request: missing method", None));
        };
        let id = id?;
        let p = m.get("params").cloned().unwrap_or_else(|| json!({}));
        let modern = p["_meta"][VKEY].as_str();
        if let Some(v) = modern {
            if !VERSIONS.contains(&v) {
                return Some(error(
                    &id,
                    -32022,
                    "Unsupported protocol version",
                    Some(json!({ "supported": VERSIONS, "requested": v })),
                ));
            }
        }
        let caps = json!({ "tools": {}, "resources": {}, "prompts": {} });
        let info = json!({ "name": "zwei", "title": "Zwei", "version": zwei_core::VERSION });
        let res: Result<JV, (i64, String)> = match method {
            "initialize" => {
                let want = p["protocolVersion"].as_str().unwrap_or(LEGACY);
                let v = if VERSIONS[1..].contains(&want) {
                    want
                } else {
                    LEGACY
                };
                Ok(
                    json!({ "protocolVersion": v, "capabilities": caps, "serverInfo": info, "instructions": INSTRUCTIONS }),
                )
            }
            "server/discover" => Ok(json!({
                "supportedVersions": VERSIONS, "capabilities": caps,
                "_meta": { "io.modelcontextprotocol/serverInfo": info }, "instructions": INSTRUCTIONS,
            })),
            "ping" | "logging/setLevel" => Ok(json!({})),
            "tools/list" => Ok(json!({ "tools": tools() })),
            "tools/call" => {
                let name = p["name"].as_str().unwrap_or("");
                let args = match p.get("arguments") {
                    None | Some(JV::Null) => json!({}),
                    Some(a) => a.clone(),
                };
                match tools().iter().find(|t| t["name"] == name) {
                    None => Err((-32602, format!("unknown tool `{name}`"))),
                    Some(t) => match check_args(&t["inputSchema"], &args) {
                        Err(e) => Err((-32602, format!("{name}: {e}"))),
                        Ok(()) => {
                            let (text, bad) = match self.tool(name, &args) {
                                Ok(t) => (t, false),
                                Err(e) => (e, true),
                            };
                            Ok(
                                json!({ "content": [{ "type": "text", "text": text }], "isError": bad }),
                            )
                        }
                    },
                }
            }
            "resources/list" => Ok(json!({ "resources": self.resources() })),
            "resources/templates/list" => Ok(json!({ "resourceTemplates": [
                { "uriTemplate": "zwei://runtime/{path}", "name": "runtime", "mimeType": "text/x-lua", "description": "Embedded Lua runtime and builtin packages, e.g. zwei/builtin/pomodoro/init.lua" },
                { "uriTemplate": "zwei://packages/{name}/{path}", "name": "package file", "mimeType": "text/plain", "description": "File in an installed package" },
                { "uriTemplate": "zwei://flows/{file}", "name": "workflow", "mimeType": "text/x-lua", "description": "Workflow file" },
            ] })),
            "resources/read" => {
                let uri = p["uri"].as_str().unwrap_or("");
                match self.resource(uri) {
                    Ok((text, mime)) => {
                        Ok(json!({ "contents": [{ "uri": uri, "mimeType": mime, "text": text }] }))
                    }
                    Err(e) => Err((-32002, e)),
                }
            }
            "prompts/list" => Ok(json!({ "prompts": prompts() })),
            "prompts/get" => prompt(
                p["name"].as_str().unwrap_or(""),
                p["arguments"]["idea"].as_str().unwrap_or(""),
            )
            .map_err(|e| (-32602, e)),
            _ => Err((-32601, format!("method not found: {method}"))),
        };
        Some(match res {
            Ok(mut v) => {
                if modern.is_some() {
                    v["resultType"] = json!("complete");
                }
                json!({ "jsonrpc": "2.0", "id": id, "result": v })
            }
            Err((code, msg)) => error(&id, code, &msg, None),
        })
    }
}

pub fn serve(paths: Paths) -> Result<(), String> {
    let mut srv = Srv {
        e: Engine::new(paths, Duration::from_secs(30)),
        stamp: 0,
    };
    let stdout = std::io::stdout();
    let mut stdin = std::io::stdin().lock();
    let mut buf = Vec::new();
    let mut read = |buf: &mut Vec<u8>| {
        buf.clear();
        stdin
            .by_ref()
            .take(MAX_LINE)
            .read_until(b'\n', buf)
            .map_err(|e| e.to_string())
    };
    loop {
        if read(&mut buf)? == 0 {
            break;
        }
        let reply = if buf.len() as u64 == MAX_LINE && buf.last() != Some(&b'\n') {
            while read(&mut buf)? > 0 && buf.last() != Some(&b'\n') {}
            Some(error(&JV::Null, -32600, "request too large", None))
        } else {
            let line = String::from_utf8_lossy(&buf);
            if line.trim().is_empty() {
                continue;
            }
            message(&mut srv, &line)
        };
        if let Some(r) = reply {
            let mut out = stdout.lock();
            writeln!(out, "{r}").map_err(|e| e.to_string())?;
            out.flush().map_err(|e| e.to_string())?;
        }
    }
    srv.close();
    Ok(())
}

/// Longest JSON-RPC line read from stdin.
const MAX_LINE: u64 = 16 << 20;

fn message(srv: &mut Srv, line: &str) -> Option<JV> {
    match serde_json::from_str::<JV>(line) {
        Ok(JV::Array(batch)) if batch.is_empty() => Some(error(
            &JV::Null,
            -32600,
            "invalid request: empty batch",
            None,
        )),
        Ok(JV::Array(batch)) => {
            let out: Vec<JV> = batch.iter().filter_map(|m| srv.handle(m)).collect();
            (!out.is_empty()).then_some(JV::Array(out))
        }
        Ok(m) => srv.handle(&m),
        Err(e) => Some(error(&JV::Null, -32700, &format!("parse error: {e}"), None)),
    }
}

/// Write the embedded `zwei/**` runtime under `dir`, read-only, with a
/// `.luarc.json` so editors resolve the types.
pub fn source(paths: &Paths, dir: &Path) -> Result<usize, String> {
    let mut n = 0;
    for name in runtime::runtime_files()
        .into_iter()
        .filter(|n| n.starts_with("zwei/"))
    {
        let target = dir.join(name);
        let text = runtime::file(name).unwrap_or_default();
        if runtime::write_readonly(&target, &text)
            .map_err(|e| format!("{}: {e}", target.display()))?
        {
            n += 1;
        }
    }
    runtime::editor_luarc(paths, dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    Ok(n)
}

// Registering the server with agent tools.

/// The command to register: a PATH entry for this binary when there is one,
/// so updates that replace the binary keep working.
pub fn exe() -> PathBuf {
    let me = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("zwei"));
    let real = std::fs::canonicalize(&me).unwrap_or_else(|_| me.clone());
    match zwei_core::paths::which("zwei") {
        Some(p) if std::fs::canonicalize(&p).ok().as_ref() == Some(&real) => p,
        _ => me,
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum J {
    Open(u8),
    Close(u8),
    Colon,
    Comma,
    Str,
    Lit,
}

fn lex(s: &str) -> Vec<(J, usize, usize)> {
    let b = s.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < b.len() {
        let c = b[i];
        let st = i;
        match c {
            b' ' | b'\t' | b'\n' | b'\r' => i += 1,
            b'/' if b.get(i + 1) == Some(&b'/') => {
                while i < b.len() && b[i] != b'\n' {
                    i += 1;
                }
            }
            b'/' if b.get(i + 1) == Some(&b'*') => {
                i += 2;
                while i + 1 < b.len() && !(b[i] == b'*' && b[i + 1] == b'/') {
                    i += 1;
                }
                i += 2;
            }
            b'"' => {
                i += 1;
                while i < b.len() && b[i] != b'"' {
                    i += if b[i] == b'\\' { 2 } else { 1 };
                }
                i += 1;
                out.push((J::Str, st, i.min(b.len())));
            }
            b'{' | b'[' => {
                i += 1;
                out.push((J::Open(c), st, i));
            }
            b'}' | b']' => {
                i += 1;
                out.push((J::Close(c), st, i));
            }
            b':' => {
                i += 1;
                out.push((J::Colon, st, i));
            }
            b',' => {
                i += 1;
                out.push((J::Comma, st, i));
            }
            _ => {
                i += 1;
                while i < b.len()
                    && !matches!(
                        b[i],
                        b' ' | b'\t' | b'\n' | b'\r' | b',' | b'}' | b']' | b':' | b'/'
                    )
                {
                    i += 1;
                }
                out.push((J::Lit, st, i));
            }
        }
    }
    out
}

fn indent(s: &str, pad: &str) -> String {
    s.replace('\n', &format!("\n{pad}"))
}

fn has_entry(table: &JV, top: &str, name: &str, val: &JV) -> Result<bool, String> {
    match table.get(name) {
        Some(existing) if existing == val => Ok(true),
        Some(_) => Err(format!(
            "has a different `{top}.{name}` entry; replace it with\n\"{name}\": {}",
            pretty(val)
        )),
        None => Ok(false),
    }
}

/// Set `top.name` to `val` in JSON or JSONC text. Strict JSON is rewritten;
/// JSONC (comments, trailing commas) gets a textual insert so comments stay.
/// `Ok(None)` means the entry is already there.
fn upsert(text: &str, top: &str, name: &str, val: &JV) -> Result<Option<String>, String> {
    if text.trim().is_empty() {
        return Ok(Some(pretty(&json!({ top: { name: val } })) + "\n"));
    }
    if let Ok(mut v) = serde_json::from_str::<JV>(text) {
        let obj = v.as_object_mut().ok_or("not a JSON object")?;
        let t = obj.entry(top).or_insert_with(|| json!({}));
        if has_entry(t, top, name, val)? {
            return Ok(None);
        }
        t.as_object_mut()
            .ok_or_else(|| format!("`{top}` is not an object"))?
            .insert(name.into(), val.clone());
        return Ok(Some(pretty(&v) + "\n"));
    }
    let toks = lex(text);
    let mut plain = String::new();
    for (k, &(kind, st, en)) in toks.iter().enumerate() {
        if kind == J::Comma && matches!(toks.get(k + 1), Some((J::Close(_), _, _)) | None) {
            continue;
        }
        plain.push_str(&text[st..en]);
        plain.push(' ');
    }
    let v: JV = serde_json::from_str(&plain).map_err(|e| format!("can't parse: {e}"))?;
    if has_entry(&v[top], top, name, val)? {
        return Ok(None);
    }
    let key = format!("\"{top}\"");
    let mut depth = 0;
    let mut at = None;
    for (k, &(kind, st, en)) in toks.iter().enumerate() {
        match kind {
            J::Open(_) => depth += 1,
            J::Close(_) => depth -= 1,
            J::Str
                if depth == 1
                    && text[st..en] == key
                    && toks.get(k + 1).map(|t| t.0) == Some(J::Colon) =>
            {
                match toks.get(k + 2) {
                    Some(&(J::Open(b'{'), _, e)) => {
                        at = Some((e, toks.get(k + 3).map(|t| t.0) == Some(J::Close(b'}'))))
                    }
                    _ => return Err(format!("`{top}` is not an object")),
                }
                break;
            }
            _ => {}
        }
    }
    let (pos, empty, entry) = match at {
        Some((pos, empty)) => (
            pos,
            empty,
            format!("    \"{name}\": {}", indent(&pretty(val), "    ")),
        ),
        None => {
            let Some(&(J::Open(b'{'), _, pos)) = toks.first() else {
                return Err("not a JSON object".into());
            };
            let empty = toks.get(1).map(|t| t.0) == Some(J::Close(b'}'));
            let body = indent(&pretty(val), "    ");
            (
                pos,
                empty,
                format!("  \"{top}\": {{\n    \"{name}\": {body}\n  }}"),
            )
        }
    };
    let sep = if empty { "\n" } else { "," };
    Ok(Some(format!(
        "{}\n{entry}{sep}{}",
        &text[..pos],
        &text[pos..]
    )))
}

fn tilde(p: &Path, home: &Path) -> String {
    match p.strip_prefix(home) {
        Ok(r) => format!("~/{}", r.display()),
        Err(_) => p.display().to_string(),
    }
}

fn put(path: &Path, text: &str, home: &Path, dry: bool) -> Result<String, String> {
    let old = std::fs::read_to_string(path).ok();
    let shown = tilde(path, home);
    if old.as_deref() == Some(text) {
        return Ok(format!("{shown}: unchanged"));
    }
    let verb = if old.is_some() { "update" } else { "create" };
    if dry {
        return Ok(format!("{shown}: would {verb}"));
    }
    if let Some(d) = path.parent() {
        std::fs::create_dir_all(d).map_err(|e| format!("{}: {e}", d.display()))?;
    }
    zwei_core::writer::atomic(path, text.as_bytes())
        .map_err(|e| format!("{}: {e}", path.display()))?;
    Ok(format!("{shown}: {verb}d"))
}

fn entry(path: &Path, top: &str, val: JV, home: &Path, dry: bool) -> Result<String, String> {
    let text = match std::fs::read_to_string(path) {
        Ok(text) => text,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
        Err(e) => return Err(format!("{}: {e}", path.display())),
    };
    let shown = tilde(path, home);
    match upsert(&text, top, "zwei", &val).map_err(|e| format!("{shown}: {e}"))? {
        None => Ok(format!("{shown}: {top}.zwei unchanged")),
        Some(new) => {
            let verb = if text.trim().is_empty() {
                "create"
            } else {
                "add"
            };
            if dry {
                return Ok(format!(
                    "{shown}: would {verb} {top}.zwei = {}",
                    serde_json::to_string(&val).unwrap_or_default()
                ));
            }
            zwei_core::writer::atomic(path, new.as_bytes())
                .map_err(|e| format!("{}: {e}", path.display()))?;
            Ok(format!("{shown}: set {top}.zwei"))
        }
    }
}

/// Set `[mcp_servers.zwei]` in Codex's TOML. `Ok(None)` means it is already there.
/// Only our own two-key table is replaced; any other shape is left for the user.
fn toml_upsert(text: &str, cmd: &str) -> Result<Option<String>, String> {
    let block = format!(
        "[mcp_servers.zwei]\ncommand = {}\nargs = [\"mcp\"]\n",
        serde_json::to_string(cmd).unwrap_or_default()
    );
    let refuse = || {
        Err(format!(
            "has an `mcp_servers.zwei` entry Zwei can't update; replace it with\n{block}"
        ))
    };
    let lines: Vec<&str> = text.lines().collect();
    let inside = continued(&lines);
    let key = |l: &str| {
        l.split('#')
            .next()
            .unwrap_or("")
            .replace([' ', '\t', '"', '\''], "")
    };
    let header = |i: usize| !inside[i] && lines[i].trim_start().starts_with('[');
    let mut ours = None;
    let mut table = String::new();
    for (i, l) in lines.iter().enumerate() {
        if inside[i] {
            continue;
        }
        let k = key(l);
        if header(i) {
            table = k;
            if table == "[mcp_servers.zwei]" {
                if ours.is_some() {
                    return refuse();
                }
                ours = Some(i);
            } else if table.starts_with("[mcp_servers.zwei.") || table.starts_with("[[mcp_servers")
            {
                return refuse();
            }
        } else if (table.is_empty()
            && ["mcp_servers=", "mcp_servers.zwei=", "mcp_servers.zwei."]
                .iter()
                .any(|p| k.starts_with(p)))
            || (table == "[mcp_servers]" && (k.starts_with("zwei=") || k.starts_with("zwei.")))
        {
            return refuse();
        }
    }
    let Some(s) = ours else {
        let mut out = text.trim_end().to_string();
        if !out.is_empty() {
            out.push_str("\n\n");
        }
        return Ok(Some(out + &block));
    };
    let end = (s + 1..lines.len())
        .find(|&i| header(i))
        .unwrap_or(lines.len());
    let mut e = end;
    while e > s + 1 && lines[e - 1].trim().is_empty() {
        e -= 1;
    }
    if lines[s..e].join("\n") + "\n" == block {
        return Ok(None);
    }
    let mut keys = lines[s + 1..e]
        .iter()
        .map(|l| key(l))
        .filter(|k| !k.is_empty());
    if inside[s + 1..e].contains(&true)
        || !keys.all(|k| k.starts_with("command=") || k == "args=[mcp]")
    {
        return refuse();
    }
    let mut out = lines[..s].join("\n");
    if s > 0 {
        out.push('\n');
    }
    out.push_str(&block);
    if e < lines.len() {
        out.push_str(&lines[e..].join("\n"));
        out.push('\n');
    }
    Ok(Some(out))
}

/// Which TOML lines start inside a value from an earlier line: a multi-line string or array.
fn continued(lines: &[&str]) -> Vec<bool> {
    let (mut depth, mut quote) = (0i32, None::<&[u8]>);
    lines
        .iter()
        .map(|l| {
            let inside = depth > 0 || quote.is_some();
            let b = l.as_bytes();
            let mut i = if inside || !l.trim_start().starts_with('[') {
                0
            } else {
                b.len()
            };
            while i < b.len() {
                if let Some(q) = quote {
                    if b[i..].starts_with(q) {
                        quote = None;
                        i += q.len();
                    } else {
                        i += if q[0] == b'"' && b[i] == b'\\' { 2 } else { 1 };
                    }
                    continue;
                }
                match b[i] {
                    b'#' => break,
                    b'"' | b'\'' => {
                        let triple: &[u8] = if b[i] == b'"' { b"\"\"\"" } else { b"'''" };
                        if b[i..].starts_with(triple) {
                            quote = Some(triple);
                            i += 3;
                            continue;
                        }
                        let c = b[i];
                        i += 1;
                        while i < b.len() && b[i] != c {
                            i += if c == b'"' && b[i] == b'\\' { 2 } else { 1 };
                        }
                    }
                    b'[' => depth += 1,
                    b']' => depth -= 1,
                    _ => {}
                }
                i += 1;
            }
            inside
        })
        .collect()
}

fn claude_dir(home: &Path) -> PathBuf {
    std::env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".claude"))
}

/// Where Claude Code keeps MCP servers when its CLI isn't installed.
fn claude_json(home: &Path) -> PathBuf {
    match std::env::var_os("CLAUDE_CONFIG_DIR") {
        Some(d) => PathBuf::from(d).join(".claude.json"),
        None => home.join(".claude.json"),
    }
}

fn codex_dir(home: &Path) -> PathBuf {
    std::env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".codex"))
}

/// The JSON settings file and the key under which `target` lists MCP servers.
fn mcp_file(target: &str, home: &Path) -> Option<(PathBuf, &'static str)> {
    Some(match target {
        "gemini" => (home.join(".gemini/settings.json"), "mcpServers"),
        "opencode" => (home.join(".config/opencode/opencode.json"), "mcp"),
        "cursor" => (home.join(".cursor/mcp.json"), "mcpServers"),
        "vscode" => (
            home.join("Library/Application Support/Code/User/mcp.json"),
            "servers",
        ),
        "zed" => (home.join(".config/zed/settings.json"), "context_servers"),
        _ => return None,
    })
}

/// The files of the Zwei skill, relative to its folder.
fn skill_files() -> impl Iterator<Item = (&'static str, &'static str)> {
    runtime::EDITORS
        .iter()
        .filter_map(|(name, src)| Some((name.strip_prefix("claude/skills/zwei/")?, *src)))
        .chain(std::iter::once(("guide.md", runtime::guide())))
}

/// The Zwei skill (SKILL.md plus the guide) in a harness's skills folder.
fn skill(dir: &Path, home: &Path, dry: bool) -> Result<Vec<String>, String> {
    skill_files()
        .map(|(rel, src)| put(&dir.join(rel), src, home, dry))
        .collect()
}

fn claude(home: &Path, cmd: &str, dry: bool) -> Result<Vec<String>, String> {
    let mut out = skill(&claude_dir(home).join("skills/zwei"), home, dry)?;
    let val = json!({ "type": "stdio", "command": cmd, "args": ["mcp"], "env": {} });
    let Some(bin) = zwei_core::paths::which("claude") else {
        out.push(entry(&claude_json(home), "mcpServers", val, home, dry)?);
        return Ok(out);
    };
    let got = Command::new(&bin).args(["mcp", "get", "zwei"]).output();
    let (exists, same) = match got {
        Ok(o) if o.status.success() => (true, String::from_utf8_lossy(&o.stdout).contains(cmd)),
        _ => (false, false),
    };
    if same {
        out.push("mcp server zwei already registered (claude mcp get zwei)".into());
        return Ok(out);
    }
    if exists {
        // Update our own user-scope entry in place, so there is never a moment without one.
        let file = claude_json(home);
        let shown = tilde(&file, home);
        let mut v: JV = std::fs::read_to_string(&file)
            .ok()
            .and_then(|t| serde_json::from_str(&t).ok())
            .unwrap_or(JV::Null);
        if !runs_zwei(&v["mcpServers"]["zwei"]) {
            out.push("Claude Code has another MCP server named zwei; remove it with `claude mcp remove zwei`, then run this again".into());
            return Ok(out);
        }
        if dry {
            out.push(format!("{shown}: would update mcpServers.zwei"));
            return Ok(out);
        }
        v["mcpServers"]["zwei"] = val;
        zwei_core::writer::atomic(&file, (pretty(&v) + "\n").as_bytes())
            .map_err(|e| format!("{}: {e}", file.display()))?;
        out.push(format!("{shown}: updated mcpServers.zwei"));
        return Ok(out);
    }
    let add = [
        "mcp",
        "add",
        "--transport",
        "stdio",
        "--scope",
        "user",
        "zwei",
        "--",
        cmd,
        "mcp",
    ];
    if dry {
        out.push(format!("would run `claude {}`", add.join(" ")));
        return Ok(out);
    }
    let o = Command::new(&bin)
        .args(add)
        .output()
        .map_err(|e| format!("claude: {e}"))?;
    if !o.status.success() {
        return Err(format!(
            "claude mcp add failed: {}",
            String::from_utf8_lossy(&o.stderr).trim()
        ));
    }
    out.push("registered with `claude mcp add --scope user zwei`".into());
    Ok(out)
}

fn zed_snippets(home: &Path) -> PathBuf {
    home.join(".config/zed/snippets/lua.json")
}

fn our_snippets() -> Map<String, JV> {
    runtime::EDITORS
        .iter()
        .find(|(n, _)| *n == "vscode/snippets.json")
        .and_then(|(_, s)| serde_json::from_str(s).ok())
        .unwrap_or_default()
}

/// Add the Zwei snippets missing from a VS Code-format snippet file.
fn snippets(path: &Path, home: &Path, dry: bool) -> Result<String, String> {
    let ours = our_snippets();
    let text = match std::fs::read_to_string(path) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
        Err(e) => return Err(format!("{}: {e}; left unchanged", tilde(path, home))),
    };
    let mut all: Map<String, JV> = if text.trim().is_empty() {
        Map::new()
    } else {
        match serde_json::from_str(&text) {
            Ok(m) => m,
            Err(_) => {
                return Ok(format!(
                    "{}: has comments; add the Zwei snippets by hand",
                    tilde(path, home)
                ))
            }
        }
    };
    let mut n = 0;
    for (k, v) in ours {
        if !all.contains_key(&k) {
            all.insert(k, v);
            n += 1;
        }
    }
    if n == 0 {
        return Ok(format!("{}: snippets unchanged", tilde(path, home)));
    }
    put(path, &(pretty(&JV::Object(all)) + "\n"), home, dry).map(|s| format!("{s} ({n} snippets)"))
}

pub fn nvim_pack(home: &Path) -> PathBuf {
    let data = std::env::var_os("XDG_DATA_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".local/share"));
    let profile = std::env::var_os("NVIM_APPNAME")
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| "nvim".into());
    data.join(profile).join("site/pack/zwei/start/zwei.nvim")
}

/// Register the MCP server (and, for Claude Code, the skill) with `target`.
pub fn install(target: &str, home: &Path, dry: bool) -> Result<Vec<String>, String> {
    let cmd = exe().to_string_lossy().into_owned();
    let stdio = json!({ "type": "stdio", "command": cmd, "args": ["mcp"] });
    let server = |val: JV| match mcp_file(target, home) {
        Some((path, top)) => entry(&path, top, val, home, dry),
        None => Ok(String::new()),
    };
    Ok(match target {
        "claude" => claude(home, &cmd, dry)?,
        "codex" => {
            let dir = codex_dir(home);
            let path = dir.join("config.toml");
            let text = match std::fs::read_to_string(&path) {
                Ok(text) => text,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
                Err(e) => return Err(format!("{}: {e}", path.display())),
            };
            let mut out = skill(&dir.join("skills/zwei"), home, dry)?;
            out.push(
                match toml_upsert(&text, &cmd)
                    .map_err(|e| format!("{}: {e}", tilde(&path, home)))?
                {
                    None => format!("{}: mcp_servers.zwei unchanged", tilde(&path, home)),
                    Some(new) => put(&path, &new, home, dry)?,
                },
            );
            out
        }
        "pi" => skill(&home.join(".pi/agent/skills/zwei"), home, dry)?,
        "gemini" => vec![server(json!({ "command": cmd, "args": ["mcp"] }))?],
        "opencode" => vec![server(
            json!({ "type": "local", "command": [cmd, "mcp"], "enabled": true }),
        )?],
        "cursor" | "vscode" => vec![server(stdio)?],
        "zed" => vec![
            server(json!({ "command": cmd, "args": ["mcp"], "env": {} }))?,
            snippets(&zed_snippets(home), home, dry)?,
        ],
        "nvim" => vec![format!(
            "lazy.nvim skips pack/*/start; add {{ dir = {:?}, lazy = false }} to your specs",
            nvim_pack(home)
        )],
        _ => Vec::new(),
    })
}

/// Delete `path` when it still holds exactly `text`; a file the user edited stays.
pub fn drop_file(path: &Path, text: &str, home: &Path) -> Option<String> {
    let same = std::fs::read(path).ok()? == text.as_bytes();
    (same && std::fs::remove_file(path).is_ok()).then(|| format!("{}: removed", tilde(path, home)))
}

/// Remove `dir` and its parents up to (not including) `stop` while they are empty.
pub fn prune(dir: &Path, stop: &Path) {
    let mut d = Some(dir);
    while let Some(p) = d.filter(|p| p.starts_with(stop) && *p != stop) {
        if std::fs::remove_dir(p).is_err() {
            break;
        }
        d = p.parent();
    }
}

fn unskill(dir: &Path, home: &Path) -> Vec<String> {
    let out = skill_files()
        .filter_map(|(rel, src)| drop_file(&dir.join(rel), src, home))
        .collect();
    for (rel, _) in skill_files() {
        if let Some(d) = dir.join(rel).parent() {
            prune(d, dir);
        }
    }
    let _ = std::fs::remove_dir(dir);
    out
}

/// An MCP server entry that runs a `zwei` binary.
fn runs_zwei(v: &JV) -> bool {
    let cmd = match &v["command"] {
        JV::Array(a) => a.first().and_then(JV::as_str),
        c => c.as_str(),
    };
    cmd.is_some_and(|c| Path::new(c).file_name().is_some_and(|n| n == "zwei"))
}

/// Remove `top.zwei` from a JSON settings file when it runs Zwei.
fn unentry(path: &Path, top: &str, home: &Path) -> Option<String> {
    let text = std::fs::read_to_string(path).ok()?;
    let shown = tilde(path, home);
    let Ok(mut v) = serde_json::from_str::<JV>(&text) else {
        return text
            .contains("\"zwei\"")
            .then(|| format!("{shown}: has comments; remove `{top}.zwei` by hand"));
    };
    let t = v.get_mut(top)?.as_object_mut()?;
    if !runs_zwei(t.get("zwei")?) {
        return Some(format!(
            "{shown}: left `{top}.zwei`, which doesn't run Zwei"
        ));
    }
    t.remove("zwei");
    let only_ours = t.is_empty() && v.as_object().is_some_and(|o| o.len() == 1);
    let done = if only_ours {
        std::fs::remove_file(path)
    } else {
        zwei_core::writer::atomic(path, (pretty(&v) + "\n").as_bytes())
    };
    Some(match done {
        Ok(()) => format!("{shown}: removed {top}.zwei"),
        Err(e) => format!("{shown}: {e}"),
    })
}

/// Remove the snippets Zwei added and the user left unchanged.
fn unsnippets(path: &Path, home: &Path) -> Option<String> {
    let mut all: Map<String, JV> =
        serde_json::from_str(&std::fs::read_to_string(path).ok()?).ok()?;
    let before = all.len();
    for (k, v) in our_snippets() {
        if all.get(&k) == Some(&v) {
            all.remove(&k);
        }
    }
    let n = before - all.len();
    if n == 0 {
        return None;
    }
    let shown = tilde(path, home);
    let done = if all.is_empty() {
        std::fs::remove_file(path)
    } else {
        zwei_core::writer::atomic(path, (pretty(&JV::Object(all)) + "\n").as_bytes())
    };
    Some(match done {
        Ok(()) => format!("{shown}: removed {n} snippets"),
        Err(e) => format!("{shown}: {e}"),
    })
}

/// Remove `[mcp_servers.zwei]` from Codex's TOML when it is the two-key table Zwei writes.
fn untoml(path: &Path, home: &Path) -> Option<String> {
    let text = std::fs::read_to_string(path).ok()?;
    let lines: Vec<&str> = text.lines().collect();
    let inside = continued(&lines);
    let header = |i: usize| !inside[i] && lines[i].trim_start().starts_with('[');
    let s = (0..lines.len())
        .find(|&i| header(i) && lines[i].replace([' ', '\t'], "") == "[mcp_servers.zwei]")?;
    let e = (s + 1..lines.len())
        .find(|&i| header(i))
        .unwrap_or(lines.len());
    let shown = tilde(path, home);
    let body: Vec<String> = lines[s + 1..e]
        .iter()
        .map(|l| l.split('#').next().unwrap_or("").replace([' ', '\t'], ""))
        .filter(|k| !k.is_empty())
        .collect();
    let command = body.iter().find_map(|k| k.strip_prefix("command="));
    let ours = body.len() == 2
        && body.iter().any(|k| k == "args=[\"mcp\"]")
        && command.is_some_and(|c| runs_zwei(&json!({ "command": c.trim_matches(['"', '\'']) })));
    if !ours {
        return Some(format!(
            "{shown}: left `mcp_servers.zwei`; remove it by hand"
        ));
    }
    let mut out = lines[..s].join("\n");
    let rest = lines[e..].join("\n");
    if !rest.is_empty() {
        out = out.trim_end().to_string() + if out.trim().is_empty() { "" } else { "\n\n" } + &rest;
    }
    let out = out.trim_end().to_string() + if out.trim().is_empty() { "" } else { "\n" };
    let done = if out.is_empty() {
        std::fs::remove_file(path)
    } else {
        zwei_core::writer::atomic(path, out.as_bytes())
    };
    Some(match done {
        Ok(()) => format!("{shown}: removed mcp_servers.zwei"),
        Err(e) => format!("{shown}: {e}"),
    })
}

fn unclaude(home: &Path) -> Vec<String> {
    let mut out = unskill(&claude_dir(home).join("skills/zwei"), home);
    let Some(bin) = zwei_core::paths::which("claude") else {
        out.extend(unentry(&claude_json(home), "mcpServers", home));
        return out;
    };
    let ours = Command::new(&bin)
        .args(["mcp", "get", "zwei"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .is_some_and(|o| {
            String::from_utf8_lossy(&o.stdout).lines().any(|l| {
                l.trim()
                    .strip_prefix("Command:")
                    .is_some_and(|c| runs_zwei(&json!({ "command": c.trim() })))
            })
        });
    if ours {
        let removed = Command::new(&bin)
            .args(["mcp", "remove", "zwei", "--scope", "user"])
            .output()
            .is_ok_and(|o| o.status.success());
        out.push(if removed {
            "removed with `claude mcp remove --scope user zwei`".into()
        } else {
            "run `claude mcp remove --scope user zwei`".into()
        });
    }
    out
}

/// Undo `install(target)`: the skill files and MCP entries Zwei wrote, unless the user changed them.
pub fn uninstall(target: &str, home: &Path) -> Vec<String> {
    let mut out = match target {
        "claude" => unclaude(home),
        "codex" => {
            let dir = codex_dir(home);
            let mut out = unskill(&dir.join("skills/zwei"), home);
            out.extend(untoml(&dir.join("config.toml"), home));
            out
        }
        "pi" => unskill(&home.join(".pi/agent/skills/zwei"), home),
        "zed" => unsnippets(&zed_snippets(home), home).into_iter().collect(),
        _ => Vec::new(),
    };
    if let Some((path, top)) = mcp_file(target, home) {
        out.extend(unentry(&path, top, home));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn jsonc() {
        let v = json!({ "command": "z" });
        let src = "// zed\n{\n  \"theme\": \"One\", // dark\n}\n";
        let out = upsert(src, "context_servers", "zwei", &v).unwrap().unwrap();
        assert!(out.contains("// dark"));
        assert!(upsert(&out, "context_servers", "zwei", &v)
            .unwrap()
            .is_none());
        let strict = upsert("{\"a\": 1}", "servers", "zwei", &v)
            .unwrap()
            .unwrap();
        assert!(upsert(&strict, "servers", "zwei", &v).unwrap().is_none());
    }

    #[test]
    fn existing_mcp_entry() {
        let val = json!({ "command": "zwei", "args": ["mcp"] });
        for text in [
            r#"{"servers":{"zwei":{"command":"custom"}}}"#,
            r#"{"servers":{"zwei":null}}"#,
        ] {
            for prefix in ["", "// Workspace servers\n"] {
                assert!(upsert(&format!("{prefix}{text}"), "servers", "zwei", &val)
                    .unwrap_err()
                    .contains("different `servers.zwei`"));
            }
        }
    }

    #[test]
    fn toml() {
        let a = toml_upsert("model = \"x\"\n\n[other]\nk = 1\n", "/bin/zwei")
            .unwrap()
            .unwrap();
        assert!(toml_upsert(&a, "/bin/zwei").unwrap().is_none());
        let b = toml_upsert(&a, "/usr/bin/zwei").unwrap().unwrap();
        assert!(
            b.contains("[other]") && b.contains("/usr/bin/zwei") && !b.contains("\"/bin/zwei\"")
        );
        for theirs in [
            "[mcp_servers.zwei]\ncommand = \"zwei\"\nargs = [\"mcp\"]\nstartup_timeout_sec = 30\n",
            "[mcp_servers.zwei]\ncommand = \"zwei\"\n[mcp_servers.zwei.env]\nA = \"1\"\n",
            "[mcp_servers]\nzwei = { command = \"zwei\" }\n",
            "mcp_servers = { zwei = { command = \"zwei\" } }\n",
            "mcp_servers.zwei.command = \"zwei\"\n",
            "[ mcp_servers . \"zwei\" ]\ncommand = \"zwei\"\n[mcp_servers.zwei]\ncommand = \"x\"\n",
        ] {
            assert!(
                toml_upsert(theirs, "/bin/zwei")
                    .unwrap_err()
                    .contains("can't update"),
                "{theirs}"
            );
        }
        for ours in [
            "model = \"o3\"\nmcp_servers.foo.command = \"foo\"\nmcp_servers_x = 1\n\n[mcp_servers.other]\ncommand = \"x\"\n",
            "[mcp_servers]\nfoo = { command = \"foo\" }\n",
            "[profiles.a]\nargs = [\n  \"x\",\n[\"nested\"],\n]\nnote = \"\"\"\n[mcp_servers.zwei]\n\"\"\"\n",
        ] {
            let out = toml_upsert(ours, "/bin/zwei").unwrap().unwrap();
            assert!(out.starts_with(ours.trim_end()) && out.ends_with("[mcp_servers.zwei]\ncommand = \"/bin/zwei\"\nargs = [\"mcp\"]\n"), "{ours}");
            assert!(toml_upsert(&out, "/bin/zwei").unwrap().is_none(), "{ours}");
        }
    }

    #[test]
    fn jsonc_lexer_always_advances() {
        for text in [
            "/",
            "{/}",
            "{\"a\": 1 / 2}",
            "{\"a\": /x}",
            "/*",
            "{\"a\"",
            "\"\\",
        ] {
            let toks = lex(text);
            assert!(toks.iter().all(|&(_, st, en)| en > st), "{text}");
            assert!(
                upsert(text, "servers", "zwei", &json!({})).is_err(),
                "{text}"
            );
        }
    }

    #[test]
    fn long_strings() {
        assert_eq!(lua_str("a[1]"), "[=[\na[1]]=]");
        assert_eq!(lua_str("x"), "[[\nx]]");
    }
}
