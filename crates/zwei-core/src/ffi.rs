use crate::state::HostFn;
use crate::{Client, Core, Out};
use serde_json::{json, Value as JV};
use std::cell::RefCell;
use std::ffi::{c_char, CStr, CString};
use std::io::Write;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::rc::Rc;

thread_local! {
    static CORE: RefCell<Option<Rc<Core>>> = const { RefCell::new(None) };
}

fn core() -> Option<Rc<Core>> {
    CORE.with(|c| c.borrow().clone())
}

unsafe fn text(p: *const c_char) -> String {
    if p.is_null() {
        String::new()
    } else {
        CStr::from_ptr(p).to_string_lossy().into_owned()
    }
}

fn out(s: String) -> *mut c_char {
    CString::new(s)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn zwei_init(host: Option<HostFn>) -> i32 {
    unsafe { libc::signal(libc::SIGPIPE, libc::SIG_IGN) };
    let log = crate::paths::Paths::discover().log;
    std::panic::set_hook(Box::new(move |info| {
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&log)
        {
            let _ = writeln!(f, "panic  {info}");
        }
    }));
    catch_unwind(|| {
        use crate::ipc::{self, ServeError};
        let paths = crate::paths::Paths::discover();
        let lock = match ipc::lock(&paths) {
            Ok(lock) => lock,
            Err(ServeError::Running) => {
                let wait = std::time::Duration::from_secs(2);
                return match ipc::request(&paths, "show", json!({}), Some(wait)) {
                    Ok(Some(_)) => 1,
                    _ => 3,
                };
            }
            Err(ServeError::Io(_)) => return 2,
        };
        let Ok(core) = Core::installed(host) else {
            return 2;
        };
        if let Err(e) = ipc::serve(&core.st.paths, lock, core.st.spawner.clone()) {
            core.st.log("error", &format!("control socket: {e}"));
            return 2;
        }
        CORE.with(|c| *c.borrow_mut() = Some(core.clone()));
        core.boot();
        0
    })
    .unwrap_or(2)
}

#[doc = include_str!("../../../lua/zwei/help/17-native.md")]
#[no_mangle]
pub unsafe extern "C" fn zwei_call(method: *const c_char, args: *const c_char) -> *mut c_char {
    let Some(core) = core() else {
        return out(r#"{"ok":false,"error":"not started"}"#.into());
    };
    let method = text(method);
    let raw = text(args);
    let args: JV = if raw.is_empty() {
        JV::Null
    } else {
        match serde_json::from_str(&raw) {
            Ok(v) => v,
            Err(e) => {
                return out(
                    json!({ "ok": false, "error": format!("bad args for {method}: {e}") })
                        .to_string(),
                )
            }
        }
    };
    let reply = catch_unwind(AssertUnwindSafe(|| core.call(Client::Ui, &method, args)));
    out(match reply {
        Ok(Ok(Out::Raw(s))) => format!("{{\"ok\":true,\"result\":{s}}}"),
        Ok(Ok(Out::Json(v))) => json!({ "ok": true, "result": v }).to_string(),
        Ok(Err(e)) => json!({ "ok": false, "error": e }).to_string(),
        Err(_) => {
            json!({ "ok": false, "error": format!("internal error in {method}; see the log") })
                .to_string()
        }
    })
}

#[doc = include_str!("../../../lua/zwei/help/17-native.md")]
#[no_mangle]
pub unsafe extern "C" fn zwei_free(p: *mut c_char) {
    if !p.is_null() {
        drop(CString::from_raw(p));
    }
}

#[no_mangle]
pub extern "C" fn zwei_pump() {
    if let Some(core) = core() {
        if catch_unwind(AssertUnwindSafe(|| core.pump())).is_err() {
            core.st.spawner.wake();
        }
    }
}

#[no_mangle]
pub extern "C" fn zwei_shutdown() {
    if let Some(core) = core() {
        let _ = catch_unwind(AssertUnwindSafe(|| core.shutdown()));
    }
}

#[doc = include_str!("../../../lua/zwei/help/17-native.md")]
#[no_mangle]
pub unsafe extern "C" fn zwei_draw(
    target: *const c_char,
    w: f64,
    h: f64,
    dt: f64,
    len: *mut usize,
    more: *mut bool,
) -> *const u8 {
    *len = 0;
    *more = false;
    let Some(core) = core() else {
        return std::ptr::null();
    };
    let target = text(target);
    match catch_unwind(AssertUnwindSafe(|| core.draw(&target, w, h, dt))) {
        Ok(m) => *more = m,
        Err(_) => return std::ptr::null(),
    }
    let buf = core.st.canvas.out.borrow();
    *len = buf.len();
    buf.as_ptr()
}
