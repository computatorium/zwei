//! Persist Lua stores without retaining a second copy of the JSON in Lua.
use super::{fail, rt};
use crate::{conv, state::State, writer};
use mlua::{Function, Lua, Result, Value as LV};
use serde_json::{json, Value as JV};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

fn stamp(value: &JV) -> i64 {
    let mut hash = DefaultHasher::new();
    value.hash(&mut hash);
    hash.finish() as i64
}

pub fn load(lua: &Lua, path: &str) -> Result<(LV, LV)> {
    let value = match std::fs::read(path) {
        Ok(raw) => match serde_json::from_slice::<JV>(&raw) {
            Ok(value) if value.is_array() || value.is_object() => value,
            Ok(_) => return fail(lua, "expected a table"),
            Err(err) => return fail(lua, err),
        },
        Err(e) if e.kind() == io::ErrorKind::NotFound => json!({}),
        Err(e) => return Err(rt(format!("Could not read store {path}: {e}"))),
    };
    Ok((conv::plain(lua, &value)?, LV::Integer(stamp(&value))))
}

pub fn snapshot(
    lua: &Lua,
    st: &State,
    data: &LV,
    ns: Option<String>,
    saved: Option<i64>,
) -> Result<(i64, Option<Function>)> {
    let value = conv::persistent(data)?;
    let stamp = stamp(&value);
    let Some(ns) = ns.filter(|_| saved != Some(stamp)) else {
        return Ok((stamp, None));
    };
    let path = st.paths.store.join(format!("{ns}.json"));
    let (sp, epoch) = (st.spawner.clone(), st.epoch.get());
    let failed = Arc::new(AtomicBool::new(false));
    let flag = failed.clone();
    writer::submit(Box::new(move || {
        if let Err(err) = writer::json(&path, &value) {
            flag.store(true, Ordering::Release);
            eprintln!("zwei: could not save store {ns}: {err}");
            sp.post(Box::new(move |core| {
                if core.st.epoch.get() == epoch {
                    core.st.report(&format!("store {ns}"), &err.to_string());
                }
            }));
        }
    }));
    let status = lua.create_function(move |_, ()| Ok(failed.load(Ordering::Acquire)))?;
    Ok((stamp, Some(status)))
}
