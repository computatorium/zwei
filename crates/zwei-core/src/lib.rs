//! Zwei engine: Lua runtime, fuzzy index, options, packages and IPC.
//!
//! One `Core` lives on the main thread. The Swift app drives it through
//! `ffi`; the CLI forwards to a running app over `ipc` or runs a headless
//! `Core` in-process.
mod api;
mod apps;
mod canvas;
mod console;
mod conv;
pub mod engine;
pub mod ffi;
pub mod flow;
mod flow_file;
mod frecency;
pub mod index;
pub mod ipc;
pub mod keys;
pub mod options;
pub mod packages;
pub mod paths;
mod power;
pub mod runtime;
mod shellpath;
mod sqlite;
mod state;
mod text;
mod worker;
pub mod writer;

pub use state::{Client, HostFn};

use conv::{from_json, to_json};
use mlua::{Function, Lua, MultiValue, Table, Value as LV};
use serde_json::{json, Value as JV};
use state::{Job, Spawner, State, Timer, Trampolines};
use std::cell::RefCell;
use std::rc::Rc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::time::{Duration, Instant};

pub const VERSION: &str = env!("CARGO_PKG_VERSION");

pub enum Out {
    Json(JV),
    Raw(String),
}

impl Out {
    pub fn into_json(self) -> JV {
        match self {
            Out::Json(v) => v,
            Out::Raw(s) => serde_json::from_str(&s).unwrap_or(JV::Null),
        }
    }
}

fn response(result: Result<JV, String>) -> JV {
    let mut reply = json!({ "ok": result.is_ok() });
    match result {
        Ok(value) => reply["result"] = value,
        Err(error) => reply["error"] = JV::String(error),
    }
    reply
}

pub struct Core {
    lua: RefCell<Option<Lua>>,
    remote_query: RefCell<Option<(u64, JV)>>,
    pub st: Rc<State>,
    rx: Receiver<Job>,
}

/// Held for the duration of every entry from the host. Deferred work
/// (reload, UI refresh) runs only when the outermost guard drops.
pub struct Enter<'a>(&'a Core);

impl Drop for Enter<'_> {
    fn drop(&mut self) {
        let st = &self.0.st;
        st.depth.set(st.depth.get().saturating_sub(1));
        // A panic in settle while unwinding would abort the process.
        if st.depth.get() == 0 && !std::thread::panicking() {
            self.0.settle();
        }
    }
}

impl Core {
    /// Prepare the installed app or bundled CLI before either executes user code.
    pub fn installed(host: Option<HostFn>) -> Result<Rc<Core>, String> {
        let core = Self::new(host);
        match core.st.paths.migrate_installed_app() {
            Ok(Some(path)) => core.st.log(
                "info",
                &format!("Previous config saved in {}", path.display()),
            ),
            Ok(None) => {}
            Err(e) => {
                let why = format!(
                    "Could not reset the old config. Check the config folder and try again. {e}"
                );
                core.st.log("error", &why);
                return Err(why);
            }
        }
        Ok(core)
    }

    pub fn new(host: Option<HostFn>) -> Rc<Core> {
        let paths = paths::Paths::discover();
        paths.ensure();
        static PATH_ONCE: std::sync::Once = std::sync::Once::new();
        PATH_ONCE.call_once(|| shellpath::init(&paths.state, host.is_some()));
        apps::load(paths.state.join("apps.json"));
        apps::ready(Box::new(|_| {}));
        let (tx, rx) = mpsc::channel();
        let st = State::new(paths, host, Spawner { tx, host });
        Rc::new(Core {
            lua: RefCell::new(None),
            remote_query: RefCell::new(None),
            st,
            rx,
        })
    }

    pub fn enter(&self) -> Enter<'_> {
        self.st.depth.set(self.st.depth.get() + 1);
        Enter(self)
    }

    pub fn lua(&self) -> Lua {
        self.lua.borrow().clone().expect("booted")
    }

    pub fn boot(&self) {
        self.boot_with_package(None);
    }

    fn boot_with_package(&self, enable: Option<(&str, &str)>) {
        let _g = self.enter();
        let was = apps::gen();
        if let Err(e) = self.st.paths.initialize_config() {
            self.st.report("init.lua", &e.to_string());
        }
        if let Some(err) = &self.st.frecency.borrow().read_error {
            self.st.report("usage history", err);
        }
        // SAFETY: packages are trusted user code and get the full standard library.
        let lua = unsafe { Lua::unsafe_new() };
        let res: mlua::Result<()> = (|| {
            runtime::install(&lua, &self.st.paths)?;
            api::install(&lua, &self.st)?;
            canvas::install(&lua, &self.st)?;
            *self.lua.borrow_mut() = Some(lua.clone());
            lua.load("require('zwei')").set_name("=zwei").exec()?;
            let task: Table = lua.load("return require('zwei.task')").eval()?;
            *self.st.tramp.borrow_mut() = Some(Trampolines {
                run: task.get("run")?,
                items: task.get("items")?,
                query: task.get("query")?,
                cancel_query: task.get("cancel_query")?,
            });
            let zwei: Table = lua.globals().get("zwei")?;
            let boot: Function = zwei.get("_boot")?;
            boot.call::<()>(enable.unzip())
        })();
        if let Err(e) = res {
            self.st.report("startup", &e.to_string());
        }
        if self.lua.borrow().is_none() {
            *self.lua.borrow_mut() = Some(lua);
        }
        let problems = self.st.options.borrow().problems();
        for p in problems {
            self.st.report("settings", &p);
        }
        let stamp = self.st.options.borrow().stamp();
        let types = if runtime::types_current(&self.st.paths, stamp) {
            None
        } else {
            let types = self.lua_rpc("types.options", JV::Null).ok();
            types.and_then(|v| v.as_str().map(String::from))
        };
        runtime::materialize_bg(&self.st.paths, types, stamp);
        if self.st.reload_pending.replace(false) {
            self.st.report(
                "startup",
                "Remove zwei.reload() from startup and teardown handlers",
            );
        }
        let (epoch, sp) = (self.st.epoch.get(), self.st.spawner.clone());
        apps::ready(Box::new(move |gen| {
            sp.post(Box::new(move |core| {
                if core.st.epoch.get() != epoch {
                    return;
                }
                // On first run the list was empty until this scan finished.
                if gen != was {
                    if let Err(err) = core.lua_rpc("apps.changed", JV::Null) {
                        core.st.report("apps", &err);
                    }
                    engine::mark_dirty(&core.st, None);
                }
                if core.st.host.is_some() && !core.st.reload_pending.get() {
                    engine::prewarm(&core.st);
                }
            }))
        }));
    }

    fn reload(&self) {
        self.reload_with_package(None);
    }

    /// Run quit handlers and wait for pending writes, before a headless process exits.
    pub fn shutdown(&self) {
        let _g = self.enter();
        let _ = self.lua_rpc("event", json!({ "name": "zwei.quit" }));
        self.teardown();
        self.st.reload_pending.set(false);
        sqlite::clear_snapshots();
    }

    fn teardown(&self) {
        let st = &self.st;
        if self.lua.borrow().is_some() {
            engine::reset_views(&self.lua(), st);
        }
        let _ = self.lua_rpc("teardown", JV::Null);
        for p in st.procs.borrow().values() {
            p.pid.signal(libc::SIGTERM);
        }
        st.flush();
        writer::sync();
        st.frecency.borrow_mut().retry();
        st.epoch.set(st.epoch.get() + 1);
        st.timer_queue.epoch(st.epoch.get());
        for (_, raw) in st.holds.borrow_mut().drain() {
            power::release(raw);
        }
        for (_, p) in st.procs.borrow_mut().drain() {
            p.pid.signal(libc::SIGKILL);
        }
        for (_, w) in st.workers.borrow_mut().drain() {
            worker::cancel(w);
        }
        self.remote_query.take();
        for (_, tx) in st.replies.borrow_mut().drain() {
            let _ = tx.send(json!({ "ok": false, "error": "Zwei reloaded" }));
        }
        st.sources.borrow_mut().clear();
        st.views.borrow_mut().clear();
        st.action_snapshot.take();
        st.empty_rank.take();
        st.search_policy.take();
        for result in st.results.borrow_mut().iter_mut() {
            result.refs.clear();
            result.loading.clear();
        }
        st.callbacks.borrow_mut().clear();
        st.timers.borrow_mut().clear();
        *st.tramp.borrow_mut() = None;
        st.owner.take();
        self.lua.take();
    }

    fn reload_with_package(&self, enable: Option<(&str, &str)>) {
        self.teardown();
        let st = &self.st;
        st.clear_errors();
        st.options.borrow_mut().reset();
        st.host_call("reset", &JV::Null);
        self.boot_with_package(enable);
        st.log("info", "reloaded");
        st.host_call("config.changed", &json!({ "reload": true }));
        st.ui_dirty.set(true);
    }

    fn settle(&self) {
        let st = &self.st;
        if st.reload_pending.replace(false) {
            let _g = self.enter();
            self.reload();
        }
        if st.host.is_some() && (st.ui_dirty.get() || st.view_dirty.get()) {
            let view = st.view_dirty.replace(false);
            st.ui_dirty.set(false);
            st.host_call("ui.refresh", &json!({ "view": view }));
        }
    }

    /// Run queued background completions, with a time budget so a busy
    /// repeating timer can't starve the run loop.
    pub fn pump(&self) {
        let _g = self.enter();
        let end = Instant::now() + Duration::from_millis(8);
        while let Ok(job) = self.rx.try_recv() {
            job(self);
            if Instant::now() > end {
                self.st.spawner.wake();
                break;
            }
        }
        self.finish_query(false);
    }

    pub fn pump_for(&self, dur: Duration) {
        let end = Instant::now() + dur;
        while Instant::now() < end {
            let left = end.saturating_duration_since(Instant::now());
            match self.rx.recv_timeout(left) {
                Ok(job) => {
                    let _g = self.enter();
                    job(self);
                }
                Err(_) => break,
            }
        }
    }

    /// Wait for the first result from each active remote query source.
    pub fn query_wait(&self, args: JV, timeout: Duration) -> Result<Out, String> {
        let mut out = self.call(Client::Remote, "query", args.clone())?;
        let end = Instant::now() + timeout;
        let mut activity = engine::query_activity(&self.st, Client::Remote);
        let mut dirty = false;
        while activity.pending {
            let now = Instant::now();
            if now >= end {
                break;
            }
            let Ok(job) = self.rx.recv_timeout(end - now) else {
                break;
            };
            {
                let _g = self.enter();
                job(self);
            }
            let next = engine::query_activity(&self.st, Client::Remote);
            dirty = true;
            if next.active < activity.active {
                // A job can invalidate a source, such as when the file index publishes.
                out = self.call(Client::Remote, "query", args.clone())?;
                activity = engine::query_activity(&self.st, Client::Remote);
                dirty = false;
            } else {
                activity = next;
            }
        }
        if dirty {
            self.call(Client::Remote, "query", args)
        } else {
            Ok(out)
        }
    }

    pub fn fire_timer(&self, id: u64, epoch: u64) {
        let st = &self.st;
        if epoch != st.epoch.get() {
            return;
        }
        let lua = self.lua();
        let timer = st.timers.borrow_mut().remove(&id);
        match timer {
            None => {}
            Some(Timer::Flush) => st.flush(),
            Some(Timer::RemoteQuery) => self.finish_query(true),
            Some(Timer::Debounce {
                source,
                client,
                request,
            }) => {
                engine::call_dynamic(&lua, st, source, client, request);
            }
            Some(Timer::Lua { cb, every, due }) => {
                let func = lua.registry_value::<Function>(&cb).ok();
                match every {
                    Some(step) => {
                        let mut next = due + state::secs(step);
                        let now = Instant::now();
                        if next < now {
                            next = now + state::secs(step);
                        }
                        st.timers.borrow_mut().insert(
                            id,
                            Timer::Lua {
                                cb,
                                every,
                                due: next,
                            },
                        );
                        st.timer_queue.at(id, epoch, next);
                    }
                    None => {
                        let _ = lua.remove_registry_value(cb);
                    }
                }
                if let Some(f) = func {
                    if let Err(e) = f.call::<()>(()) {
                        st.report("timer", &e.to_string());
                    }
                }
            }
        }
    }

    /// Deliver background results to a Lua callback. `done` releases it.
    pub fn finish(&self, id: u64, epoch: u64, args: Vec<JV>, done: bool) {
        self.finish_with(id, epoch, args, done, from_json);
    }

    fn finish_with(
        &self,
        id: u64,
        epoch: u64,
        args: Vec<JV>,
        done: bool,
        decode: fn(&Lua, &JV) -> mlua::Result<LV>,
    ) {
        if epoch != self.st.epoch.get() {
            return;
        }
        let lua = self.lua();
        let func = {
            let callbacks = self.st.callbacks.borrow();
            let Some(key) = callbacks.get(&id) else {
                return;
            };
            lua.registry_value::<Function>(key).ok()
        };
        if done {
            if let Some(key) = self.st.callbacks.borrow_mut().remove(&id) {
                let _ = lua.remove_registry_value(key);
            }
        }
        let Some(f) = func else { return };
        let args: MultiValue = args
            .iter()
            .map(|v| decode(&lua, v).unwrap_or(LV::Nil))
            .collect();
        if let Err(e) = f.call::<()>(args) {
            self.st.report("callback", &e.to_string());
        }
    }

    fn zwei(&self, name: &str) -> Option<Table> {
        let lua = self.lua.borrow().clone()?;
        let zwei: Table = lua.globals().get("zwei").ok()?;
        zwei.get::<Table>(name).ok()
    }

    fn lua_rpc(&self, method: &str, args: JV) -> Result<JV, String> {
        let handler: Option<Function> = self.zwei("_rpc").and_then(|t| t.get(method).ok());
        let Some(f) = handler else {
            return Err(format!("unknown method `{method}`"));
        };
        let lua = self.lua();
        let arg = from_json(&lua, &args).map_err(|e| e.to_string())?;
        let out: LV = f.call(arg).map_err(|e| e.to_string())?;
        Ok(to_json(&out))
    }

    pub fn call_deferred(&self, method: &str, args: JV, tx: Sender<JV>, slot: &AtomicU64) {
        let _g = self.enter();
        let deferred: Option<Function> = self.zwei("_deferred").and_then(|t| t.get(method).ok());
        if let Some(f) = deferred {
            let id = self.st.next_id();
            slot.store(id, Ordering::Relaxed);
            self.st.replies.borrow_mut().insert(id, tx);
            let lua = self.lua();
            let res = from_json(&lua, &args).and_then(|a| f.call::<()>((a, id)));
            if let Err(e) = res {
                if let Some(tx) = self.st.replies.borrow_mut().remove(&id) {
                    let _ = tx.send(json!({ "ok": false, "error": e.to_string() }));
                }
            }
            return;
        }
        if method == "query" {
            self.finish_query(true);
            let result = self.call(Client::Remote, method, args.clone());
            if result.is_ok() && engine::query_activity(&self.st, Client::Remote).pending {
                let id = self.st.after(Timer::RemoteQuery, 1.0);
                slot.store(id, Ordering::Relaxed);
                self.st.replies.borrow_mut().insert(id, tx);
                self.remote_query.replace(Some((id, args)));
            } else {
                Self::reply(tx, result);
            }
            return;
        }
        Self::reply(tx, self.call(Client::Remote, method, args));
    }

    fn finish_query(&self, force: bool) {
        if self.remote_query.borrow().is_none()
            || (!force && engine::query_activity(&self.st, Client::Remote).pending)
        {
            return;
        }
        let Some((id, args)) = self.remote_query.take() else {
            return;
        };
        let st = &self.st;
        if st.replies.borrow().contains_key(&id) {
            let result = self.call(Client::Remote, "query", args.clone());
            if !force && result.is_ok() && engine::query_activity(st, Client::Remote).pending {
                self.remote_query.replace(Some((id, args)));
                return;
            }
            if let Some(tx) = st.replies.borrow_mut().remove(&id) {
                Self::reply(tx, result);
            }
        }
        if st.timers.borrow_mut().remove(&id).is_some() {
            st.timer_queue.cancel(id);
        }
    }

    fn reply(tx: Sender<JV>, result: Result<Out, String>) {
        let _ = tx.send(response(result.map(Out::into_json)));
    }

    pub fn cancel_reply(&self, id: u64) {
        let _g = self.enter();
        if self.st.replies.borrow_mut().remove(&id).is_some() {
            let _ = self.lua_rpc("cancel", json!({ "id": id }));
        }
    }

    pub fn call(&self, client: Client, method: &str, args: JV) -> Result<Out, String> {
        let _g = self.enter();
        let st = &*self.st;
        let lua = self.lua();
        let s = |k: &str| {
            args.get(k)
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string()
        };
        let n = |k: &str| args.get(k).and_then(|v| v.as_u64()).unwrap_or(0);
        let index = || {
            args.get("index")
                .and_then(|v| v.as_u64())
                .map(|v| v as usize)
                .ok_or("missing index")
        };
        let j = Out::Json;
        match method {
            "query" => {
                if client == Client::Ui
                    && args["collapsed"] == true
                    && s("text").is_empty()
                    && st.views.borrow().is_empty()
                {
                    engine::cancel_inactive(st, client, &[]);
                    st.query_text.borrow_mut().clear();
                    let mut results = st.results.borrow_mut();
                    let slot = &mut results[client as usize];
                    slot.gen += 1;
                    slot.view = st.view_gen.get();
                    slot.refs.clear();
                    st.ui_dirty.set(false);
                    st.view_dirty.set(false);
                    return Ok(j(
                        json!({ "gen": slot.gen, "items": [], "total": 0, "scanned": 0,
                        "errors": st.errors.borrow().len(), "view": engine::view_info(st) }),
                    ));
                }
                let limit = args
                    .get("limit")
                    .and_then(|v| v.as_u64())
                    .map(|v| v as usize);
                Ok(Out::Raw(engine::query(
                    &lua,
                    st,
                    client,
                    &s("text"),
                    limit,
                    n("view"),
                )))
            }
            "activate" | "view.actions.activate" => {
                let path = args
                    .get("path")
                    .and_then(|p| p.as_array())
                    .map(|a| {
                        a.iter()
                            .map(|v| v.as_u64().map(|v| v as usize).ok_or("invalid action path"))
                            .collect::<Result<Vec<_>, _>>()
                    })
                    .transpose()?
                    .unwrap_or_default();
                if method == "activate" {
                    engine::activate(&lua, st, client, index()?, n("gen"), &path, &s("key")).map(j)
                } else {
                    engine::activate_action(st, client, n("id"), &path).map(j)
                }
            }
            "view.actions" => engine::open_actions(&lua, st, client, index()?, n("gen")).map(j),
            "view.actions.close" => {
                engine::close_actions(st, client, n("id"));
                Ok(j(JV::Null))
            }
            "detail" => Ok(j(engine::detail(
                &lua,
                st,
                client,
                index()?,
                n("gen"),
                args["preview"] != false,
            ))),
            "preview" => Ok(j(engine::preview(&lua, st, client, index()?, n("gen")))),
            "view.pop" => {
                let text = engine::pop_view(&lua, st);
                st.view_dirty.set(false);
                Ok(j(
                    json!({ "popped": text.is_some(), "text": text.unwrap_or_default(), "view": engine::view_info(st) }),
                ))
            }
            "view.reset" => {
                engine::reset_views(&lua, st);
                st.view_dirty.set(false);
                Ok(j(engine::view_info(st)))
            }
            "view.info" => Ok(j(engine::view_info(st))),
            "alias.conflicts" => Ok(j(engine::alias_conflicts(
                &lua,
                st,
                args["cached_only"] != true,
            ))),
            "config.schema" => Ok(j(st.options.borrow().schema())),
            "config.choices" => match s("provider").as_str() {
                "apps" => {
                    let (apps, _) = if st.headless() {
                        apps::list_wait()
                    } else {
                        apps::list()
                    };
                    Ok(j(JV::Array(
                        apps.iter()
                            .map(|a| {
                                json!({
                                    "value": a.name, "title": a.name, "path": a.path
                                })
                            })
                            .collect(),
                    )))
                }
                "packages" => {
                    let packages = self.lua_rpc("packages", JV::Null)?;
                    Ok(j(JV::Array(packages.as_array().into_iter().flatten()
                        .filter(|p| !matches!(p["name"].as_str(), Some("user" | "zwei")))
                        .map(|p| json!({ "value": p["install_name"].as_str().or_else(|| p["name"].as_str()), "title": p["title"] })).collect())))
                }
                "sources" => Ok(j(JV::Array(
                    st.sources
                        .borrow()
                        .iter()
                        .filter(|s| !s.name.starts_with("view:"))
                        .map(|s| json!({ "value": s.name, "title": s.title }))
                        .collect(),
                ))),
                _ => Ok(j(json!([]))),
            },
            "config.get" => config_get(&st.options.borrow(), &args).map(j),
            "config.source" if client == Client::Ui => {
                if st.depth.get() > 1 {
                    return Err("Zwei is busy. Save again in a moment.".into());
                }
                st.options.borrow_mut().save_source(
                    &s("target"),
                    args["expected"].as_str(),
                    args["text"].as_str().ok_or("Missing init.lua text.")?,
                )?;
                st.reload_pending.set(true);
                Ok(j(json!({ "saved": true })))
            }
            "config.reset_managed" if client == Client::Ui => {
                let keys: Vec<String> = serde_json::from_value(args["keys"].clone())
                    .map_err(|_| "Choose settings to reset.")?;
                st.options.borrow_mut().reset_managed(&keys)?;
                for key in keys {
                    engine::option_changed(st, &key);
                    let _ = self.lua_rpc("option.changed", json!({ "key": key }));
                }
                Ok(j(json!({ "saved": true })))
            }
            "config.set" | "config.unset" => {
                let key = s("key");
                if method == "config.set" {
                    let value = args.get("value").cloned().unwrap_or(JV::Null);
                    st.options.borrow_mut().set(&key, value, true)?;
                } else if st.options.borrow_mut().unset(&key)? {
                    st.reload_pending.set(true);
                }
                engine::option_changed(st, &key);
                let _ = self.lua_rpc("option.changed", json!({ "key": key }));
                let opts = st.options.borrow();
                Ok(j(
                    json!({ "key": key, "value": opts.get(&key), "origin": opts.origin(&key) }),
                ))
            }
            "config.render" => Ok(j(JV::String(st.options.borrow().render()))),
            "packages.enable" | "packages.disable" => {
                let name = s("name");
                let feature = self.lua_rpc("packages.feature_owner", json!({ "name": name }))?;
                let feature = feature.as_str();
                let target = feature.unwrap_or(&name);
                let list = self.lua_rpc("packages", JV::Null)?;
                let pkg = list
                    .as_array()
                    .into_iter()
                    .flatten()
                    .find(|p| {
                        p["name"] == target || (feature.is_none() && p["install_name"] == target)
                    })
                    .ok_or_else(|| {
                        format!("Package `{name}` was not found. Run `zwei pkg list`.")
                    })?;
                let owner = pkg["name"].as_str().unwrap_or(target);
                let id = if feature.is_some() {
                    &name
                } else {
                    pkg["install_name"].as_str().unwrap_or(owner)
                };
                let enable = method == "packages.enable";
                let external = feature.is_none() && pkg["plugin"] == true;
                let activating =
                    enable && external && (pkg["enabled"] != true || pkg["load_error"] == true);
                if activating && client == Client::Ui && st.depth.get() > 1 {
                    st.spawner.post(Box::new(move |core| {
                        if let Err(error) = core.call(Client::Remote, "packages.enable", args) {
                            core.st
                                .host_call("ui.toast", &json!({ "text": error, "kind": "error" }));
                        }
                    }));
                    return Ok(j(json!({ "started": true })));
                }
                let mut disabled: Vec<String> = st
                    .opt("packages.disabled")
                    .as_array()
                    .map(|a| {
                        a.iter()
                            .filter_map(|v| v.as_str().map(String::from))
                            .collect()
                    })
                    .unwrap_or_default();
                disabled.retain(|d| d != id && (feature.is_some() || d != owner));
                if !enable {
                    disabled.push(id.to_owned());
                    if external && pkg["enabled"] == true && pkg["load_error"] != true {
                        if let Err(e) = packages::remember_disabled(&st.paths, id, pkg) {
                            st.log("warn", &e);
                        }
                    }
                }
                let mut activated = None;
                if activating {
                    self.reload_with_package(Some((id, owner)));
                    let loaded = self.lua_rpc("packages", JV::Null).unwrap_or(JV::Null);
                    let row = loaded
                        .as_array()
                        .into_iter()
                        .flatten()
                        .find(|p| p["install_name"] == id);
                    let failure = match row {
                        Some(p) if p["enabled"] == true && p["load_error"] != true => None,
                        p => Some(
                            p.and_then(|p| p["reason"].as_str())
                                .unwrap_or("Package did not load"),
                        ),
                    };
                    if let Some(error) = failure {
                        if pkg["enabled"] != true {
                            let mut metadata = pkg.clone();
                            metadata["load_reason"] = json!(error);
                            if let Err(e) = packages::remember_disabled(&st.paths, id, &metadata) {
                                st.log("warn", &e);
                            }
                            self.reload();
                        }
                        return Err(format!("Could not enable package `{id}`: {error}"));
                    }
                    activated = row.cloned();
                }
                let saved = st
                    .options
                    .borrow_mut()
                    .set("packages.disabled", json!(disabled), true);
                if saved.is_err() && activating {
                    self.reload();
                }
                saved?;
                if let Some(metadata) = activated {
                    if let Err(e) = packages::remember_disabled(&st.paths, id, &metadata) {
                        st.log("warn", &e);
                    }
                }
                st.flush();
                if !activating {
                    st.reload_pending.set(true);
                }
                Ok(j(json!({ "name": name, "enabled": enable })))
            }
            "reload" => {
                // The CLI and agents read errors next, so they get the reload done first.
                if matches!(client, Client::Remote) {
                    st.reload_pending.set(false);
                    self.reload();
                    return Ok(j(json!({ "reloaded": true })));
                }
                st.reload_pending.set(true);
                Ok(j(json!({ "reloading": true })))
            }
            "eval" => {
                let code = s("code");
                let f = lua
                    .load(format!("return {code}"))
                    .set_name("=eval")
                    .into_function()
                    .or_else(|_| lua.load(&code).set_name("=eval").into_function())
                    .map_err(|e| e.to_string())?;
                let vals: MultiValue = f.call(()).map_err(|e| e.to_string())?;
                let inspect: Option<Function> = lua
                    .globals()
                    .get::<Table>("zwei")
                    .ok()
                    .and_then(|z| z.get("inspect").ok());
                let out: Vec<JV> = vals
                    .iter()
                    .map(|v| match (v, &inspect) {
                        (
                            LV::Table(_) | LV::Function(_) | LV::UserData(_) | LV::Thread(_),
                            Some(i),
                        ) => JV::String(i.call::<String>(v.clone()).unwrap_or_default()),
                        (other, _) => to_json(other),
                    })
                    .collect();
                Ok(j(match out.len() {
                    0 => JV::Null,
                    1 => out.into_iter().next().unwrap(),
                    _ => JV::Array(out),
                }))
            }
            "host.reply" => {
                let id = n("id");
                self.finish(
                    id,
                    st.epoch.get(),
                    vec![args.get("value").cloned().unwrap_or(JV::Null)],
                    true,
                );
                Ok(j(JV::Null))
            }
            "gc" => {
                lua.expire_registry_values();
                st.flush();
                if client == Client::Ui {
                    let _ = lua.gc_step();
                } else {
                    let _ = lua.gc_collect();
                    writer::sync();
                }
                Ok(j(json!(lua.used_memory())))
            }
            "search.sources" => {
                let rows: Vec<_> = st
                    .sources
                    .borrow()
                    .iter()
                    .filter(|s| s.root || !s.prefix.is_empty())
                    .map(|s| {
                        json!({ "name": s.name, "title": s.title,
                        "root": s.root && s.prefix.is_empty(), "fallback": s.fallback })
                    })
                    .collect();
                Ok(j(json!(rows)))
            }
            "status" => {
                let (count, items) = {
                    let sources = st.sources.borrow();
                    (
                        sources.len(),
                        sources.iter().map(|s| s.items.len()).sum::<usize>(),
                    )
                };
                let p = &st.paths;
                let host = st.host_call("status", &JV::Null);
                Ok(j(json!({
                    "version": VERSION, "pid": std::process::id(), "headless": st.headless(),
                    "uptime": st.started.elapsed().as_secs(), "sources": count, "items": items,
                    "lua_kb": lua.used_memory() / 1024, "errors": *st.errors.borrow(),
                    "paths": { "config": p.config, "data": p.data, "plugins": p.plugins, "init": p.init_lua, "log": p.log, "types": p.types },
                    "host": host,
                })))
            }
            "log" => Ok(j(json!(st
                .log
                .borrow()
                .iter()
                .cloned()
                .collect::<Vec<_>>()))),
            "flow.metadata" => flow::edit_meta(&s("source"), &s("key"), &args["value"])
                .map(|src| j(JV::String(src))),
            "flow.parse" => {
                let src = match args.get("path").and_then(|p| p.as_str()) {
                    Some(p) => flow_file::read(&flow_file::path(p)?)?.0,
                    None => s("source"),
                };
                Ok(j(flow::parse(&src)))
            }
            "pkg.new" => crate::packages::scaffold(&st.paths, &s("name")).map(j),
            "pkg.source" => {
                let requested = s("name");
                let owner = self.lua_rpc("packages.feature_owner", json!({ "name": requested }))?;
                let name = owner.as_str().unwrap_or(&requested).to_owned();
                let files = runtime::package_files(&name);
                if files.is_empty() || name.contains('/') || name.contains("..") {
                    return Err(format!("no builtin package `{name}`"));
                }
                let dir = st.paths.data.join("source").join(&name);
                for (rel, src) in &files {
                    let path = dir.join(rel);
                    runtime::write_readonly(&path, src)
                        .map_err(|e| format!("{}: {e}", path.display()))?;
                }
                Ok(j(json!({ "dir": dir, "main": dir.join("init.lua") })))
            }
            "flow.render" => flow::render_edit(&args["graph"], args["source"].as_str())
                .map(|source| j(JV::String(source))),
            "flow.read" => {
                let path = flow_file::path(&s("path"))?;
                let (source, revision) = flow_file::read(&path)?;
                Ok(j(json!({ "source": source, "revision": revision })))
            }
            "flow.save" => {
                let path = flow_file::path(&s("path"))?;
                let src = match args.get("graph") {
                    Some(g) if g.is_object() => flow::render(g)?,
                    Some(g) if !g.is_null() => {
                        return Err("Workflow graph must be an object.".into())
                    }
                    _ => args
                        .get("source")
                        .and_then(JV::as_str)
                        .ok_or("Supply workflow source or a graph.")?
                        .to_owned(),
                };
                let expected = match args.get("revision") {
                    Some(JV::String(rev)) if !rev.is_empty() => {
                        flow_file::Expected::Revision(Some(rev.clone()))
                    }
                    Some(JV::Null) => flow_file::Expected::Revision(None),
                    None => flow_file::Expected::AtStart,
                    _ => return Err("Invalid workflow revision.".into()),
                };
                let temp = flow_file::Save::stage(&path, &src, expected)?;
                let pending = RefCell::new(Some(temp));
                let save: Function = lua
                    .load("return require('zwei.flow')._save")
                    .eval()
                    .map_err(|e| e.to_string())?;
                let draft = args.get("draft").and_then(JV::as_bool).unwrap_or(false);
                let (revision, error): (Option<String>, Option<String>) = lua
                    .scope(|scope| {
                        let publish = scope.create_function(|_, ()| {
                            let result = pending
                                .borrow_mut()
                                .take()
                                .ok_or_else(|| "Workflow already saved.".to_string())
                                .and_then(flow_file::Save::publish);
                            Ok(match result {
                                Ok(revision) => (Some(revision), None),
                                Err(error) => (None, Some(error)),
                            })
                        })?;
                        save.call((
                            path.to_string_lossy().as_ref(),
                            src.as_str(),
                            draft,
                            publish,
                        ))
                    })
                    .map_err(|e| e.to_string())?;
                let revision = revision.ok_or_else(|| {
                    error
                        .clone()
                        .unwrap_or_else(|| "Workflow could not be saved.".into())
                })?;
                Ok(j(
                    json!({ "path": path, "source": src, "revision": revision, "error": error }),
                ))
            }
            "flow.run" if args.get("revision").is_some() => {
                let path = flow_file::path(&s("path"))?;
                let (source, revision) = flow_file::read(&path)?;
                if args.get("revision").and_then(JV::as_str) != Some(revision.as_str()) {
                    return Err("The workflow changed on disk. Reload it before running.".into());
                }
                let run: Function = lua
                    .load("return require('zwei.flow')._run_saved")
                    .eval()
                    .map_err(|e| e.to_string())?;
                let input = from_json(&lua, &args["input"]).map_err(|e| e.to_string())?;
                run.call::<()>((path.to_string_lossy().as_ref(), source, input))
                    .map_err(|e| e.to_string())?;
                Ok(j(JV::Null))
            }
            _ => self.lua_rpc(method, args).map(j),
        }
    }

    /// Record `target`'s frame. Returns whether it wants another frame.
    pub fn draw(&self, target: &str, w: f64, h: f64, dt: f64) -> bool {
        let _g = self.enter();
        let lua = self.lua();
        let res = self.st.canvas.record(w as f32, h as f32, || {
            let zwei: Table = lua.globals().get("zwei")?;
            let draw: Function = zwei.get("_draw")?;
            draw.call::<bool>((target, w, h, dt))
        });
        match res {
            Ok(more) => more,
            Err(e) => {
                self.st.report(&format!("draw {target}"), &e.to_string());
                false
            }
        }
    }
}

fn config_get(opts: &options::Options, args: &JV) -> Result<JV, String> {
    if let Some(key) = args["key"].as_str().filter(|s| !s.is_empty()) {
        return opts
            .def(key)
            .map(|d| opts.describe(d))
            .ok_or_else(|| opts.unknown(key));
    }
    let value = opts.projection(args["theme"].as_str())?;
    let mut map = serde_json::Map::new();
    if let Some(keys) = args.get("keys") {
        for key in keys.as_array().ok_or("keys must be an array")? {
            let key = key.as_str().ok_or("keys must contain option names")?;
            if let Some(d) = opts.def(key) {
                map.insert(d.key.clone(), value(d));
            }
        }
    }
    let prefixes = if let Some(prefixes) = args.get("prefixes") {
        prefixes
            .as_array()
            .ok_or("prefixes must be an array")?
            .iter()
            .map(|v| v.as_str().ok_or("prefixes must contain strings"))
            .collect::<Result<Vec<_>, _>>()?
    } else if args.get("keys").is_none() {
        vec![args["prefix"].as_str().unwrap_or_default()]
    } else {
        return Ok(JV::Object(map));
    };
    for d in &opts.defs {
        if prefixes.iter().any(|p| d.key.starts_with(p)) {
            map.insert(d.key.clone(), value(d));
        }
    }
    Ok(JV::Object(map))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preview_changes_only_inherited_values_and_never_persists() {
        let mut opts = options::Options::new(Default::default());
        for (key, kind, value) in [
            ("appearance.theme", "enum", json!("normal")),
            ("appearance.icons", "bool", json!(true)),
            ("appearance.footer", "bool", json!(true)),
            ("appearance.width", "int", json!(600)),
            ("vault", "credential", json!("")),
        ] {
            opts.define(options::OptionDef {
                key: key.into(),
                kind: kind.into(),
                default: value,
                ..Default::default()
            });
        }
        opts.define_theme(
            "normal",
            serde_json::from_value(json!({"appearance.icons": false})).unwrap(),
        );
        opts.define_theme(
            "other",
            serde_json::from_value(
                json!({"appearance.footer": false, "appearance.width": 760, "vault":"secret"}),
            )
            .unwrap(),
        );
        opts.load_user(json!({"appearance":{"width":700}}), true);
        let before = config_get(&opts, &JV::Null).unwrap();
        let draft = config_get(&opts, &json!({"theme":"other"})).unwrap();
        assert_eq!(before["appearance.icons"], false);
        assert_eq!(draft["appearance.icons"], true);
        assert_eq!(draft["appearance.theme"], "other");
        assert_eq!(draft["appearance.footer"], false);
        assert_eq!(draft["appearance.width"], 700);
        assert_eq!(draft["vault"], JV::Null);
        assert!(config_get(&opts, &json!({"theme":"missing"})).is_err());
        assert_eq!(config_get(&opts, &JV::Null).unwrap(), before);
    }

    #[test]
    fn config_projections_select_requested_public_values_only() {
        let mut opts = options::Options::new(Default::default());
        for (key, kind) in [
            ("app.secret", "credential"),
            ("app.name", "string"),
            ("title", "string"),
            ("snippets", "string"),
        ] {
            opts.define(options::OptionDef {
                key: key.into(),
                kind: kind.into(),
                default: json!("test"),
                ..Default::default()
            });
        }
        let get = |args| config_get(&opts, &args).unwrap();
        assert_eq!(get(json!({"keys":[]})), json!({}));
        assert_eq!(
            get(json!({"keys":["missing","title"]})),
            json!({"title":"test"})
        );
        assert_eq!(
            get(json!({"prefix":"app."})),
            json!({"app.name":"test","app.secret":null})
        );
        assert_eq!(
            get(json!({"prefixes":["app."],"keys":["title"]})),
            json!({"app.name":"test","app.secret":null,"title":"test"})
        );
        assert_eq!(get(JV::Null)["snippets"], "test");
        assert!(config_get(&opts, &json!({"prefixes":[false]})).is_err());
    }
}
