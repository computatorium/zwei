//! `zwei.worker`: run a pure-Lua module on a background thread in its own
//! interpreter. Arguments and results cross as plain data.
use crate::conv::{from_json, to_json};
use crate::paths::Paths;
use mlua::{HookTriggers, Lua, Value as LV, VmState};
use serde_json::{json, Value as JV};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

pub fn run(paths: &Paths, module: &str, args: &JV, cancel: Arc<AtomicBool>) -> JV {
    // SAFETY: scripts are trusted and get the full standard library.
    let lua = unsafe { Lua::unsafe_new() };
    let res: mlua::Result<JV> = (|| {
        crate::runtime::install(&lua, paths)?;
        let n = lua.create_table()?;
        crate::api::install_pure(&lua, &n, None)?;
        lua.globals().raw_set("_zwei_native", n)?;
        lua.set_app_data(Arc::clone(&cancel));
        lua.set_global_hook(
            HookTriggers::new().every_nth_instruction(20_000),
            move |_, _| {
                if cancel.load(Ordering::Relaxed) {
                    Err(mlua::Error::runtime("cancelled"))
                } else {
                    Ok(VmState::Continue)
                }
            },
        )?;
        lua.load("require('zwei.pure')")
            .set_name("=worker")
            .exec()?;
        let require: mlua::Function = lua.globals().get("require")?;
        let f = match require.call::<LV>(module)? {
            LV::Function(f) => f,
            LV::Table(t) => t.get::<mlua::Function>("work")?,
            _ => {
                return Err(mlua::Error::runtime(format!(
                    "worker module `{module}` must return a function"
                )))
            }
        };
        Ok(to_json(&f.call::<LV>(from_json(&lua, args)?)?))
    })();
    match res {
        Ok(v) => json!({ "ok": true, "value": v }),
        Err(e) => json!({ "ok": false, "error": e.to_string() }),
    }
}
