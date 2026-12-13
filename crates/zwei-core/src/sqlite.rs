//! `zwei.db`: SQLite through the system libsqlite3. Each connection lives on
//! its own thread, so queries never block the Lua thread when run in a task.
use crate::state::State;
use mlua::{AnyUserData, Function, Lua, Table, UserData, Value as LV};
use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::mpsc::{channel, Sender};
use std::sync::Mutex;

#[allow(non_camel_case_types)]
type sqlite3 = c_void;
#[allow(non_camel_case_types)]
type stmt = c_void;

#[link(name = "sqlite3")]
extern "C" {
    fn sqlite3_open_v2(
        f: *const c_char,
        db: *mut *mut sqlite3,
        flags: c_int,
        vfs: *const c_char,
    ) -> c_int;
    fn sqlite3_close_v2(db: *mut sqlite3) -> c_int;
    fn sqlite3_errmsg(db: *mut sqlite3) -> *const c_char;
    fn sqlite3_busy_timeout(db: *mut sqlite3, ms: c_int) -> c_int;
    fn sqlite3_prepare_v2(
        db: *mut sqlite3,
        sql: *const c_char,
        n: c_int,
        st: *mut *mut stmt,
        tail: *mut *const c_char,
    ) -> c_int;
    fn sqlite3_finalize(st: *mut stmt) -> c_int;
    fn sqlite3_reset(st: *mut stmt) -> c_int;
    fn sqlite3_clear_bindings(st: *mut stmt) -> c_int;
    fn sqlite3_step(st: *mut stmt) -> c_int;
    fn sqlite3_bind_parameter_count(st: *mut stmt) -> c_int;
    fn sqlite3_bind_parameter_name(st: *mut stmt, i: c_int) -> *const c_char;
    fn sqlite3_bind_null(st: *mut stmt, i: c_int) -> c_int;
    fn sqlite3_bind_int64(st: *mut stmt, i: c_int, v: i64) -> c_int;
    fn sqlite3_bind_double(st: *mut stmt, i: c_int, v: f64) -> c_int;
    fn sqlite3_bind_text(st: *mut stmt, i: c_int, v: *const c_char, n: c_int, d: isize) -> c_int;
    fn sqlite3_bind_blob(st: *mut stmt, i: c_int, v: *const c_void, n: c_int, d: isize) -> c_int;
    fn sqlite3_column_count(st: *mut stmt) -> c_int;
    fn sqlite3_column_name(st: *mut stmt, i: c_int) -> *const c_char;
    fn sqlite3_column_type(st: *mut stmt, i: c_int) -> c_int;
    fn sqlite3_column_int64(st: *mut stmt, i: c_int) -> i64;
    fn sqlite3_column_double(st: *mut stmt, i: c_int) -> f64;
    fn sqlite3_column_blob(st: *mut stmt, i: c_int) -> *const c_void;
    fn sqlite3_column_bytes(st: *mut stmt, i: c_int) -> c_int;
    fn sqlite3_changes(db: *mut sqlite3) -> c_int;
    fn sqlite3_last_insert_rowid(db: *mut sqlite3) -> i64;
}

const ROW: c_int = 100;
const DONE: c_int = 101;
const TRANSIENT: isize = -1;
const RO: c_int = 0x1;
const RW: c_int = 0x2;
const CREATE: c_int = 0x4;
const FULLMUTEX: c_int = 0x10000;

#[derive(Clone)]
enum Val {
    Null,
    Int(i64),
    Real(f64),
    Text(Vec<u8>),
    Blob(Vec<u8>),
}

enum Out {
    Rows(Vec<String>, Vec<Vec<Val>>),
    Exec(i64, i64),
}

struct Params {
    list: Vec<Val>,
    named: HashMap<String, Val>,
}

struct Conn {
    db: *mut sqlite3,
    err: Option<String>,
    cache: HashMap<String, *mut stmt>,
}

impl Drop for Conn {
    fn drop(&mut self) {
        // SAFETY: statements and the handle belong to this connection only.
        unsafe {
            for (_, s) in self.cache.drain() {
                sqlite3_finalize(s);
            }
            if !self.db.is_null() {
                sqlite3_close_v2(self.db);
            }
        }
    }
}

type Job = Box<dyn FnOnce(&mut Conn) + Send>;

pub struct Db {
    tx: Mutex<Option<Sender<Job>>>,
}

impl UserData for Db {}

impl Db {
    fn send(&self, job: Job) -> Result<(), String> {
        let tx = self.tx.lock().unwrap();
        match tx.as_ref() {
            Some(tx) => tx.send(job).map_err(|_| "database closed".into()),
            None => Err("database closed".into()),
        }
    }
}

fn errmsg(db: *mut sqlite3) -> String {
    if db.is_null() {
        return "SQLite did not create a connection".into();
    }
    // SAFETY: sqlite returns a valid C string for a live handle.
    unsafe {
        CStr::from_ptr(sqlite3_errmsg(db))
            .to_string_lossy()
            .into_owned()
    }
}

/// This process's folder for database copies. Folders of exited processes go,
/// and so does the shared folder older versions used.
fn copies() -> &'static Path {
    static DIR: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();
    DIR.get_or_init(|| {
        let tmp = std::env::temp_dir();
        let _ = std::fs::remove_dir_all(tmp.join("zwei-db"));
        for e in std::fs::read_dir(&tmp).into_iter().flatten().flatten() {
            let name = e.file_name();
            let Some(pid) = name.to_str().and_then(|n| n.strip_prefix("zwei-db-")) else {
                continue;
            };
            if pid.parse().is_ok_and(crate::paths::exited) {
                let _ = std::fs::remove_dir_all(e.path());
            }
        }
        let dir = tmp.join(format!("zwei-db-{}", std::process::id()));
        use std::os::unix::fs::DirBuilderExt;
        let _ = std::fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&dir);
        dir
    })
}

type Sigs = HashMap<PathBuf, Vec<(u64, u128)>>;

/// Copies another app's database (with its WAL) to a temp folder, reusing the
/// copy while the source files are unchanged.
fn snapshot(src: &Path) -> Result<PathBuf, String> {
    static SIGS: Mutex<Option<Sigs>> = Mutex::new(None);
    let sig = |p: &Path| {
        std::fs::metadata(p).ok().map(|m| {
            let t = m
                .modified()
                .ok()
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok());
            (m.len(), t.map_or(0, |d| d.as_nanos()))
        })
    };
    let sidecar = |p: &Path, ext: &str| PathBuf::from(format!("{}{ext}", p.display()));
    let main = sig(src).ok_or_else(|| format!("no database at {}", src.display()))?;
    let now: Vec<(u64, u128)> = [main, sig(&sidecar(src, "-wal")).unwrap_or((0, 0))].into();
    let dir = copies();
    let mut h: u64 = 1469598103934665603;
    for b in src.to_string_lossy().bytes() {
        h = (h ^ b as u64).wrapping_mul(1099511628211);
    }
    let name = src
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let dst = dir.join(format!("{h:016x}-{name}"));
    let mut sigs = SIGS.lock().unwrap();
    let map = sigs.get_or_insert_with(HashMap::new);
    if map.get(src) == Some(&now) && dst.exists() {
        return Ok(dst);
    }
    for ext in ["", "-wal", "-shm"] {
        let (from, to) = (sidecar(src, ext), sidecar(&dst, ext));
        let _ = std::fs::remove_file(&to);
        if from.exists() {
            std::fs::copy(&from, &to).map_err(|e| format!("can't copy {}: {e}", from.display()))?;
        }
    }
    map.insert(src.to_path_buf(), now);
    Ok(dst)
}

fn open(path: &str, readonly: bool, copy: bool) -> Conn {
    let mut c = Conn {
        db: std::ptr::null_mut(),
        err: None,
        cache: HashMap::new(),
    };
    let mut file = PathBuf::from(path);
    if copy {
        match snapshot(&file) {
            Ok(p) => file = p,
            Err(e) => {
                c.err = Some(e);
                return c;
            }
        }
    } else if path != ":memory:" && !readonly {
        if let Some(d) = file.parent() {
            let _ = std::fs::create_dir_all(d);
        }
    }
    let flags = if readonly && !copy { RO } else { RW | CREATE } | FULLMUTEX;
    let Ok(cname) = CString::new(file.as_os_str().as_bytes()) else {
        c.err = Some("bad path".into());
        return c;
    };
    // SAFETY: plain FFI open; the handle is owned by `c`.
    let rc = unsafe { sqlite3_open_v2(cname.as_ptr(), &mut c.db, flags, std::ptr::null()) };
    if rc != 0 {
        c.err = Some(format!("can't open {path}: {}", errmsg(c.db)));
        return c;
    }
    // SAFETY: live handle.
    unsafe { sqlite3_busy_timeout(c.db, 3000) };
    if copy || readonly {
        let _ = run(
            &mut c,
            "pragma query_only = 1",
            &Params {
                list: vec![],
                named: HashMap::new(),
            },
            Mode::Exec,
        );
    }
    c
}

#[derive(Clone, Copy, PartialEq)]
enum Mode {
    All,
    One,
    Exec,
}

fn bind(s: *mut stmt, p: &Params) -> Result<(), String> {
    // SAFETY: `s` is a prepared statement; values are copied (TRANSIENT).
    unsafe {
        let n = sqlite3_bind_parameter_count(s);
        let mut pos = 0;
        for i in 1..=n {
            let name = sqlite3_bind_parameter_name(s, i);
            let v = if name.is_null() || *name == b'?' as c_char {
                let digits = if name.is_null() {
                    ""
                } else {
                    CStr::from_ptr(name.add(1)).to_str().unwrap_or("")
                };
                match digits.parse::<usize>() {
                    Ok(d) => d.checked_sub(1).and_then(|i| p.list.get(i)),
                    Err(_) => {
                        pos += 1;
                        p.list.get(pos - 1)
                    }
                }
            } else {
                let key = CStr::from_ptr(name.add(1)).to_string_lossy();
                p.named.get(key.as_ref())
            };
            let rc = match v.unwrap_or(&Val::Null) {
                Val::Null => sqlite3_bind_null(s, i),
                Val::Int(x) => sqlite3_bind_int64(s, i, *x),
                Val::Real(x) => sqlite3_bind_double(s, i, *x),
                Val::Text(b) | Val::Blob(b) => {
                    let Ok(len) = c_int::try_from(b.len()) else {
                        return Err(format!("parameter {i} is too large"));
                    };
                    if matches!(v, Some(Val::Text(_))) {
                        sqlite3_bind_text(s, i, b.as_ptr().cast(), len, TRANSIENT)
                    } else {
                        sqlite3_bind_blob(s, i, b.as_ptr().cast(), len, TRANSIENT)
                    }
                }
            };
            if rc != 0 {
                return Err(format!("can't bind parameter {i}"));
            }
        }
    }
    Ok(())
}

fn column(s: *mut stmt, i: c_int) -> Val {
    // SAFETY: called on a statement positioned on a row.
    unsafe {
        match sqlite3_column_type(s, i) {
            1 => Val::Int(sqlite3_column_int64(s, i)),
            2 => Val::Real(sqlite3_column_double(s, i)),
            5 => Val::Null,
            t => {
                let p = sqlite3_column_blob(s, i) as *const u8;
                let n = sqlite3_column_bytes(s, i) as usize;
                let b = if p.is_null() {
                    vec![]
                } else {
                    std::slice::from_raw_parts(p, n).to_vec()
                };
                if t == 3 {
                    Val::Text(b)
                } else {
                    Val::Blob(b)
                }
            }
        }
    }
}

fn run(c: &mut Conn, sql: &str, p: &Params, mode: Mode) -> Result<Out, String> {
    if let Some(e) = &c.err {
        return Err(e.clone());
    }
    let csql = CString::new(sql).map_err(|_| "SQL contains a NUL byte")?;
    let (mut cols, mut rows) = (Vec::new(), Vec::new());
    let mut rest: *const c_char = csql.as_ptr();
    // SAFETY: statements are prepared, stepped and reset or finalized on this thread.
    unsafe {
        loop {
            let cached = c.cache.get(sql).copied().filter(|_| rest == csql.as_ptr());
            let (s, tail, keep) = match cached {
                Some(s) => (s, std::ptr::null(), true),
                None => {
                    let (mut s, mut tail) = (std::ptr::null_mut(), std::ptr::null());
                    if sqlite3_prepare_v2(c.db, rest, -1, &mut s, &mut tail) != 0 {
                        return Err(errmsg(c.db));
                    }
                    if s.is_null() {
                        // A stray `;` prepares to nothing; carry on with the rest.
                        if !tail.is_null() && tail != rest && *tail != 0 {
                            rest = tail;
                            continue;
                        }
                        break;
                    }
                    let whole = rest == csql.as_ptr()
                        && (tail.is_null()
                            || CStr::from_ptr(tail)
                                .to_bytes()
                                .iter()
                                .all(u8::is_ascii_whitespace));
                    if whole && c.cache.len() < 64 {
                        c.cache.insert(sql.to_string(), s);
                    }
                    (s, tail, whole && c.cache.contains_key(sql))
                }
            };
            let done = |s| {
                if keep {
                    sqlite3_reset(s);
                    sqlite3_clear_bindings(s);
                } else {
                    sqlite3_finalize(s);
                }
            };
            if let Err(e) = bind(s, p) {
                done(s);
                return Err(e);
            }
            let n = sqlite3_column_count(s);
            if n > 0 && cols.is_empty() {
                cols = (0..n)
                    .map(|i| {
                        CStr::from_ptr(sqlite3_column_name(s, i))
                            .to_string_lossy()
                            .into_owned()
                    })
                    .collect();
            }
            loop {
                match sqlite3_step(s) {
                    ROW => {
                        if mode != Mode::Exec {
                            rows.push((0..n).map(|i| column(s, i)).collect());
                            if mode == Mode::One {
                                break;
                            }
                        }
                    }
                    DONE => break,
                    _ => {
                        let e = errmsg(c.db);
                        done(s);
                        return Err(e);
                    }
                }
            }
            done(s);
            if tail.is_null() || *tail == 0 || (mode == Mode::One && !rows.is_empty()) {
                break;
            }
            rest = tail;
        }
        if mode == Mode::Exec {
            return Ok(Out::Exec(
                sqlite3_changes(c.db) as i64,
                sqlite3_last_insert_rowid(c.db),
            ));
        }
    }
    Ok(Out::Rows(cols, rows))
}

fn val(v: LV) -> Val {
    match v {
        LV::Integer(i) => Val::Int(i),
        LV::Number(n) => Val::Real(n),
        LV::Boolean(b) => Val::Int(b as i64),
        LV::String(s) => Val::Text(s.as_bytes().to_vec()),
        LV::Table(_) => Val::Text(crate::conv::to_json(&v).to_string().into_bytes()),
        _ => Val::Null,
    }
}

fn params(v: Option<Table>) -> Params {
    let mut p = Params {
        list: vec![],
        named: HashMap::new(),
    };
    let Some(t) = v else { return p };
    let n = t
        .raw_get::<Option<usize>>("n")
        .ok()
        .flatten()
        .unwrap_or_else(|| t.raw_len())
        .min(t.raw_len().max(32_766));
    p.list = (1..=n)
        .map(|i| val(t.raw_get(i).unwrap_or(LV::Nil)))
        .collect();
    for (k, v) in t.pairs::<LV, LV>().flatten() {
        if let LV::String(k) = k {
            p.named.insert(k.to_string_lossy(), val(v));
        }
    }
    p
}

fn to_lua(lua: &Lua, v: &Val) -> mlua::Result<LV> {
    Ok(match v {
        Val::Null => LV::Nil,
        Val::Int(i) => LV::Integer(*i),
        Val::Real(r) => LV::Number(*r),
        Val::Text(b) | Val::Blob(b) => LV::String(lua.create_string(b)?),
    })
}

fn deliver(lua: &Lua, r: Result<Out, String>) -> mlua::Result<(LV, LV)> {
    let out = match r {
        Err(e) => return Ok((LV::Nil, LV::String(lua.create_string(e)?))),
        Ok(o) => o,
    };
    match out {
        Out::Exec(changes, id) => {
            let t = lua.create_table_with_capacity(0, 2)?;
            t.raw_set("changes", changes)?;
            t.raw_set("id", id)?;
            Ok((LV::Table(t), LV::Nil))
        }
        Out::Rows(cols, rows) => {
            let keys = cols
                .iter()
                .map(|c| lua.create_string(c))
                .collect::<mlua::Result<Vec<_>>>()?;
            let list = lua.create_table_with_capacity(rows.len(), 0)?;
            for (i, r) in rows.iter().enumerate() {
                let row = lua.create_table_with_capacity(0, keys.len())?;
                for (k, v) in keys.iter().zip(r) {
                    row.raw_set(k, to_lua(lua, v)?)?;
                }
                list.raw_seti(i + 1, row)?;
            }
            Ok((LV::Table(list), LV::Nil))
        }
    }
}

fn mode(s: &str) -> Mode {
    match s {
        "one" => Mode::One,
        "exec" => Mode::Exec,
        _ => Mode::All,
    }
}

/// `db_open` and the blocking `db_run`; workers get these too.
pub fn install(lua: &Lua, n: &Table) -> mlua::Result<()> {
    n.raw_set(
        "db_open",
        lua.create_function(|lua, (path, o): (String, Option<Table>)| {
            let flag = |k: &str| {
                o.as_ref()
                    .and_then(|o| o.raw_get::<Option<bool>>(k).ok().flatten())
                    .unwrap_or(false)
            };
            let (copy, readonly) = (flag("copy"), flag("readonly"));
            let path = if path == ":memory:" {
                path
            } else {
                crate::paths::expand(&path).to_string_lossy().into_owned()
            };
            let (tx, rx) = channel::<Job>();
            std::thread::Builder::new()
                .name("zwei.db".into())
                .spawn(move || {
                    let mut c = open(&path, readonly, copy);
                    while let Ok(job) = rx.recv() {
                        job(&mut c);
                    }
                })
                .map_err(|e| mlua::Error::runtime(e.to_string()))?;
            lua.create_userdata(Db {
                tx: Mutex::new(Some(tx)),
            })
        })?,
    )?;
    n.raw_set(
        "db_run",
        lua.create_function(
            |lua, (h, m, sql, p): (AnyUserData, String, String, Option<Table>)| {
                let db = h.borrow::<Db>()?;
                let (m, p) = (mode(&m), params(p));
                let (tx, rx) = channel();
                let r = db
                    .send(Box::new(move |c| {
                        let _ = tx.send(run(c, &sql, &p, m));
                    }))
                    .and_then(|_| rx.recv().map_err(|_| "database closed".to_string()))
                    .and_then(|r| r);
                deliver(lua, r)
            },
        )?,
    )?;
    n.raw_set(
        "db_close",
        lua.create_function(|_, h: AnyUserData| {
            h.borrow::<Db>()?.tx.lock().unwrap().take();
            Ok(())
        })?,
    )?;
    Ok(())
}

/// `db_run_async`: runs on the connection's thread and calls back on the Lua thread.
pub fn install_async(lua: &Lua, n: &Table, st: &Rc<State>) -> mlua::Result<()> {
    // The main thread must not wait on a database; workers keep the blocking `db_run`.
    n.raw_set(
        "db_run",
        lua.create_function(|_, _: mlua::MultiValue| -> mlua::Result<()> {
            Err(mlua::Error::runtime(
                "db_run blocks; use db_run_async here, or db_run in a worker",
            ))
        })?,
    )?;
    let st = st.clone();
    n.raw_set(
        "db_run_async",
        lua.create_function(move |lua, (h, m, sql, p, cb): (AnyUserData, String, String, Option<Table>, Function)| {
            let db = h.borrow::<Db>()?;
            let (m, p) = (mode(&m), params(p));
            let id = st.next_id();
            st.callbacks.borrow_mut().insert(id, lua.create_registry_value(cb)?);
            let (sp, epoch) = (st.spawner.clone(), st.epoch.get());
            let post = move |r: Result<Out, String>| {
                sp.post(Box::new(move |core| {
                    if core.st.epoch.get() != epoch {
                        return;
                    }
                    let Some(key) = core.st.callbacks.borrow_mut().remove(&id) else { return };
                    let lua = core.lua();
                    let f = lua.registry_value::<Function>(&key);
                    let _ = lua.remove_registry_value(key);
                    let res = f.and_then(|f| f.call::<()>(deliver(&lua, r)?));
                    if let Err(e) = res {
                        core.st.report("db", &e.to_string());
                    }
                }));
            };
            let job: Job = Box::new({
                let post = post.clone();
                move |c| post(run(c, &sql, &p, m))
            });
            if let Err(e) = db.send(job) {
                post(Err(e));
            }
            Ok(())
        })?,
    )?;
    Ok(())
}
