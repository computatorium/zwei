//! Natives behind the `zwei` Lua library (`_zwei_native`). The public API is
//! assembled in Lua on top of these (lua/zwei).
use crate::conv::{bool_field, from_json, num_field, str_field, to_json};
use crate::options::{OptionDef, Page};
use crate::paths::edit;
use crate::state::{State, Timer};
use crate::text::transform as text_transform;
use crate::{apps, engine, packages, power, runtime, worker};
use mlua::{Function, Lua, MultiValue, Table, Value as LV};
use nucleo_matcher::pattern::{AtomKind, CaseMatching, Normalization, Pattern};
use nucleo_matcher::{Matcher, Utf32String};
use serde_json::{json, Value as JV};
use std::cell::RefCell;
use std::cmp::{Ordering as CmpOrdering, Reverse};
use std::collections::BinaryHeap;
use std::io::{self, Write};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;

mod process;
mod store;

fn rt<E: std::fmt::Display>(e: E) -> mlua::Error {
    mlua::Error::runtime(e.to_string())
}

fn fail(lua: &Lua, e: impl std::fmt::Display) -> mlua::Result<(LV, LV)> {
    Ok((LV::Nil, LV::String(lua.create_string(e.to_string())?)))
}

fn done(lua: &Lua, r: io::Result<()>) -> mlua::Result<(LV, LV)> {
    match r {
        Ok(()) => Ok((LV::Boolean(true), LV::Nil)),
        Err(e) => fail(lua, e),
    }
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
    native!("source_eligible", |_lua,
                                st,
                                (name, query): (
        String,
        Option<String>
    )| {
        Ok(engine::source_eligible(st, &name, query.as_deref()))
    });
    native!("query_prefix", |_lua, st, raw: String| Ok(
        engine::query_prefix(st, &raw)
    ));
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
    native!("frecency_forget", |_lua, st, id: String| {
        let changed = st.frecency.borrow_mut().forget(&id);
        if changed {
            st.schedule_flush();
            st.ui_dirty.set(true);
        }
        Ok(changed)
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
    native!("view_depth", |_l, st, _a: ()| Ok(st.views.borrow().len()));
    native!("query_text", |_l, st, _a: ()| Ok(st
        .query_text
        .borrow()
        .clone()));

    native!("opt_define", |_l, st, t: Table| {
        let def = option_def(st, &t)?;
        st.options.borrow_mut().define(def);
        st.search_policy.take();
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
    native!("opt_set_many", |_l, st, changes: Table| {
        let JV::Object(values) = crate::conv::checked(&LV::Table(changes))? else {
            return Err(rt("Expected a map of option keys and values"));
        };
        st.options.borrow_mut().set_many(&values).map_err(rt)?;
        for key in values.keys() {
            engine::option_changed(st, key);
        }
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
    native!("opt_types", |lua, st, _a: ()| {
        let opts = st.options.borrow();
        let list = lua.create_table_with_capacity(opts.defs.len(), 0)?;
        for d in opts.defs.iter().filter(|d| !d.hidden) {
            let row = lua.create_table_with_capacity(0, 5)?;
            row.raw_set("key", d.key.as_str())?;
            row.raw_set("type", d.kind.as_str())?;
            row.raw_set("title", d.label().as_ref())?;
            if matches!(d.kind.as_str(), "enum" | "multiselect") {
                row.raw_set("choices", lua.create_sequence_from(opts.choices(d))?)?;
            }
            if matches!(d.default, JV::Bool(_) | JV::Number(_) | JV::String(_)) {
                row.raw_set("default", from_json(lua, &d.default)?)?;
            }
            list.raw_push(row)?;
        }
        Ok(list)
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
        st.search_policy.take();
        Ok(())
    });

    native!("host", |lua, st, (op, args): (String, LV)| {
        let args = to_json(&args);
        from_json(lua, &st.host_call(&op, &args))
    });
    native!(
        "host_async",
        |lua, st, (op, args, cb): (String, LV, Function)| {
            if st.headless() {
                cb.call::<()>((LV::Nil, "Only available in the Zwei app"))?;
                return Ok(0);
            }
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
    )| process::run(lua, st, cmd, opts, cb));
    native!(
        "proc_run_sync",
        |lua, st, (cmd, opts): (LV, Option<Table>)| process::sync(lua, st, cmd, opts)
    );
    native!("proc_spawn", |lua,
                           st,
                           (cmd, opts, cb): (
        LV,
        Option<Table>,
        Function
    )| process::spawn(lua, st, cmd, opts, cb));
    native!(
        "proc_write",
        |_l, st, (id, data): (u64, mlua::LuaString)| Ok(process::write(st, id, data))
    );
    native!("proc_kill", |_l, st, (id, sig): (u64, Option<i32>)| {
        Ok(st
            .procs
            .borrow()
            .get(&id)
            .is_some_and(|p| p.pid.signal(sig.unwrap_or(libc::SIGTERM))))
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
                crate::conv::checked(&args)?,
                cancel.clone(),
            );
            worker::submit(paths, module, args, flag, move |res| {
                sp.post(Box::new(move |core| {
                    core.st.workers.borrow_mut().remove(&id);
                    core.finish_with(id, epoch, vec![res], true, crate::conv::plain);
                }));
            })
            .map_err(rt)?;
            st.callbacks.borrow_mut().insert(id, key);
            st.workers.borrow_mut().insert(id, cancel);
            Ok(id)
        }
    );
    native!("worker_cancel", |lua, st, id: u64| {
        if let Some(flag) = st.workers.borrow_mut().remove(&id) {
            worker::cancel(flag);
        }
        if let Some(key) = st.callbacks.borrow_mut().remove(&id) {
            lua.remove_registry_value(key)?;
        }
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
    install_pure(lua, &n, Some(st))?;
    crate::sqlite::install_async(lua, &n, st)?;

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
    native!("flow_create", |_lua, _st, (path, src): (String, String)| {
        use crate::flow_file::{self, Expected, Save};
        let result = flow_file::path(&path)
            .and_then(|p| Save::stage(&p, &src, Expected::Revision(None)))
            .and_then(Save::publish);
        Ok(match result {
            Ok(rev) => (Some(rev), None),
            Err(err) => (None, Some(err)),
        })
    });
    native!(
        "flow_design",
        |lua, _st, src: String| match crate::flow::design(&src) {
            Ok(Some(v)) if v.is_null() => Ok((LV::Nil, None, true)),
            Ok(Some(v)) => Ok((from_json(lua, &v)?, None, true)),
            Ok(None) => Ok((LV::Nil, None, false)),
            Err(err) => Ok((LV::Nil, Some(err), false)),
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
    native!("console_preview", |lua, _st, text: String| {
        if text.len() <= 4096 {
            if let Ok(v) = crate::console::preview(&text) {
                return Ok((true, crate::conv::from_json(lua, &v)?));
            }
        }
        Ok((false, LV::Nil))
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
        let roots = o.raw_get::<Option<Vec<String>>>("roots")?.map_or_else(
            crate::index::default_roots,
            |roots| {
                roots
                    .iter()
                    .map(|r| crate::paths::expand(r))
                    .filter(|r| {
                        r.is_absolute()
                            && !r.components().any(|c| c == std::path::Component::ParentDir)
                    })
                    .collect()
            },
        );
        let skip = o
            .raw_get::<Option<Vec<String>>>("skip")?
            .unwrap_or_else(|| crate::index::SKIP.iter().map(|s| s.to_string()).collect());
        st.index.configure(crate::index::Options {
            roots,
            skip,
            hidden: o
                .raw_get::<Option<bool>>("hidden")
                .ok()
                .flatten()
                .unwrap_or(false),
            limit: num_field(&o, "limit")
                .unwrap_or(1_500_000.0)
                .clamp(1.0, 5_000_000.0) as usize,
            depth: num_field(&o, "depth").unwrap_or(24.0).clamp(1.0, 64.0) as u8,
        });
        Ok(())
    });
    native!("index_rebuild", |_l, st, _a: ()| {
        st.index.rebuild();
        Ok(())
    });
    native!("index_touch", |_l, st, paths: Vec<String>| {
        Ok(st.index.enqueue(paths))
    });
    native!("index_status", |lua, st, _a: ()| {
        let (entries, scanning, built) = st.index.status();
        let (truncated, unreadable, unavailable) = st.index.coverage();
        let t = lua.create_table()?;
        t.raw_set("entries", entries)?;
        t.raw_set("truncated", truncated)?;
        t.raw_set("unreadable", unreadable)?;
        t.raw_set("unavailable", lua.create_sequence_from(unavailable)?)?;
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
            .map_err(|err| {
                st.callbacks.borrow_mut().remove(&id);
                rt(err)
            })?;
        Ok(())
    });
    native!("apps_list", |lua, st, known: Option<u64>| {
        let (list, gen) = if st.host.is_none() {
            apps::list_wait()
        } else {
            apps::list()
        };
        if known == Some(gen) {
            return Ok((LV::Nil, gen));
        }
        let t = lua.create_table_with_capacity(list.len(), 0)?;
        for (i, a) in list.iter().enumerate() {
            let e = lua.create_table_with_capacity(0, 2)?;
            e.raw_set("name", a.name.as_str())?;
            e.raw_set("path", a.path.as_str())?;
            e.raw_set("_real", a.real.as_deref())?;
            t.raw_seti(i + 1, e)?;
        }
        Ok((LV::Table(t), gen))
    });
    native!("apps_gen", |_l, _st, _a: ()| Ok(apps::gen()));
    native!("apps_rescan", |_l, st, _a: ()| {
        let (sp, was, epoch) = (st.spawner.clone(), apps::gen(), st.epoch.get());
        apps::rescan(Box::new(move |gen| {
            if gen != was {
                sp.post(Box::new(move |core| {
                    if core.st.epoch.get() != epoch {
                        return;
                    }
                    if let Err(err) = core.lua_rpc("apps.changed", JV::Null) {
                        core.st.report("apps", &err);
                    }
                    engine::mark_dirty(&core.st, None);
                }));
            }
        }));
        Ok(())
    });
    native!("store_sync", |_l, _st, (): ()| {
        crate::writer::sync();
        Ok(())
    });
    native!("store_load", |lua, _st, path: String| store::load(
        lua, &path
    ));
    native!("store_snapshot", |lua,
                               st,
                               (data, ns, saved): (
        LV,
        Option<String>,
        Option<i64>
    )| {
        store::snapshot(lua, st, &data, ns, saved)
    });
    native!("store_remove", |lua, _st, path: String| {
        done(
            lua,
            match std::fs::remove_file(path) {
                Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
                result => result,
            },
        )
    });
    native!("has_battery", |_l, _st, _a: ()| Ok(power::has_battery()));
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
            let _ = tx.send(crate::response(Ok(to_json(&value))));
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
        .create_sequence_from(runtime::list(&prefix)));
    native!("types_entries", |lua, _st, _a: ()| {
        let out = lua.create_table()?;
        for e in runtime::type_entries() {
            let t = lua.create_table()?;
            t.raw_set("name", e.name.as_str())?;
            t.raw_set("sig", e.sig.as_str())?;
            t.raw_set("doc", e.doc.join("\n"))?;
            t.raw_set("file", e.file.as_str())?;
            t.raw_set("line", e.line)?;
            out.raw_push(t)?;
        }
        Ok(out)
    });
    native!("pkg_list", |lua, st, _a: ()| from_json(
        lua,
        &packages::list(&st.paths)
    ));
    native!(
        "pkg_new",
        |lua, st, (name, source): (String, Option<String>)| {
            match packages::create(&st.paths, &name, source) {
                Ok(info) => Ok((from_json(lua, &info)?, LV::Nil)),
                Err(e) => fail(lua, e),
            }
        }
    );
    native!("pkg_disabled_info", |lua, st, name: String| from_json(
        lua,
        &packages::disabled_info(&st.paths, &name).unwrap_or(JV::Null)
    ));
    native!(
        "pkg_op",
        |lua, st, (op, arg, cb): (String, String, Function)| {
            let id = st.next_id();
            let callback = lua.create_registry_value(cb)?;
            let (sp, epoch, paths) = (st.spawner.clone(), st.epoch.get(), st.paths.clone());
            std::thread::Builder::new()
                .name("zwei-package".into())
                .spawn(move || {
                    let res = match op.as_str() {
                        "install" => packages::install(&paths, &arg),
                        "update" => {
                            packages::update(&paths, (!arg.is_empty()).then_some(arg.as_str()))
                        }
                        "remove" => packages::remove(&paths, &arg),
                        _ => Err(format!("unknown operation `{op}`")),
                    };
                    let res = crate::response(res);
                    sp.post(Box::new(move |core| {
                        core.finish(id, epoch, vec![res], true)
                    }));
                })
                .map_err(rt)?;
            st.callbacks.borrow_mut().insert(id, callback);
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
    let started = st.map_or_else(Instant::now, |st| st.started);
    pure!("now", |_l, _a: ()| Ok(started.elapsed().as_secs_f64()));

    let matcher = st.map_or_else(crate::state::shared_matcher, |st| st.matcher.clone());
    let fuzzy = matcher.clone();
    pure!("fuzzy", |lua, (pattern, text): (String, String)| {
        let p = Pattern::new(
            &pattern,
            CaseMatching::Ignore,
            Normalization::Smart,
            AtomKind::Fuzzy,
        );
        let hay = Utf32String::from(text);
        let mut idx = Vec::new();
        let hit = p.indices(hay.slice(..), &mut fuzzy.borrow_mut(), &mut idx);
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
        rank(
            lua,
            &matcher,
            &pattern,
            &list,
            key.as_deref().unwrap_or("title"),
            limit,
        )
    });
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
    pure!(
        "fs_target",
        |lua, (raw, existing): (String, Option<bool>)| {
            let result = if existing == Some(true) {
                edit::item(&raw)
            } else {
                edit::target(&raw)
            };
            match result.and_then(std::path::absolute) {
                Ok(p) => Ok((
                    LV::String(lua.create_string(p.as_os_str().as_encoded_bytes())?),
                    LV::Nil,
                )),
                Err(e) => fail(lua, e),
            }
        }
    );
    pure!("fs_temp", |lua, (dir, folder): (String, Option<bool>)| {
        let result = edit::folder(&dir).and_then(|dir| {
            if folder == Some(true) {
                let path = crate::writer::temp_dir(&dir)?;
                let close = edit::stage_cleanup(&path)?;
                Ok((path, Some(close)))
            } else {
                crate::writer::temp(&dir, 0o600).map(|(path, _)| (path, None))
            }
        });
        match result {
            Ok((p, cleanup)) => {
                let close = cleanup
                    .map(|close| {
                        let mut once = Some(close);
                        lua.create_function_mut(move |_, ()| {
                            if let Some(clean) = once.take() {
                                clean()
                            }
                            Ok(())
                        })
                    })
                    .transpose()?;
                Ok((
                    Some(lua.create_string(p.as_os_str().as_encoded_bytes())?),
                    None,
                    close,
                ))
            }
            Err(e) => Ok((None, Some(e.to_string()), None)),
        }
    });
    pure!("fs_write", |lua,
                       (p, data, mode): (
        String,
        mlua::LuaString,
        Option<String>
    )| {
        let path = match edit::target(&p) {
            Ok(path) => path,
            Err(e) => return fail(lua, e),
        };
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
        edit::folder(&p).and_then(std::fs::create_dir_all)
    ));
    pure!("fs_remove", |lua, p: String| done(lua, edit::remove(&p)));
    pure!("fs_move", |lua, (a, b): (String, String)| {
        done(lua, edit::move_item(&a, &b, false))
    });
    pure!("fs_move_exclusive", |lua, (a, b): (String, String)| {
        let result = edit::move_item(&a, &b, true);
        let collision = result
            .as_ref()
            .is_err_and(|e| e.kind() == std::io::ErrorKind::AlreadyExists);
        let (ok, error) = done(lua, result)?;
        Ok((ok, error, collision))
    });
    pure!("fs_copy", |lua, (a, b): (String, String)| {
        done(lua, edit::copy(&a, &b))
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
        match crate::index::folder::stamp(&crate::paths::expand(&p)) {
            Ok(stamp) => Ok((Some(stamp), None)),
            Err(err) => Ok((None, Some(err.to_string()))),
        }
    });
    pure!("fs_real", |_lua, p: String| Ok(crate::paths::expand(&p)
        .canonicalize()
        .ok()
        .and_then(|p| p.into_os_string().into_string().ok())));
    pure!("fs_stat", |lua, p: String| {
        let path = crate::paths::expand(&p);
        let Ok(m) = std::fs::metadata(&path) else {
            return Ok(LV::Nil);
        };
        let t = lua.create_table()?;
        t.raw_set("size", m.len())?;
        t.raw_set("dir", m.is_dir())?;
        t.raw_set("file", m.is_file())?;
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
    pure!("fs_list", |lua, (p, request): (String, Option<Table>)| {
        use crate::index::folder;
        let dir = crate::paths::expand(&p);
        let cancel = lua.app_data_ref::<Arc<AtomicBool>>();
        let stop = || cancel.as_ref().is_some_and(|c| c.load(Ordering::Relaxed));
        let order = if let Some(o) = &request {
            folder::Order {
                hidden: o.raw_get("hidden")?,
                folders_first: o.raw_get("folders_first")?,
                sort: o.raw_get("sort")?,
                token: o.raw_get("token")?,
            }
        } else {
            folder::Order {
                hidden: true,
                folders_first: false,
                sort: "name".into(),
                token: 0,
            }
        };
        let metadata = request.is_some() && order.sort == "name";
        let result = if request.is_some() {
            folder::snapshot(&dir, order, &stop)
        } else {
            folder::list(&dir, &order, &stop).map(Arc::new)
        };
        let items = match result {
            Ok(items) => items,
            Err(err) => return Ok((lua.create_table()?, Some(err.to_string()), None, false)),
        };
        let (mut offset, mut more) = (None, false);
        let page = if let Some(o) = &request {
            let text = str_field(o, "text");
            let mut limit = o.raw_get::<usize>("limit")?.clamp(1, 1000);
            if text.is_empty() {
                if let Some(start) = o.raw_get::<Option<usize>>("offset")? {
                    let full = o.raw_get::<usize>("full")?.min(1000);
                    if items.len() <= full {
                        limit = full.max(1);
                    }
                    offset = Some(start.min(items.len().saturating_sub(1) / limit * limit));
                }
                let first = offset.unwrap_or(0);
                more = first + limit < items.len();
                (first..items.len().min(first + limit)).collect()
            } else {
                folder::rank(&items, &text, limit, &stop)
            }
        } else {
            (0..items.len()).collect()
        };
        let t = lua.create_table_with_capacity(page.len(), 0)?;
        for (i, index) in page.into_iter().enumerate() {
            if stop() {
                return Err(rt("cancelled"));
            }
            let item = &items[index];
            let e = lua.create_table_with_capacity(0, if request.is_some() { 5 } else { 3 })?;
            e.raw_set("path", dir.join(&item.name).to_string_lossy().into_owned())?;
            e.raw_set("name", item.name.as_str())?;
            e.raw_set("dir", item.dir)?;
            if request.is_some() {
                let mut item = item.clone();
                if metadata {
                    item.metadata(&dir);
                }
                e.raw_set("mtime", item.mtime)?;
                e.raw_set("size", item.size)?;
            }
            t.raw_seti(i + 1, e)?;
        }
        Ok((t, None, offset, more))
    });
    pure!("fs_glob", |lua, p: String| lua
        .create_sequence_from(glob(&p)));
    pure!("base64", |lua, (text, decode): (mlua::LuaString, bool)| {
        let bytes = text.as_bytes();
        if decode {
            lua.create_string(crate::text::decode(&bytes))
        } else {
            lua.create_string(crate::text::encode(&bytes))
        }
    });
    #[cfg(target_vendor = "apple")]
    pure!("sha256", |lua, text: mlua::LuaString| {
        let hash =
            crate::text::sha256(&text.as_bytes()).ok_or_else(|| rt("Text too long to hash"))?;
        lua.create_string(hash)
    });
    pure!("text_transform", |lua, (op, s): (String, String)| {
        match text_transform(&op, &s) {
            Ok(out) => Ok((LV::String(lua.create_string(out)?), LV::Nil)),
            Err(e) => fail(lua, e),
        }
    });
    pure!("text_find", |_l,
                        (text, lower): (
        mlua::LuaString,
        mlua::LuaString
    )| {
        let (Ok(text), Ok(lower)) = (text.to_str(), lower.to_str()) else {
            return Ok(None);
        };
        Ok(crate::text::find_folded(&text, &lower))
    });
    pure!("json_encode", |_l, (v, pretty): (LV, Option<bool>)| {
        let j = crate::conv::checked(&v)?;
        let out = if pretty.unwrap_or(false) {
            serde_json::to_string_pretty(&j)
        } else {
            serde_json::to_string(&j)
        };
        out.map_err(rt)
    });
    n.raw_set("json_null", LV::NULL)?;
    pure!("json_decode", |lua,
                          (s, array): (
        mlua::LuaString,
        Option<Table>
    )| match serde_json::from_slice::<JV>(&s.as_bytes()) {
        Ok(v) => Ok((crate::conv::decode(lua, &v, array.as_ref())?, LV::Nil)),
        Err(e) => fail(lua, e),
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_round_trip() -> mlua::Result<()> {
        let lua = Lua::new();
        let native = lua.create_table()?;
        install_pure(&lua, &native, None)?;
        lua.globals().set("_zwei_native", native)?;
        let json: Table = lua
            .load(include_str!("../../../lua/zwei/json.lua"))
            .eval()?;
        lua.globals().set("json", json)?;
        lua.load(
            r#"
            local s = '{"a":[null,{},[],null],"b":null}'
            local v = json.decode(s)
            assert(v.b == json.null and v.a[4] == json.null and #v.a == 4)
            assert(json.encode(v.a) == '[null,{},[],null]')
            assert(json.decode(json.encode(v)).b == json.null)
            assert(json.decode('null') == json.null)
            assert(json.encode({}) == '{}')
            assert(_zwei_native.json_decode('null') == nil)
            local mixed = json.decode('[]')
            mixed.x = true
            local cycle = {}
            cycle.self = cycle
            for _, bad in ipairs({mixed, {1, x=2}, {[2]=3}, cycle, {function() end}, math.huge}) do
              assert(not pcall(json.encode, bad))
            end
            local shared = {1, 2}
            assert(json.encode({shared, shared}) == '[[1,2],[1,2]]')
        "#,
        )
        .exec()?;
        assert!(from_json(&lua, &JV::Null)?.is_nil());
        let value = json!({"payload":[false, null, [], {"key":null}, null]});
        let wire = crate::conv::plain(&lua, &value)?;
        assert_eq!(crate::conv::checked(&wire)?, value);
        Ok(())
    }

    fn probe(script: &str) -> mlua::Result<()> {
        let root = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
        let paths = crate::paths::Paths::in_dirs(root.join("config"), root.join("data"));
        paths.ensure();
        let (tx, _) = std::sync::mpsc::channel();
        let st = State::new(paths, None, crate::state::Spawner { tx, host: None });
        // SAFETY: the bundled task library needs debug.traceback. No user scripts are loaded.
        let lua = unsafe { Lua::unsafe_new() };
        crate::runtime::install(&lua, &st.paths)?;
        install(&lua, &st)?;
        lua.load("require 'zwei'").exec()?;
        let result = lua.load(script).exec();
        crate::writer::sync();
        let _ = std::fs::remove_dir_all(root);
        result
    }

    #[test]
    fn first_package_can_require_a_kit() -> mlua::Result<()> {
        probe(
            r#"
            zwei.headless = false
            _zwei_native.packages = function() return {"agenda"} end
            _zwei_native.host = function(op, a)
              if op == "app.path" and a.id == "com.apple.iCal" then return "/System/Applications/Calendar.app" end
            end
            zwei._boot()
            assert(collectgarbage("isrunning"))
            local agenda = assert(zwei.pkg.get("agenda"))
            assert(zwei.pkg.enabled("agenda"), agenda.reason)
            assert(not zwei.pkg.commands()["agenda.new_event"].item.disabled)
        "#,
        )
    }

    #[test]
    fn clipboard_expires_before_first_display_and_checks_actions_after_clear() -> mlua::Result<()> {
        probe(
            r#"
            local function noop() end
            local otp = "otpauth://totp/Example?secret=TEST"
            local now, sent = os.time()
            local h = zwei.store("clipboard")
            h.items = {{text="expired",at=now-120}, {text="recent",at=now}}
            h.pinned = {{text=otp,at=now-120}}
            zwei.opt = { clipboard = { limit=20, keep=60, max_size=2, paste=false }, clipmenu = { count=10 } }
            zwei.option = { watch=noop }
            zwei.timer = { after=function() return {stop=noop} end }
            zwei.clip = { copy=function(v, o) sent = {v,o}; return true end }
            zwei.pkg = { enabled=function() return false end }
            zwei.refresh, zwei.toast, zwei.confirm = noop, noop, function() return true end
            local function find(list, title)
              for _, row in ipairs(list) do
                if type(row) == "table" and row[1] == title then return row end
              end
              error("Missing " .. title)
            end
            local spec = require "zwei.builtin.clipboard"
            spec.setup()
            assert(#h.items == 2)
            local menu = require("zwei.builtin.clipboard.menu").bar.menu()
            assert(#h.items == 1 and menu[2][1] == "Concealed item")
            local query = spec.sources[1].query
            assert(#query("secret") == 0 and not query("is:pinned")[1].preview)
            local recent = query("recent")[1]
            find(recent.actions(), "Paste as Plain Text").run()
            assert(sent[1].text == "recent" and sent[1].plain and sent[2].paste)
            find(spec.commands, "Clear Recent Clipboard History").run()
            assert(not pcall(recent.run) and #query("") == 1)
            find(spec.commands, "Clear Clipboard History").run()
            assert(#query("") == 0)
        "#,
        )
    }

    #[test]
    fn automatic_updates_accept_json_null_but_respect_blockers() -> mlua::Result<()> {
        probe(
            r#"
            local function noop() end
            local info = zwei.json.decode([[{"available":true,"latest":"0.3.1","brew":false,"unavailable":null,"source_url":null}]])
            assert(info.unavailable == zwei.json.null)
            local run, command, seen
            package.loaded["zwei.builtin.zwei.search"] = { setup = noop }
            zwei.headless, zwei.toast, zwei.notify = false, noop, noop
            zwei.opt = { updates = { check = true, feed = "" }, notify = { enabled = false } }
            zwei.store = function() return seen end
            zwei.sys = { cli = function() return "mock" end }
            zwei.timer = { every = noop, after = function(_, f) run = f end }
            zwei.proc = {
              json = function() return info end,
              spawn = function(argv, opts) assert(opts.detach); command = table.concat(argv, " ") end,
            }
            local function check(auto)
              run, command, seen, zwei.opt.updates.auto = nil, nil, {}, auto
              package.loaded["zwei.builtin.zwei"] = nil
              require("zwei.builtin.zwei").setup()
              run()
              assert(seen.latest == info.latest)
              return command
            end
            assert(check(true) == "mock update --report --expect 0.3.1")
            assert(check(false) == nil)
            info.brew = true
            assert(check(true) == nil)
            info.brew, info.unavailable = false, "No archive"
            assert(check(true) == nil)
        "#,
        )
    }

    #[test]
    fn task_cancellation_releases_waiters_and_closes_scopes() -> mlua::Result<()> {
        probe(
            r#"
            local m, aborts, calls, closed = zwei._task, 0, 0, 0
            local function abort() aborts = aborts + 1 end
            local scope = { __close = function() closed = closed + 1 end }
            local stale
            local op = m.call(function(done) stale = done return abort end, function() calls = calls + 1 end)
            op.cancel() op.cancel() stale()
            assert(aborts == 1 and calls == 0)
            local failed = m.go(function()
              local _ <close> = setmetatable({}, scope)
              error(false)
            end)
            assert(select(2, failed:join()) and closed == 1)
            local t = m.go(function()
              local _ <close> = setmetatable({}, scope)
              m.await(function() return abort end)
            end)
            m.go(function() t:join() end):cancel()
            assert(#t.waiters == 0)
            local c = m.go(function() m.await(function() m.current():cancel() return abort end) end)
            assert(c:done() and select(2, c:join()) == 'cancelled' and aborts == 2)
            m.go(function()
              local _ <close> = setmetatable({}, scope)
              m.await(function() return abort end)
            end)
            collectgarbage()
            m.cancel_all()
            assert(t:done() and aborts == 4 and closed == 3)
        "#,
        )
    }

    #[test]
    fn stale_cache_notifies_once_and_never_repopulates_after_clear() -> mlua::Result<()> {
        probe(
            r#"
            local cache, notify, calls = zwei.store.cache, nil, 0
            local opts = {mem = true, stale = true, on_refresh = function(value, err)
              assert(value == false and not err)
              calls = calls + 1
            end}
            local function load()
              return zwei.await(function(done) notify = done end)
            end
            assert(cache("key", 0, function() return "old" end, opts) == "old")
            assert(cache("key", 0, load, opts) == "old")
            assert(cache("key", 0, error, opts) == "old")
            notify(false)
            assert(calls == 1 and zwei.store.peek("key", opts) == false)
            assert(cache("key", 0, load, opts) == false)
            zwei.store.clear("cache")
            notify(false)
            assert(calls == 1 and zwei.store.peek("key", opts) == nil)
        "#,
        )
    }

    #[test]
    fn store_retries_failed_writes_and_preserves_previous_valid_data() -> mlua::Result<()> {
        probe(
            r#"
            local N, store = _zwei_native, zwei.store
            local t = store('retry')
            local file = N.paths.store .. '/retry.json'
            assert(N.fs_mkdir(file))
            t.count = 7
            store.flush()
            N.store_sync()
            assert(os.remove(file))
            store.flush(true)
            assert(zwei.json.decode(N.fs_read(file)).count == 7)
            t[1], t.count = true, 8
            store.flush(true)
            assert(zwei.json.decode(N.fs_read(file)).count == 7)
            assert(not pcall(store, '../outside'))
            assert(not store._erase('retry', {[1]=true, x=1}))
            assert(t.count == 8 and zwei.json.decode(N.fs_read(file)).count == 7)
            local keep = {pins=zwei.json.decode('[null,{},[],false]')}
            assert(store._erase('retry', keep))
            assert(t.count == nil and t.pins[1] == zwei.json.null)
            local loaded, stamp = N.store_load(file)
            assert(zwei.json.encode(loaded.pins) == '[null,{},[],false]')
            assert(stamp == N.store_snapshot(keep))
            assert(select(2, N.store_snapshot(keep, 'retry', stamp)) == nil)
            assert(store._erase('retry'))
            store.flush(true)
            assert(not N.fs_exists(file) and t.count == nil)
        "#,
        )
    }

    #[test]
    fn folder_search_accepts_filters_on_either_side_of_the_path() -> mlua::Result<()> {
        probe(
            r#"
            local n = _zwei_native
            local root = n.paths.store
            local dir = root .. "/invoices"
            local file, outside = dir .. "/order.pdf", root .. "/order.pdf"
            assert(n.fs_write(file, ""))
            assert(n.fs_write(outside, ""))
            zwei.opt = { files = { roots={root}, skip={}, depth=8, limit=5, search_sort="relevance" } }
            zwei.worker = function(module, request) return require(module).work(request) end
            local query = require("zwei.builtin.files").sources[1].query
            zwei.proc.run = function(argv)
              assert(argv[3] == "-onlyin" and argv[4] == dir)
              return { ok=true, stdout=outside .. "\0" .. file .. "\0" }
            end
            for _, text in ipairs({dir .. "/ext:pdf order", "ext:pdf " .. dir .. "/order"}) do
              local hits = query(text, {})
              assert(#hits == 1 and hits[1].file == file)
            end
            zwei.proc.run = function(argv)
              assert(argv[#argv] == 'kMDItemContentTypeTree == "public.folder"')
              return { ok=true, stdout=dir .. "\0" .. file .. "\0" }
            end
            local hits = query("kind:folder", {})
            assert(#hits == 1 and hits[1].file == dir)
        "#,
        )
    }

    #[test]
    fn app_actions_target_only_the_displayed_installation() -> mlua::Result<()> {
        probe(
            r#"
            local installed, live = "/Applications/Two.app", "/Other/Two.app"
            local quit
            zwei.opt = { apps = { exclude={}, show_running=true } }
            require("zwei.pkg")._shortcuts = function() return {} end
            zwei.app.list = function() return {{name="Two", path=installed}} end
            zwei.app.running = function()
              return {{name="Two", path=live, quit=function(self) quit=self.path return true end}}
            end
            zwei.refresh = function() end
            local rows = require("zwei.builtin.apps").sources[1].items()
            assert(#rows == 2 and not rows[1].mark and rows[2].mark)
            for _, row in ipairs(rows) do
              for _, action in ipairs(row.actions()) do
                if action[1] == "Quit" then
                  if row.file == installed then
                    assert(action.disabled and not pcall(action.run) and not quit)
                  else
                    action.run()
                  end
                end
              end
            end
            assert(quit == live)
        "#,
        )
    }
}
