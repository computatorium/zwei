//! Natives behind the `zwei` Lua library (`_zwei_native`). The public API is
//! assembled in Lua on top of these (lua/zwei).
use crate::conv::{bool_field, from_json, num_field, str_field, to_json};
use crate::options::{OptionDef, Page};
use crate::state::{ChildPid, Proc, State, Timer};
use crate::{apps, engine, packages, power, runtime, worker};
use mlua::{Function, Lua, MultiValue, Table, Value as LV};
use nucleo_matcher::pattern::{AtomKind, CaseMatching, Normalization, Pattern};
use nucleo_matcher::{Matcher, Utf32String};
use serde_json::{json, Value as JV};
use std::cell::{OnceCell, RefCell};
use std::cmp::{Ordering as CmpOrdering, Reverse};
use std::collections::BinaryHeap;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant};
use unicode_segmentation::UnicodeSegmentation;

/// Longest line passed on from a child's output.
const MAX_LINE: u64 = 1 << 20;

fn rt<E: std::fmt::Display>(e: E) -> mlua::Error {
    mlua::Error::runtime(e.to_string())
}

fn fail(lua: &Lua, e: impl std::fmt::Display) -> mlua::Result<(LV, LV)> {
    Ok((LV::Nil, LV::String(lua.create_string(e.to_string())?)))
}

fn command(cmd: &LV, opts: Option<&Table>) -> mlua::Result<(Command, Option<Vec<u8>>, f64)> {
    let mut c = match cmd {
        LV::String(s) => {
            let mut c = Command::new("/bin/sh");
            c.arg("-c").arg(s.to_string_lossy());
            c
        }
        LV::Table(t) => {
            let argv: Vec<String> = t
                .sequence_values::<LV>()
                .flatten()
                .map(|v| match v {
                    LV::String(s) => s.to_string_lossy(),
                    other => other.to_string().unwrap_or_default(),
                })
                .collect();
            let Some((prog, rest)) = argv.split_first() else {
                return Err(rt("empty command"));
            };
            let mut c = Command::new(prog);
            c.args(rest);
            c
        }
        _ => return Err(rt("a command is a string or a list of arguments")),
    };
    c.env("PATH", crate::shellpath::get());
    let (mut stdin, mut timeout) = (None, 0.0);
    if let Some(o) = opts {
        let cwd = str_field(o, "cwd");
        if !cwd.is_empty() {
            c.current_dir(crate::paths::expand(&cwd));
        }
        if let Ok(LV::Table(env)) = o.raw_get::<LV>("env") {
            for (k, v) in env.pairs::<String, String>().flatten() {
                c.env(k, v);
            }
        }
        if let Ok(LV::String(s)) = o.raw_get::<LV>("stdin") {
            stdin = Some(s.as_bytes().to_vec());
        }
        timeout = num_field(o, "timeout").unwrap_or(0.0);
    }
    // A timeout must stop everything the command started, so it needs its own group.
    if !terminal() || timeout > 0.0 {
        c.process_group(0);
    }
    Ok((c, stdin, timeout))
}

/// Whether this process has a terminal. There children stay in its foreground group, so their
/// password prompts work and Ctrl-C reaches them; elsewhere each leads a group that stops as one.
fn terminal() -> bool {
    static TTY: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *TTY.get_or_init(|| std::fs::File::open("/dev/tty").is_ok())
}

/// A pipe read on its own thread, so a grandchild that keeps it open can't hold up the caller.
struct Drain {
    buf: Arc<Mutex<Vec<u8>>>,
    done: mpsc::Receiver<std::io::Result<()>>,
}

fn drain(pipe: Option<impl Read + Send + 'static>) -> Drain {
    let (buf, (tx, done)) = (Arc::new(Mutex::new(Vec::new())), mpsc::channel());
    let Some(mut r) = pipe else {
        let _ = tx.send(Ok(()));
        return Drain { buf, done };
    };
    let out = buf.clone();
    std::thread::spawn(move || {
        let mut chunk = [0u8; 16 << 10];
        let res = loop {
            match r.read(&mut chunk) {
                Ok(0) => break Ok(()),
                Ok(n) => lock(&out).extend_from_slice(&chunk[..n]),
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                Err(e) => break Err(e),
            }
        };
        let _ = tx.send(res);
    });
    Drain { buf, done }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl Drain {
    /// After the child exits: wait for EOF while output still flows, at most two seconds.
    fn take(self) -> std::io::Result<Vec<u8>> {
        let end = Instant::now() + Duration::from_secs(2);
        let mut seen = usize::MAX;
        loop {
            match self.done.recv_timeout(Duration::from_millis(100)) {
                Ok(Err(e)) => return Err(e),
                Ok(Ok(())) | Err(mpsc::RecvTimeoutError::Disconnected) => break,
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    let len = lock(&self.buf).len();
                    if len == seen || Instant::now() >= end {
                        break;
                    }
                    seen = len;
                }
            }
        }
        Ok(std::mem::take(&mut *lock(&self.buf)))
    }
}

/// Drain both pipes while the child is running, then retire its PID and reap it.
fn collect(
    mut child: Child,
    pid: ChildPid,
    stdin: Option<Vec<u8>>,
    timeout: f64,
    records: Option<usize>,
) -> JV {
    if let (Some(data), Some(mut pipe)) = (stdin, child.stdin.take()) {
        std::thread::spawn(move || {
            let _ = pipe.write_all(&data);
        });
    }
    let (done, rx) = mpsc::channel::<()>();
    let deadline = (timeout > 0.0).then(|| {
        let pid = pid.clone();
        std::thread::spawn(move || {
            rx.recv_timeout(crate::state::secs(timeout)) == Err(mpsc::RecvTimeoutError::Timeout)
                && pid.signal(libc::SIGKILL)
        })
    });
    let stderr = drain(child.stderr.take());
    let mut capped = false;
    let (stdout, rest) = match (records, child.stdout.take()) {
        (Some(limit), Some(pipe)) => {
            let mut reader = BufReader::new(pipe);
            let mut bytes = Vec::new();
            let mut valid = 0;
            for i in 0..limit {
                match reader.read_until(0, &mut bytes) {
                    Ok(n) if n > 0 && bytes.last() == Some(&0) => valid = bytes.len(),
                    _ => break,
                }
                if i + 1 == limit {
                    capped = true;
                    pid.signal(libc::SIGKILL);
                }
            }
            bytes.truncate(valid);
            (Some(Ok(bytes)), None)
        }
        (_, pipe) => (None, Some(drain(pipe))),
    };
    let status = pid.wait(&mut child);
    drop(done);
    let timed_out = deadline.is_some_and(|t| t.join().unwrap_or(false));
    let stdout = stdout.unwrap_or_else(|| rest.map_or(Ok(Vec::new()), Drain::take));
    let stderr = stderr.take();
    match (status, stdout, stderr) {
        (Ok(status), Ok(stdout), Ok(stderr)) => {
            let stderr = if timed_out {
                format!("timed out after {timeout}s")
            } else {
                String::from_utf8_lossy(&stderr).into_owned()
            };
            json!({
                "ok": capped || status.success(), "code": status.code().unwrap_or(-1),
                "stdout": String::from_utf8_lossy(&stdout), "stderr": stderr,
            })
        }
        (Err(e), _, _) | (_, Err(e), _) | (_, _, Err(e)) => {
            json!({ "ok": false, "code": -1, "stdout": "", "stderr": e.to_string() })
        }
    }
}

fn piped(c: &mut Command, stdin: bool) {
    c.stdin(if stdin { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
}

fn spawn_failed(e: std::io::Error) -> JV {
    json!({ "ok": false, "code": 127, "stdout": "", "stderr": e.to_string() })
}

fn option_def(st: &State, t: &Table) -> mlua::Result<OptionDef> {
    let key = str_field(t, "key");
    if key.is_empty() {
        return Err(rt("an option needs a key"));
    }
    let default = to_json(&t.raw_get::<LV>("default")?);
    let mut kind = str_field(t, "type");
    let mut choices = Vec::new();
    let mut choice_titles = std::collections::HashMap::new();
    let supplied = match t.raw_get::<LV>("choices")? {
        LV::Function(f) => LV::Table(f.call::<Table>(())?),
        value => value,
    };
    if let LV::Table(c) = supplied {
        for choice in c.sequence_values::<LV>().flatten() {
            let (value, title) = match choice {
                LV::String(s) => (s.to_string_lossy(), String::new()),
                LV::Table(choice) => (
                    choice.raw_get::<String>("value")?,
                    str_field(&choice, "title"),
                ),
                _ => continue,
            };
            if !choices.contains(&value) {
                if !title.is_empty() {
                    choice_titles.insert(value.clone(), title);
                }
                choices.push(value);
            }
        }
    }
    if kind.is_empty() {
        kind = match &default {
            JV::Bool(_) => "bool",
            _ if t.contains_key("choices")? => "enum",
            JV::Number(n) if n.is_i64() => "int",
            JV::Number(_) => "number",
            JV::Array(_) => "list",
            JV::Object(o) if o.is_empty() => "list",
            JV::Object(_) => "map",
            _ => "string",
        }
        .to_string();
    }
    let mut def = OptionDef {
        key,
        kind,
        default,
        title: str_field(t, "title"),
        choices,
        choice_titles,
        provider: str_field(t, "provider"),
        min: num_field(t, "min"),
        max: num_field(t, "max"),
        step: num_field(t, "step"),
        unit: str_field(t, "unit"),
        group: str_field(t, "group"),
        page: str_field(t, "page"),
        tab: str_field(t, "tab"),
        subgroup: str_field(t, "subgroup"),
        order: num_field(t, "order").unwrap_or(0.0) as i64,
        package: st.owner.borrow().clone(),
        hidden: bool_field(t, "hidden") == Some(true),
    };
    def.default = match def.kind.as_str() {
        "multiselect" => crate::options::coerce(&def, def.default.clone()).map_err(rt)?,
        "list" if !def.default.is_array() => json!([]),
        "map" if !def.default.is_object() => json!({}),
        _ => crate::options::coerce(&def, def.default.clone()).unwrap_or(def.default.clone()),
    };
    Ok(def)
}

pub fn install(lua: &Lua, st: &Rc<State>) -> mlua::Result<()> {
    let n = lua.create_table()?;

    macro_rules! native {
        ($name:literal, |$l:ident, $s:ident, $args:tt : $ty:ty| $body:expr) => {{
            let state = st.clone();
            n.raw_set(
                $name,
                lua.create_function(move |$l: &Lua, $args: $ty| {
                    let $s: &State = &state;
                    $body
                })?,
            )?;
        }};
    }

    native!("source", |lua, st, spec: Table| engine::register_source(
        lua, st, spec
    )
    .map(|_| ()));
    native!("source_remove", |lua, st, name: String| {
        let uid = st
            .sources
            .borrow()
            .iter()
            .find(|s| s.name == name)
            .map(|s| s.uid);
        if let Some(uid) = uid {
            engine::remove_source(lua, st, uid);
        }
        Ok(())
    });
    native!("frecency_reset", |_lua, st, _a: ()| {
        st.frecency.borrow_mut().reset().map_err(rt)?;
        st.ui_dirty.set(true);
        Ok(())
    });

    native!("refresh", |_l, st, name: Option<String>| {
        engine::mark_dirty(st, name.as_deref());
        Ok(())
    });
    native!("view_push", |lua, st, spec: Table| engine::push_view(
        lua, st, spec
    ));
    native!("view_pop", |lua, st, _a: ()| Ok(
        engine::pop_view(lua, st).is_some()
    ));
    native!("view_remove", |lua, st, id: u64| Ok(engine::View::remove(
        lua, st, id
    )));
    native!("view_id", |_l, st, _a: ()| Ok(st
        .views
        .borrow()
        .last()
        .map(|v| v.id)));
    native!("view_reset", |lua, st, _a: ()| {
        engine::reset_views(lua, st);
        Ok(())
    });
    native!("view_depth", |_l, st, _a: ()| Ok(st.views.borrow().len()));
    native!("view_data", |_l, st, data: LV| {
        let data = to_json(&data);
        if let Some(v) = st.views.borrow_mut().last_mut() {
            v.data = data;
        }
        st.view_gen.set(st.view_gen.get() + 1);
        st.view_dirty.set(true);
        Ok(())
    });
    native!("query_text", |_l, st, _a: ()| Ok(st
        .query_text
        .borrow()
        .clone()));

    native!("opt_define", |_l, st, t: Table| {
        let def = option_def(st, &t)?;
        st.options.borrow_mut().define(def);
        Ok(())
    });
    native!("opt_get", |lua, st, key: String| {
        let value = {
            let opts = st.options.borrow();
            if opts.def(&key).is_none() {
                return Err(rt(opts.unknown(&key)));
            }
            opts.get(&key)
        };
        from_json(lua, &value)
    });
    native!("opt_set", |_l,
                        st,
                        (key, value, save, source, line): (
        String,
        LV,
        Option<bool>,
        Option<String>,
        Option<usize>
    )| {
        let save = save.unwrap_or(false);
        let value = to_json(&value);
        st.options.borrow_mut().set(&key, value, save).map_err(rt)?;
        if !save {
            st.options
                .borrow_mut()
                .locate(&key, source, line.unwrap_or(0));
        }

        engine::option_changed(st, &key);
        Ok(())
    });
    native!("opt_unset", |_l, st, key: String| {
        st.options.borrow_mut().reset_option(&key).map_err(rt)?;
        engine::option_changed(st, &key);
        Ok(())
    });
    native!("opt_describe", |lua, st, key: String| {
        let d = {
            let opts = st.options.borrow();
            match opts.def(&key) {
                Some(d) => opts.describe(d),
                None => return Err(rt(opts.unknown(&key))),
            }
        };
        from_json(lua, &d)
    });
    native!("opt_origin", |_l, st, key: String| Ok(st
        .options
        .borrow()
        .origin(&key)));
    native!("opt_is_group", |_l, st, prefix: String| Ok(st
        .options
        .borrow()
        .is_group(&prefix)));
    native!("opt_schema", |lua, st, _a: ()| {
        let schema = st.options.borrow().schema();
        from_json(lua, &schema)
    });
    native!(
        "opt_settings",
        |_l, st, (tree, managed): (Table, Option<bool>)| {
            let tree = to_json(&LV::Table(tree));
            st.options
                .borrow_mut()
                .load_user(tree, managed.unwrap_or(false));
            Ok(())
        }
    );
    native!("opt_block", |_l, st, _a: ()| Ok(st
        .options
        .borrow_mut()
        .startup()));
    native!("opt_page", |_l, st, t: Table| {
        st.options.borrow_mut().define_page(Page {
            id: str_field(&t, "id"),
            title: str_field(&t, "title"),
            icon: str_field(&t, "icon"),
            group: str_field(&t, "group"),
            order: num_field(&t, "order").unwrap_or(0.0) as i64,
        });
        Ok(())
    });
    native!("theme", |_l, st, (name, values): (String, Table)| {
        let map = to_json(&LV::Table(values))
            .as_object()
            .cloned()
            .unwrap_or_default();
        st.options.borrow_mut().define_theme(&name, map);
        Ok(())
    });

    native!("host", |lua, st, (op, args): (String, LV)| {
        let args = to_json(&args);
        from_json(lua, &st.host_call(&op, &args))
    });
    native!(
        "host_async",
        |lua, st, (op, args, cb): (String, LV, Function)| {
            let id = st.next_id();
            st.callbacks
                .borrow_mut()
                .insert(id, lua.create_registry_value(cb)?);
            let mut args = to_json(&args);
            if !args.is_object() {
                args = json!({});
            }
            args["_reply"] = json!(id);
            st.host_call(&op, &args);
            Ok(id)
        }
    );
    native!("headless", |_l, st, _a: ()| Ok(st.headless()));

    native!("proc_run", |lua,
                         st,
                         (cmd, opts, cb): (
        LV,
        Option<Table>,
        Function
    )| {
        let (mut c, stdin, timeout) = command(&cmd, opts.as_ref())?;
        piped(&mut c, stdin.is_some());
        let records = opts
            .as_ref()
            .and_then(|o| num_field(o, "max_nul_records"))
            .map(|n| (n as usize).clamp(1, 500));
        if records.is_some() {
            c.stderr(Stdio::null());
        }
        let id = st.next_id();
        st.callbacks
            .borrow_mut()
            .insert(id, lua.create_registry_value(cb)?);
        let (sp, epoch) = (st.spawner.clone(), st.epoch.get());
        match c.spawn() {
            Ok(child) => {
                let pid = ChildPid::new(&child);
                st.procs.borrow_mut().insert(
                    id,
                    Proc {
                        pid: pid.clone(),
                        stdin: None,
                    },
                );
                std::thread::spawn(move || {
                    let res = collect(child, pid, stdin, timeout, records);
                    sp.post(Box::new(move |core| {
                        core.st.procs.borrow_mut().remove(&id);
                        core.finish(id, epoch, vec![res], true);
                    }));
                });
            }
            Err(e) => {
                let res = spawn_failed(e);
                sp.post(Box::new(move |core| {
                    core.finish(id, epoch, vec![res], true)
                }));
            }
        }
        Ok(id)
    });
    native!(
        "proc_run_sync",
        |lua, st, (cmd, opts): (LV, Option<Table>)| {
            let (mut c, stdin, timeout) = command(&cmd, opts.as_ref())?;
            piped(&mut c, stdin.is_some());
            let (t0, prog) = (
                Instant::now(),
                c.get_program().to_string_lossy().into_owned(),
            );
            let res = match c.spawn() {
                Ok(child) => {
                    let pid = ChildPid::new(&child);
                    collect(
                        child,
                        pid,
                        stdin,
                        if timeout > 0.0 { timeout } else { 10.0 },
                        None,
                    )
                }
                Err(e) => spawn_failed(e),
            };
            let took = t0.elapsed();
            if !st.headless() && took > Duration::from_millis(250) {
                st.log(
                    "warn",
                    &format!(
                        "{prog} blocked the app for {} ms; run it with zwei.proc.run",
                        took.as_millis()
                    ),
                );
            }
            from_json(lua, &res)
        }
    );
    native!("proc_spawn", |lua,
                           st,
                           (cmd, opts, cb): (
        LV,
        Option<Table>,
        Function
    )| {
        let (mut c, _, _) = command(&cmd, opts.as_ref())?;
        let detach = opts
            .as_ref()
            .and_then(|o| o.raw_get::<Option<bool>>("detach").ok().flatten())
            .unwrap_or(false);
        if detach {
            c.process_group(0)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null());
        } else {
            piped(&mut c, true);
        }
        let mut child = c.spawn().map_err(rt)?;
        let (id, raw_pid) = (st.next_id(), child.id());
        let pid = ChildPid::new(&child);
        st.callbacks
            .borrow_mut()
            .insert(id, lua.create_registry_value(cb)?);
        if !detach {
            // Writes go through a thread so a child that stops reading can't block the caller.
            let stdin = child.stdin.take().map(|mut pipe| {
                let (tx, rx) = mpsc::channel::<Vec<u8>>();
                std::thread::spawn(move || {
                    for bytes in rx {
                        if pipe.write_all(&bytes).is_err() {
                            break;
                        }
                    }
                });
                tx
            });
            st.procs.borrow_mut().insert(
                id,
                Proc {
                    pid: pid.clone(),
                    stdin,
                },
            );
        }
        let (sp, epoch) = (st.spawner.clone(), st.epoch.get());
        let pipe = |r: Option<Box<dyn Read + Send>>, kind: &'static str| {
            let sp = sp.clone();
            r.map(|r| {
                std::thread::spawn(move || {
                    let mut reader = BufReader::new(r);
                    let mut buf = Vec::new();
                    loop {
                        buf.clear();
                        match reader.by_ref().take(MAX_LINE).read_until(b'\n', &mut buf) {
                            Ok(0) | Err(_) => break,
                            Ok(_) => {
                                let line = String::from_utf8_lossy(&buf)
                                    .trim_end_matches(['\n', '\r'])
                                    .to_string();
                                sp.post(Box::new(move |core| {
                                    core.finish(id, epoch, vec![json!(kind), json!(line)], false)
                                }));
                            }
                        }
                    }
                })
            })
        };
        let out = pipe(
            child
                .stdout
                .take()
                .map(|s| Box::new(s) as Box<dyn Read + Send>),
            "out",
        );
        let err = pipe(
            child
                .stderr
                .take()
                .map(|s| Box::new(s) as Box<dyn Read + Send>),
            "err",
        );
        let sp = sp.clone();
        std::thread::spawn(move || {
            let code = pid
                .wait(&mut child)
                .ok()
                .and_then(|s| s.code())
                .unwrap_or(-1);
            // A grandchild may keep the pipes open; don't wait for it.
            let end = Instant::now() + Duration::from_secs(2);
            while [&out, &err].into_iter().flatten().any(|t| !t.is_finished())
                && Instant::now() < end
            {
                std::thread::sleep(Duration::from_millis(20));
            }
            sp.post(Box::new(move |core| {
                core.st.procs.borrow_mut().remove(&id);
                core.finish(id, epoch, vec![json!("exit"), json!(code)], true);
            }));
        });
        Ok((id, raw_pid))
    });
    native!(
        "proc_write",
        |_l, st, (id, data): (u64, mlua::LuaString)| {
            let mut procs = st.procs.borrow_mut();
            let Some(p) = procs.get_mut(&id) else {
                return Ok(false);
            };
            let bytes = data.as_bytes();
            if bytes.is_empty() {
                return Ok(p.stdin.take().is_some());
            }
            Ok(p.stdin
                .as_ref()
                .is_some_and(|tx| tx.send(bytes.to_vec()).is_ok()))
        }
    );
    native!("proc_kill", |_l, st, (id, sig): (u64, Option<i32>)| {
        match st.procs.borrow().get(&id) {
            Some(p) => Ok(p.pid.signal(sig.unwrap_or(libc::SIGTERM))),
            None => Ok(false),
        }
    });
    native!("path", |_l, _st, _a: ()| Ok(crate::shellpath::get()));
    native!("which", |_l, _st, name: String| {
        Ok(crate::paths::which(&name).map(|p| p.to_string_lossy().into_owned()))
    });
    native!(
        "worker",
        |lua, st, (module, args, cb): (String, LV, Function)| {
            let (id, key) = (st.next_id(), lua.create_registry_value(cb)?);
            let cancel = Arc::new(AtomicBool::new(false));
            let (sp, epoch, paths, args, flag) = (
                st.spawner.clone(),
                st.epoch.get(),
                st.paths.clone(),
                to_json(&args),
                cancel.clone(),
            );
            std::thread::Builder::new()
                .name("zwei-worker".into())
                .stack_size(8 << 20)
                .spawn(move || {
                    let res = worker::run(&paths, &module, &args, flag);
                    sp.post(Box::new(move |core| {
                        core.st.workers.borrow_mut().remove(&id);
                        core.finish(id, epoch, vec![res], true);
                    }));
                })
                .map_err(rt)?;
            st.callbacks.borrow_mut().insert(id, key);
            st.workers.borrow_mut().insert(id, cancel);
            Ok(id)
        }
    );
    native!("worker_cancel", |_l, st, id: u64| {
        if let Some(flag) = st.workers.borrow().get(&id) {
            flag.store(true, Ordering::Relaxed);
        }
        st.callbacks.borrow_mut().remove(&id);
        Ok(())
    });

    native!(
        "timer",
        |lua, st, (secs, repeat, cb): (f64, bool, Function)| {
            let delay = if secs.is_finite() {
                secs.max(0.0)
            } else {
                3.0e9
            };
            let every = repeat.then_some(delay.max(0.005));
            let due = Instant::now() + crate::state::secs(delay);
            let id = st.next_id();
            st.timers.borrow_mut().insert(
                id,
                Timer::Lua {
                    cb: lua.create_registry_value(cb)?,
                    every,
                    due,
                },
            );
            st.timer_queue.at(id, st.epoch.get(), due);
            Ok(id)
        }
    );
    native!("timer_cancel", |lua, st, id: u64| {
        if let Some(Timer::Lua { cb, .. }) = st.timers.borrow_mut().remove(&id) {
            let _ = lua.remove_registry_value(cb);
            st.timer_queue.cancel(id);
        }
        Ok(())
    });
    native!("now", |_l, st, _a: ()| Ok(st
        .started
        .elapsed()
        .as_secs_f64()));

    install_pure(lua, &n, Some(st))?;
    crate::sqlite::install_async(lua, &n, st)?;

    native!("fuzzy", |lua, st, (pattern, text): (String, String)| {
        let p = Pattern::new(
            &pattern,
            CaseMatching::Ignore,
            Normalization::Smart,
            AtomKind::Fuzzy,
        );
        let hay = Utf32String::from(text);
        let mut idx = Vec::new();
        let hit = p.indices(hay.slice(..), &mut st.matcher.borrow_mut(), &mut idx);
        match hit {
            Some(score) => {
                idx.sort_unstable();
                idx.dedup();
                let t = lua.create_sequence_from(idx.into_iter().map(|i| i + 1))?;
                Ok((LV::Integer(score as i64), LV::Table(t)))
            }
            None => Ok((LV::Nil, LV::Nil)),
        }
    });
    native!("log", |_l, st, (level, msg): (String, String)| {
        st.log(&level, &msg);
        Ok(())
    });
    native!(
        "report",
        |_l, st, (origin, msg): (Option<String>, String)| {
            st.report(&origin.unwrap_or_default(), &msg);
            Ok(())
        }
    );
    native!(
        "flow_design",
        |lua, _st, src: String| match crate::flow::design(&src) {
            Some(v) => from_json(lua, &v),
            None => Ok(LV::Nil),
        }
    );
    native!(
        "flow_design_set",
        |_lua, _st, (src, tree): (String, LV)| Ok(
            match crate::flow::set_design(&src, &to_json(&tree)) {
                Ok(s) => (Some(s), None),
                Err(e) => (None, Some(e)),
            }
        )
    );
    native!("alias_key", |_lua, _st, text: String| Ok(
        engine::alias_key(&text)
    ));
    native!("workflow_match", |lua,
                               _st,
                               (names, words, text): (
        Table,
        usize,
        String
    )| {
        let mut rest = text.trim_start();
        let mut key = String::new();
        let mut best = None;
        for _ in 0..words {
            if rest.is_empty() {
                break;
            }
            let end = rest.find(char::is_whitespace).unwrap_or(rest.len());
            if !key.is_empty() {
                key.push(' ');
            }
            key.extend(rest[..end].chars().flat_map(char::to_lowercase));
            rest = rest[end..].trim_start();
            if let Some(ids) = names.raw_get::<Option<Table>>(key.as_str())? {
                best = Some((ids, (!rest.is_empty()).then_some(rest)));
            }
        }
        let (ids, arg) = match best {
            Some(hit) => hit,
            None => (lua.create_table()?, None),
        };
        Ok((ids, arg.map(|s| s.to_owned())))
    });
    native!("alias_conflicts", |lua, st, load: Option<bool>| {
        crate::conv::from_json(
            lua,
            &crate::engine::alias_conflicts(lua, st, load.unwrap_or(true)),
        )
    });
    native!("problems", |lua, st, _a: ()| {
        let list = st.errors.borrow().clone();
        lua.create_sequence_from(list)
    });
    native!("owner", |_l, st, args: MultiValue| {
        if args.is_empty() {
            let o = st.owner.borrow();
            return Ok((!o.is_empty()).then(|| o.clone()));
        }
        *st.owner.borrow_mut() = match args.front() {
            Some(LV::String(s)) => s.to_string_lossy(),
            _ => String::new(),
        };
        Ok(None)
    });

    native!("index_config", |_l, st, o: Table| {
        let list = |k: &str| -> Vec<String> {
            match o.raw_get::<LV>(k) {
                Ok(LV::Table(t)) => t.sequence_values::<String>().flatten().collect(),
                _ => Vec::new(),
            }
        };
        let mut roots: Vec<std::path::PathBuf> = list("roots")
            .iter()
            .map(|r| crate::paths::expand(r))
            .collect();
        if roots.is_empty() {
            roots = crate::index::default_roots();
        }
        let mut skip = list("skip");
        if skip.is_empty() {
            skip = crate::index::SKIP.iter().map(|s| s.to_string()).collect();
        }
        st.index.configure(crate::index::Options {
            roots,
            skip,
            hidden: o
                .raw_get::<Option<bool>>("hidden")
                .ok()
                .flatten()
                .unwrap_or(false),
            limit: num_field(&o, "limit").unwrap_or(1_500_000.0) as usize,
            depth: num_field(&o, "depth").unwrap_or(24.0).clamp(1.0, 64.0) as u8,
        });
        Ok(())
    });
    native!("index_rebuild", |_l, st, _a: ()| {
        st.index.rebuild();
        Ok(())
    });
    native!("index_touch", |_l, st, paths: Vec<String>| {
        let changed = st.index.touch(&paths);
        if changed {
            st.refresh_file_sources();
        }
        Ok(changed)
    });
    native!("index_status", |lua, st, _a: ()| {
        let (entries, scanning, built) = st.index.status();
        let t = lua.create_table()?;
        t.raw_set("entries", entries)?;
        t.raw_set("scanning", scanning)?;
        let at = built
            .and_then(|b| b.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs());
        t.raw_set("built", at)?;
        Ok(t)
    });
    native!("index_find", |lua,
                           st,
                           (q, limit, dirs, cb, client): (
        String,
        Option<usize>,
        Option<bool>,
        Function,
        Option<usize>
    )| {
        let id = st.next_id();
        st.callbacks
            .borrow_mut()
            .insert(id, lua.create_registry_value(cb)?);
        let (sp, epoch, index) = (st.spawner.clone(), st.epoch.get(), st.index.clone());
        let ticket = index.ticket(client.unwrap_or(0));
        let (limit, dirs) = (limit.unwrap_or(40).clamp(1, 500), dirs.unwrap_or(false));
        std::thread::Builder::new()
            .name("zwei-find".into())
            .spawn(move || {
                let hits = index.search_as(&q, limit, dirs, Some(ticket));
                let list: Vec<JV> =
                    hits.into_iter().map(|h| json!({ "path": h.path, "name": h.name, "dir": h.dir, "score": h.score })).collect();
                sp.post(Box::new(move |core| core.finish(id, epoch, vec![JV::Array(list)], true)));
            })
            .map_err(rt)?;
        Ok(())
    });
    native!("index_search", |lua,
                             st,
                             (q, limit, dirs): (
        String,
        Option<usize>,
        Option<bool>
    )| {
        let hits = st
            .index
            .search(&q, limit.unwrap_or(40).clamp(1, 500), dirs.unwrap_or(false));
        let t = lua.create_table_with_capacity(hits.len(), 0)?;
        for (i, h) in hits.into_iter().enumerate() {
            let e = lua.create_table_with_capacity(0, 4)?;
            e.raw_set("path", h.path)?;
            e.raw_set("name", h.name)?;
            e.raw_set("dir", h.dir)?;
            e.raw_set("score", h.score)?;
            t.raw_seti(i + 1, e)?;
        }
        Ok(t)
    });
    native!("apps_list", |lua, _st, known: Option<u64>| {
        let (list, gen) = apps::list();
        if known == Some(gen) {
            return Ok((LV::Nil, gen));
        }
        let t = lua.create_table_with_capacity(list.len(), 0)?;
        for (i, a) in list.iter().enumerate() {
            let e = lua.create_table_with_capacity(0, 2)?;
            e.raw_set("name", a.name.as_str())?;
            e.raw_set("path", a.path.as_str())?;
            t.raw_seti(i + 1, e)?;
        }
        Ok((LV::Table(t), gen))
    });
    native!("apps_gen", |_l, _st, _a: ()| Ok(apps::gen()));
    native!("apps_rescan", |_l, st, _a: ()| {
        let (sp, was) = (st.spawner.clone(), apps::gen());
        apps::rescan(Box::new(move |gen| {
            if gen != was {
                sp.post(Box::new(|core| {
                    if let Err(err) = core.lua_rpc("apps.changed", JV::Null) {
                        core.st.report("apps", &err);
                    }
                    engine::mark_dirty(&core.st, None);
                }));
            }
        }));
        Ok(())
    });
    native!("store_write", |_l,
                            st,
                            (path, value, origin): (
        String,
        LV,
        String
    )| {
        let (data, sp) = (to_json(&value), st.spawner.clone());
        crate::writer::submit(Box::new(move || {
            let res = serde_json::to_vec(&data)
                .map_err(|e| e.to_string())
                .and_then(|b| {
                    crate::writer::atomic(&crate::paths::expand(&path), &b)
                        .map_err(|e| e.to_string())
                });
            if let Err(e) = res {
                sp.post(Box::new(move |core| core.st.report(&origin, &e)));
            }
        }));
        Ok(())
    });
    native!("power_hold", |_l, st, (kind, reason): (String, String)| {
        let raw = power::assert(&kind, &reason).map_err(rt)?;
        let id = st.next_id();
        st.holds.borrow_mut().insert(id, raw);
        Ok(id)
    });
    native!("power_release", |_l, st, id: u64| {
        let raw = st.holds.borrow_mut().remove(&id);
        Ok(raw.is_some_and(power::release))
    });
    native!("power_poke", |_l, _st, reason: String| Ok(
        power::user_active(&reason)
    ));

    native!("reply", |_l, st, (id, value): (u64, LV)| {
        let tx = st.replies.borrow_mut().remove(&id);
        if let Some(tx) = tx {
            let _ = tx.send(json!({ "ok": true, "result": to_json(&value) }));
        }
        Ok(())
    });
    native!("reload", |_l, st, _a: ()| {
        st.reload_pending.set(true);
        st.spawner.post(Box::new(|_| {}));
        Ok(())
    });
    native!("packages", |lua, _st, _a: ()| lua
        .create_sequence_from(runtime::builtin_packages()));
    native!("runtime_read", |_l, _st, rel: String| Ok(runtime::file(
        &rel
    )
    .map(|s| s.into_owned())));
    native!("runtime_list", |lua, _st, prefix: String| lua
        .create_sequence_from(
            runtime::runtime_files()
                .into_iter()
                .filter(|n| n.starts_with(prefix.as_str()))
        ));
    native!("types_entries", |lua, _st, _a: ()| {
        let out = lua.create_table()?;
        for e in runtime::entries(&runtime::type_files()) {
            let t = lua.create_table()?;
            t.raw_set("name", e.name)?;
            t.raw_set("sig", e.sig)?;
            t.raw_set("doc", e.doc.join("\n"))?;
            t.raw_set("file", e.file)?;
            t.raw_set("line", e.line)?;
            out.raw_push(t)?;
        }
        Ok(out)
    });
    native!("pkg_list", |lua, st, _a: ()| from_json(
        lua,
        &packages::list(&st.paths)
    ));
    native!("pkg_disabled_info", |lua, st, name: String| from_json(
        lua,
        &packages::disabled_info(&st.paths, &name).unwrap_or(JV::Null)
    ));
    native!(
        "pkg_op",
        |lua, st, (op, arg, cb): (String, String, Function)| {
            let id = st.next_id();
            st.callbacks
                .borrow_mut()
                .insert(id, lua.create_registry_value(cb)?);
            let (sp, epoch, paths) = (st.spawner.clone(), st.epoch.get(), st.paths.clone());
            std::thread::spawn(move || {
                let res = match op.as_str() {
                    "install" => packages::install(&paths, &arg),
                    "update" => packages::update(&paths, (!arg.is_empty()).then_some(arg.as_str())),
                    "remove" => packages::remove(&paths, &arg),
                    _ => Err(format!("unknown operation `{op}`")),
                };
                let res = match res {
                    Ok(v) => json!({ "ok": true, "result": v }),
                    Err(e) => json!({ "ok": false, "error": e }),
                };
                sp.post(Box::new(move |core| {
                    core.finish(id, epoch, vec![res], true)
                }));
            });
            Ok(())
        }
    );

    let p = &st.paths;
    let paths = lua.create_table()?;
    for (k, v) in [
        ("config", &p.config),
        ("data", &p.data),
        ("plugins", &p.plugins),
        ("state", &p.state),
        ("types", &p.types),
        ("store", &p.store),
        ("init", &p.init_lua),
        ("log", &p.log),
        ("socket", &p.socket),
    ] {
        paths.raw_set(k, v.to_string_lossy().into_owned())?;
    }
    n.raw_set("paths", paths)?;
    n.raw_set("version", env!("CARGO_PKG_VERSION"))?;
    n.raw_set("pid", std::process::id())?;

    lua.globals().raw_set("_zwei_native", n)?;
    Ok(())
}

fn glob_matches(pattern: &[char], name: &[char]) -> bool {
    let (mut p, mut n) = (0, 0);
    let mut retry = None;
    while n < name.len() {
        match pattern.get(p) {
            Some('*') => {
                p += 1;
                retry = Some((p, n));
            }
            Some(&ch) if ch == '?' || ch == name[n] => {
                p += 1;
                n += 1;
            }
            _ => {
                let Some((after_star, used)) = retry else {
                    return false;
                };
                (p, n) = (after_star, used + 1);
                retry = Some((p, n));
            }
        }
    }
    pattern[p..].iter().all(|&ch| ch == '*')
}

fn glob(pattern: &str) -> Vec<String> {
    let expanded = crate::paths::expand(pattern).to_string_lossy().into_owned();
    let mut found = vec![if expanded.starts_with('/') {
        "/".to_string()
    } else {
        String::new()
    }];
    for part in expanded.split('/').filter(|p| !p.is_empty()) {
        let wild = part.contains(['*', '?']);
        let pat: Vec<char> = part.chars().collect();
        let mut next = Vec::new();
        for base in &found {
            if !wild {
                let p = format!("{base}{part}");
                if std::path::Path::new(&p).exists() {
                    next.push(p + "/");
                }
                continue;
            }
            let dir = if base.is_empty() { "." } else { base.as_str() };
            let Ok(rd) = std::fs::read_dir(dir) else {
                continue;
            };
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                let hidden = name.starts_with('.') && !part.starts_with('.');
                if !hidden && glob_matches(&pat, &name.chars().collect::<Vec<_>>()) {
                    next.push(format!("{base}{name}/"));
                }
            }
        }
        found = next;
    }
    let mut out: Vec<String> = found
        .into_iter()
        .map(|p| p.trim_end_matches('/').to_string())
        .filter(|p| !p.is_empty())
        .collect();
    out.sort();
    out
}

fn format_json_text(s: &str) -> Result<String, &'static str> {
    serde_json::from_str::<serde::de::IgnoredAny>(s).map_err(|_| "Enter valid JSON")?;
    const MAX_DEPTH: usize = 64;
    let mut out = String::with_capacity(s.len());
    let (mut depth, mut previous) = (0, '\0');
    let (mut quoted, mut escaped) = (false, false);
    for ch in s.chars() {
        if quoted {
            out.push(ch);
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                quoted = false;
            }
            continue;
        }
        if matches!(ch, ' ' | '\t' | '\r' | '\n') {
            continue;
        }
        let opening = matches!(previous, '[' | '{');
        let closing = matches!(ch, ']' | '}');
        if closing {
            depth -= 1;
        }
        if opening != closing || previous == ',' {
            out.push('\n');
            for _ in 0..depth {
                out.push_str("  ");
            }
        }
        match ch {
            '[' | '{' => {
                depth += 1;
                if depth > MAX_DEPTH {
                    return Err("JSON is nested more than 64 levels deep");
                }
            }
            '"' => quoted = true,
            _ => {}
        }
        out.push(ch);
        if ch == ':' {
            out.push(' ');
        }
        previous = ch;
    }
    Ok(out)
}

fn text_transform(op: &str, s: &str) -> Result<String, &'static str> {
    Ok(match op {
        "upper" => s.to_uppercase(),
        "lower" => s.to_lowercase(),
        "title" => {
            let mut out = String::with_capacity(s.len());
            let mut separator = false;
            for (n, part) in s.split(['_', '-']).enumerate() {
                if n != 0 && !separator {
                    out.push(' ');
                    separator = true;
                }
                if part.is_empty() {
                    continue;
                }
                separator = false;
                for word in part.split_word_bounds() {
                    if let Some((i, ch)) = word.char_indices().find(|(_, ch)| ch.is_alphabetic()) {
                        out.push_str(&word[..i]);
                        out.extend(ch.to_uppercase());
                        out.push_str(&word[i + ch.len_utf8()..]);
                    } else {
                        out.push_str(word);
                    }
                }
            }
            out
        }
        "reverse" => s.graphemes(true).rev().collect(),
        "chars" => s.graphemes(true).count().to_string(),
        "count" => {
            let chars = s.graphemes(true).count();
            let words = s.split_whitespace().count();
            let lines = s.bytes().filter(|&b| b == b'\n').count() + 1;
            let plural = |n| if n == 1 { "" } else { "s" };
            format!(
                "{chars} character{} · {words} word{} · {lines} line{}",
                plural(chars),
                plural(words),
                plural(lines)
            )
        }
        "json" => format_json_text(s)?,
        _ => return Err("Unknown text operation"),
    })
}

#[cfg(test)]
mod process_tests {
    use super::*;

    #[test]
    fn collect_retires_pid_on_exit_and_timeout() {
        for (script, timeout, success) in [
            ("printf output; printf error >&2", 5.0, true),
            ("exec /bin/sleep 30", 0.05, false),
        ] {
            let mut cmd = Command::new("/bin/sh");
            cmd.args(["-c", script]);
            piped(&mut cmd, false);
            let child = cmd.spawn().unwrap();
            let pid = ChildPid::new(&child);
            let result = collect(child, pid.clone(), None, timeout, None);
            assert_eq!(result["ok"], success);
            if success {
                assert_eq!(result["stdout"], "output");
                assert_eq!(result["stderr"], "error");
            } else {
                assert_eq!(result["stderr"], "timed out after 0.05s");
            }
            assert!(!pid.signal(0));
        }
    }

    #[test]
    fn collect_drains_large_pipes_and_caps_complete_records() {
        for (script, cap) in [
            (
                "head -c 262144 /dev/zero >&2; head -c 262144 /dev/zero",
                None,
            ),
            (r"printf 'first\0second\0third\0'", Some(2)),
        ] {
            let mut cmd = Command::new("/bin/sh");
            cmd.args(["-c", script]);
            piped(&mut cmd, false);
            let child = cmd.spawn().unwrap();
            let pid = ChildPid::new(&child);
            let result = collect(child, pid, None, 5.0, cap);
            assert_eq!(result["ok"], true);
            if cap.is_some() {
                assert_eq!(result["stdout"], "first\0second\0");
            } else {
                for stream in ["stdout", "stderr"] {
                    assert_eq!(result[stream].as_str().unwrap().len(), 262144);
                }
            }
        }
    }

    #[test]
    fn spawned_child_remains_cancelable_until_exit() {
        let mut child = Command::new("/bin/sleep").arg("30").spawn().unwrap();
        let pid = ChildPid::new(&child);
        let worker = pid.clone();
        let waiter = std::thread::spawn(move || worker.wait(&mut child).unwrap());
        assert!(pid.signal(libc::SIGTERM));
        assert!(!waiter.join().unwrap().success());
        assert!(!pid.signal(0));
    }
}

#[cfg(test)]
mod text_tests {
    use super::*;

    #[test]
    fn rank_limit_keeps_unicode_matches_and_ties_in_order() {
        let lua = Lua::new();
        let n = lua.create_table().unwrap();
        install_pure(&lua, &n, None).unwrap();
        lua.globals().set("_zwei_native", n).unwrap();
        let cancel = Arc::new(AtomicBool::new(false));
        lua.set_app_data(cancel.clone());
        lua.load(
            r#"
            local rank = _zwei_native.rank
            local items = {
                {name = 'Many Cafes', id = 1}, {name = 'Café', id = 2},
                {name = 'Café', id = 3}, {name = '世界', id = 4},
                {name = 'CAFÉ', id = 5}, {name = 'decaf', id = 6},
            }
            local all = rank('cafe', items, 'name')
            assert(#all == 4 and all[1] == items[2] and all[2] == items[3])
            for n = 0, #items do
                local top = rank('cafe', items, 'name', n)
                assert(#top == math.min(n, #all))
                for i, item in ipairs(top) do assert(item == all[i]) end
            end
            assert(rank('世界', {'Café', '世界'})[1] == '世界')
            assert(rank('cafe', {{title = 'Café'}})[1].title == 'Café')
        "#,
        )
        .exec()
        .unwrap();
        cancel.store(true, Ordering::Relaxed);
        let err = lua
            .load("return _zwei_native.rank('a', {'a'})")
            .exec()
            .unwrap_err();
        assert!(err.to_string().contains("cancelled"));
    }

    #[test]
    fn unicode_text_operations() {
        assert_eq!(
            text_transform("upper", "élève κόσμος"),
            Ok("ÉLÈVE ΚΌΣΜΟΣ".into())
        );
        assert_eq!(
            text_transform("lower", "ÉLÈVE ΚΌΣΜΟΣ"),
            Ok("élève κόσμος".into())
        );
        assert_eq!(
            text_transform("title", "élève\nκόσμος"),
            Ok("Élève\nΚόσμος".into())
        );
        assert_eq!(
            text_transform("title", "_élève--_κόσμος\n déjà-vu-"),
            Ok(" Élève Κόσμος\n Déjà Vu ".into())
        );
        assert_eq!(
            text_transform("reverse", "A🇺🇸e\u{301}B"),
            Ok("Be\u{301}🇺🇸A".into())
        );
        assert_eq!(
            text_transform("count", "e\u{301}"),
            Ok("1 character · 1 word · 1 line".into())
        );
    }

    #[test]
    fn formats_json_without_changing_its_shape() {
        assert_eq!(text_transform("json", "[]"), Ok("[]".into()));
        assert_eq!(text_transform("json", "null"), Ok("null".into()));
        assert_eq!(
            text_transform("json", r#"{"empty":[],"nested":[null,{},[]]}"#).as_deref(),
            Ok("{\n  \"empty\": [],\n  \"nested\": [\n    null,\n    {},\n    []\n  ]\n}")
        );
        assert_eq!(text_transform("json", "{"), Err("Enter valid JSON"));
    }

    #[test]
    fn formats_json_without_changing_tokens() {
        let number = "123456789012345678901234567890.000e+9999";
        let string = r#""a\"b, [ ]: \u00E9 \\""#;
        let input = format!(r#"{{"key":{number},"key":[{{}}, {string}], "a\"b": -0}}"#);
        let expected = format!(
            "{{\n  \"key\": {number},\n  \"key\": [\n    {{}},\n    {string}\n  ],\n  \"a\\\"b\": -0\n}}"
        );
        assert_eq!(text_transform("json", &input), Ok(expected));
        assert_eq!(text_transform("json", "[] true"), Err("Enter valid JSON"));
        let deep = format!("{}{}", "[".repeat(65), "]".repeat(65));
        assert_eq!(
            text_transform("json", &deep),
            Err("JSON is nested more than 64 levels deep")
        );
    }
}

struct Ranked {
    order: (Reverse<u32>, usize),
    value: LV,
}

impl PartialEq for Ranked {
    fn eq(&self, other: &Self) -> bool {
        self.order == other.order
    }
}

impl Eq for Ranked {}

impl PartialOrd for Ranked {
    fn partial_cmp(&self, other: &Self) -> Option<CmpOrdering> {
        Some(self.cmp(other))
    }
}

impl Ord for Ranked {
    fn cmp(&self, other: &Self) -> CmpOrdering {
        self.order.cmp(&other.order)
    }
}

fn rank(
    lua: &Lua,
    matcher: &RefCell<Matcher>,
    pattern: &str,
    list: &Table,
    key: &str,
    limit: Option<usize>,
) -> mlua::Result<Table> {
    let p = Pattern::new(
        pattern,
        CaseMatching::Ignore,
        Normalization::Smart,
        AtomKind::Fuzzy,
    );
    let cancel = lua
        .app_data_ref::<Arc<AtomicBool>>()
        .map(|flag| Arc::clone(&flag));
    let check_cancel = || {
        if cancel
            .as_ref()
            .is_some_and(|flag| flag.load(Ordering::Relaxed))
        {
            Err(rt("cancelled"))
        } else {
            Ok(())
        }
    };
    let mut scored = Vec::new();
    let mut best = BinaryHeap::new();
    for (i, value) in list.sequence_values::<LV>().flatten().enumerate() {
        if i % 256 == 0 {
            check_cancel()?;
        }
        let text = match &value {
            LV::String(s) => s.to_string_lossy(),
            LV::Table(t) => str_field(t, key),
            _ => continue,
        };
        let hay = Utf32String::from(text);
        let Some(score) = p.score(hay.slice(..), &mut matcher.borrow_mut()) else {
            continue;
        };
        let hit = Ranked {
            order: (Reverse(score), i),
            value,
        };
        if let Some(limit) = limit {
            if best.len() < limit {
                best.push(hit);
            } else if let Some(mut worst) = best.peek_mut().filter(|worst| hit < **worst) {
                *worst = hit;
            }
        } else {
            scored.push(hit);
        }
    }
    check_cancel()?;
    if limit.is_some() {
        scored = best.into_sorted_vec();
    } else {
        scored.sort_unstable();
    }
    lua.create_sequence_from(scored.into_iter().map(|hit| hit.value))
}

/// The natives available in both the engine and workers.
pub fn install_pure(lua: &Lua, n: &Table, st: Option<&Rc<State>>) -> mlua::Result<()> {
    macro_rules! pure {
        ($name:literal, |$l:ident, $args:tt : $ty:ty| $body:expr) => {
            n.raw_set(
                $name,
                lua.create_function(move |$l: &Lua, $args: $ty| $body)?,
            )?;
        };
    }
    let state = st.cloned();
    let worker_matcher = OnceCell::new();
    pure!("rank", |lua,
                   (pattern, list, key, limit): (
        String,
        Table,
        Option<String>,
        Option<usize>
    )| {
        if limit == Some(0) {
            return lua.create_table();
        }
        let matcher = match &state {
            Some(st) => &st.matcher,
            None => worker_matcher.get_or_init(|| RefCell::new(crate::state::new_matcher())),
        };
        rank(
            lua,
            matcher,
            &pattern,
            &list,
            key.as_deref().unwrap_or("title"),
            limit,
        )
    });
    let done = |lua: &Lua, r: std::io::Result<()>| match r {
        Ok(()) => Ok((LV::Boolean(true), LV::Nil)),
        Err(e) => fail(lua, e),
    };
    crate::sqlite::install(lua, n)?;
    pure!("expand", |_l, p: String| Ok(crate::paths::expand(&p)
        .to_string_lossy()
        .into_owned()));
    pure!("fs_read", |lua, (p, max): (String, Option<u64>)| {
        let path = crate::paths::expand(&p);
        let read = match max {
            Some(n) => std::fs::File::open(&path).and_then(|f| {
                let mut b = Vec::new();
                std::io::Read::read_to_end(&mut std::io::Read::take(f, n), &mut b).map(|_| b)
            }),
            None => std::fs::read(&path),
        };
        match read {
            Ok(b) => Ok((LV::String(lua.create_string(&b)?), LV::Nil)),
            Err(e) => fail(lua, e),
        }
    });
    pure!("fs_write", |lua,
                       (p, data, mode): (
        String,
        mlua::LuaString,
        Option<String>
    )| {
        let path = crate::paths::expand(&p);
        if let Some(dir) = path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let bytes = data.as_bytes();
        done(
            lua,
            match mode.as_deref() {
                Some("append") => std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(&path)
                    .and_then(|mut f| f.write_all(&bytes)),
                Some("atomic") => crate::writer::atomic(&path, &bytes),
                _ => std::fs::write(&path, &*bytes),
            },
        )
    });
    pure!("fs_exists", |_l, p: String| Ok(
        crate::paths::expand(&p).exists()
    ));
    pure!("fs_mkdir", |lua, p: String| done(
        lua,
        std::fs::create_dir_all(crate::paths::expand(&p))
    ));
    pure!("fs_remove", |lua, p: String| {
        let path = crate::paths::expand(&p);
        done(
            lua,
            match std::fs::symlink_metadata(&path) {
                Ok(m) if m.is_dir() => std::fs::remove_dir_all(&path),
                Ok(_) => std::fs::remove_file(&path),
                Err(e) => Err(e),
            },
        )
    });
    pure!("fs_move", |lua, (a, b): (String, String)| {
        done(
            lua,
            crate::paths::rename(&crate::paths::expand(&a), &crate::paths::expand(&b)),
        )
    });
    pure!("fs_move_exclusive", |lua, (a, b): (String, String)| {
        let result =
            crate::paths::move_exclusive(&crate::paths::expand(&a), &crate::paths::expand(&b));
        let collision = result
            .as_ref()
            .is_err_and(|e| e.kind() == std::io::ErrorKind::AlreadyExists);
        let (ok, error) = done(lua, result)?;
        Ok((ok, error, collision))
    });
    pure!("fs_copy", |lua, (a, b): (String, String)| {
        done(
            lua,
            std::fs::copy(crate::paths::expand(&a), crate::paths::expand(&b)).map(|_| ()),
        )
    });
    pure!("fs_relocate", |_lua,
                          (sources, dest, moving): (
        Vec<String>,
        String,
        bool
    )| {
        Ok(match crate::paths::relocate(&sources, &dest, moving) {
            Ok(paths) => (Some(paths), None),
            Err(err) => (None, Some(err.to_string())),
        })
    });
    pure!("fs_dir_stamp", |_lua, p: String| {
        use std::os::unix::fs::MetadataExt;
        match std::fs::metadata(crate::paths::expand(&p)) {
            Ok(m) if m.is_dir() => Ok((
                Some(format!(
                    "{}:{}:{}:{}:{}:{}",
                    m.dev(),
                    m.ino(),
                    m.mtime(),
                    m.mtime_nsec(),
                    m.ctime(),
                    m.ctime_nsec()
                )),
                None,
            )),
            Ok(_) => Ok((None, Some("This path is not a folder".to_string()))),
            Err(err) => Ok((None, Some(err.to_string()))),
        }
    });
    pure!("fs_stat", |lua, p: String| {
        let path = crate::paths::expand(&p);
        let Ok(m) = std::fs::metadata(&path) else {
            return Ok(LV::Nil);
        };
        let t = lua.create_table()?;
        t.raw_set("size", m.len())?;
        t.raw_set("dir", m.is_dir())?;
        t.raw_set(
            "link",
            std::fs::symlink_metadata(&path).is_ok_and(|l| l.file_type().is_symlink()),
        )?;
        let mtime = m
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs());
        t.raw_set("mtime", mtime.unwrap_or(0))?;
        Ok(LV::Table(t))
    });
    pure!("fs_list", |lua, p: String| {
        let dir = crate::paths::expand(&p);
        let t = lua.create_table()?;
        let rd = match std::fs::read_dir(&dir) {
            Ok(rd) => rd,
            Err(err) => return Ok((t, Some(err.to_string()))),
        };
        let mut names: Vec<(String, bool)> = rd
            .flatten()
            .map(|e| {
                let is_dir = match e.file_type() {
                    Ok(ft) if ft.is_symlink() => e.path().is_dir(),
                    Ok(ft) => ft.is_dir(),
                    Err(_) => false,
                };
                (e.file_name().to_string_lossy().into_owned(), is_dir)
            })
            .collect();
        names.sort_by_key(|a| a.0.to_lowercase());
        for (i, (name, is_dir)) in names.into_iter().enumerate() {
            let e = lua.create_table_with_capacity(0, 3)?;
            e.raw_set("path", dir.join(&name).to_string_lossy().into_owned())?;
            e.raw_set("name", name)?;
            e.raw_set("dir", is_dir)?;
            t.raw_seti(i + 1, e)?;
        }
        Ok((t, None))
    });
    pure!("fs_glob", |lua, p: String| lua
        .create_sequence_from(glob(&p)));
    pure!("text_transform", |lua, (op, s): (String, String)| {
        match text_transform(&op, &s) {
            Ok(out) => Ok((LV::String(lua.create_string(out)?), LV::Nil)),
            Err(e) => fail(lua, e),
        }
    });
    pure!("json_encode", |_l, (v, pretty): (LV, Option<bool>)| {
        let j = to_json(&v);
        let out = if pretty.unwrap_or(false) {
            serde_json::to_string_pretty(&j)
        } else {
            serde_json::to_string(&j)
        };
        out.map_err(rt)
    });
    pure!(
        "json_decode",
        |lua, s: mlua::LuaString| match serde_json::from_slice::<JV>(&s.as_bytes()) {
            Ok(v) => Ok((from_json(lua, &v)?, LV::Nil)),
            Err(e) => fail(lua, e),
        }
    );
    Ok(())
}
