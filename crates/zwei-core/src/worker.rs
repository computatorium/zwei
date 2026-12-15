//! `zwei.worker`: run a pure-Lua module on a background thread in its own
//! interpreter. Arguments and results cross as plain data.
use crate::conv::{checked, plain};
use crate::paths::Paths;
use mlua::{HookTriggers, Lua, Value as LV, VmState};
use serde_json::{json, Value as JV};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

const PARALLEL: usize = 8;

struct Job {
    flag: Arc<AtomicBool>,
    run: Box<dyn FnOnce() + Send>,
}

struct Queue {
    running: usize,
    pending: VecDeque<Job>,
}

static JOBS: Mutex<Queue> = Mutex::new(Queue {
    running: 0,
    pending: VecDeque::new(),
});

/// Bound the number of live interpreters during bursts. Idle threads exit.
pub fn submit(
    paths: Paths,
    module: String,
    args: JV,
    flag: Arc<AtomicBool>,
    finish: impl FnOnce(JV) + Send + 'static,
) -> std::io::Result<()> {
    let mut jobs = JOBS.lock().unwrap();
    if jobs.running < PARALLEL {
        match std::thread::Builder::new()
            .name("zwei-worker".into())
            .stack_size(8 << 20)
            .spawn(drain)
        {
            Ok(_) => jobs.running += 1,
            Err(e) if jobs.running == 0 => return Err(e),
            Err(_) => {}
        }
    }
    jobs.pending.push_back(Job {
        flag: flag.clone(),
        run: Box::new(move || {
            let result = std::panic::catch_unwind(|| run(&paths, &module, &args, flag.clone()))
                .unwrap_or_else(|_| json!({"ok":false, "error":"Worker stopped unexpectedly"}));
            if !flag.load(Ordering::Relaxed) {
                finish(result);
            }
        }),
    });
    Ok(())
}

fn drain() {
    loop {
        let mut jobs = JOBS.lock().unwrap();
        let Some(next) = jobs.pending.pop_front() else {
            jobs.running -= 1;
            return;
        };
        drop(jobs);
        (next.run)();
    }
}

pub fn cancel(flag: Arc<AtomicBool>) {
    flag.store(true, Ordering::Relaxed);
    JOBS.lock()
        .unwrap()
        .pending
        .retain(|j| !Arc::ptr_eq(&j.flag, &flag));
}

fn run(paths: &Paths, module: &str, args: &JV, cancel: Arc<AtomicBool>) -> JV {
    if cancel.load(Ordering::Relaxed) {
        return json!({ "ok": false, "error": "cancelled" });
    }
    // SAFETY: scripts are trusted and get the full standard library.
    let lua = unsafe { Lua::unsafe_new() };
    let res: mlua::Result<Option<JV>> = (|| {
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
        let value = f.call::<LV>(plain(&lua, args)?)?;
        (!value.is_nil()).then(|| checked(&value)).transpose()
    })();
    match res {
        Ok(value) => {
            let mut out = json!({ "ok": true });
            if let Some(value) = value {
                out["value"] = value;
            }
            out
        }
        Err(e) => json!({ "ok": false, "error": e.to_string() }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bursts_queue_and_cancel_before_starting_an_interpreter() {
        let dir = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
        let paths = Paths::in_dirs(dir.clone(), dir.clone());
        std::fs::write(dir.join("echo.lua"), "return function(v) return v end").unwrap();
        let timeout = std::time::Duration::from_secs(10);
        let (tx, rx) = std::sync::mpsc::channel();
        let mut release = Vec::new();
        for _ in 0..PARALLEL {
            let tx = tx.clone();
            let (go, wait) = std::sync::mpsc::channel::<()>();
            release.push(go);
            submit(
                paths.clone(),
                "echo".into(),
                json!(1),
                Arc::default(),
                move |res| {
                    let _ = tx.send(res);
                    let _ = wait.recv_timeout(timeout);
                },
            )
            .unwrap();
        }
        for _ in 0..PARALLEL {
            assert_eq!(rx.recv_timeout(timeout).unwrap()["value"], 1);
        }
        let flag = Arc::default();
        for (value, cancel) in [(2, Arc::clone(&flag)), (3, Arc::default())] {
            let tx = tx.clone();
            submit(
                paths.clone(),
                "echo".into(),
                json!(value),
                cancel,
                move |res| {
                    let _ = tx.send(res);
                },
            )
            .unwrap();
        }
        cancel(flag);
        drop(tx);
        drop(release);
        assert_eq!(rx.recv_timeout(timeout).unwrap()["value"], 3);
        assert!(matches!(
            rx.recv_timeout(timeout),
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected)
        ));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn echo_preserves_false_and_json_shape() {
        let dir = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
        let paths = Paths::in_dirs(dir.clone(), dir.clone());
        std::fs::write(
            dir.join("echo.lua"),
            r#"return function(v)
                assert(zwei.time.now() >= 0 and zwei.str.fuzzy("zw", "Zwei"))
                return v
            end"#,
        )
        .unwrap();
        let cancel = Arc::new(AtomicBool::new(false));
        for input in [
            json!(false),
            json!({"test":[false, [], {}, null], "key":null}),
        ] {
            let out = run(&paths, "echo", &input, cancel.clone());
            assert_eq!(out, json!({"ok":true,"value":input}));
        }
        cancel.store(true, Ordering::Relaxed);
        assert_eq!(run(&paths, "echo", &JV::Null, cancel)["error"], "cancelled");
        std::fs::remove_dir_all(dir).unwrap();
    }
}
