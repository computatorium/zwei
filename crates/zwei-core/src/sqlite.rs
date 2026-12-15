//! `zwei.db`: SQLite through the system libsqlite3. Each connection lives on
//! its own thread, so queries never block the Lua thread when run in a task.
use crate::state::State;
use mlua::{AnyUserData, Function, Lua, Table, UserData, Value as LV};
use std::collections::{HashMap, VecDeque};
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::os::unix::{ffi::OsStrExt, fs::MetadataExt};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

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
    fn sqlite3_backup_init(
        dst: *mut sqlite3,
        dst_name: *const c_char,
        src: *mut sqlite3,
        src_name: *const c_char,
    ) -> *mut c_void;
    fn sqlite3_backup_step(backup: *mut c_void, pages: c_int) -> c_int;
    fn sqlite3_backup_finish(backup: *mut c_void) -> c_int;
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
    _snapshot: Option<Arc<Snapshot>>,
}

impl Conn {
    fn unopened(err: Option<String>) -> Self {
        Self {
            db: std::ptr::null_mut(),
            err,
            cache: HashMap::new(),
            _snapshot: None,
        }
    }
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

static DIR: OnceLock<Result<PathBuf, String>> = OnceLock::new();

fn clean_snapshots(tmp: &Path) {
    for e in std::fs::read_dir(tmp).into_iter().flatten().flatten() {
        let name = e.file_name();
        let Some(name) = name.to_str().and_then(|n| n.strip_prefix("zwei-db-")) else {
            continue;
        };
        let pid = match name.split_once('-') {
            Some((pid, stamp)) if stamp.parse::<u128>().is_ok() => pid,
            Some(_) => continue,
            None => name,
        };
        if !pid.parse().is_ok_and(|p| p > 0 && crate::paths::exited(p))
            || !e.metadata().is_ok_and(|m| {
                m.is_dir() && m.uid() == unsafe { libc::geteuid() } && m.mode() & 0o077 == 0
            })
        {
            continue;
        }
        let prefix = format!(".zwei-write-{pid}-");
        for f in std::fs::read_dir(e.path()).into_iter().flatten().flatten() {
            let name = f.file_name();
            let Some((id, suffix)) = name
                .to_str()
                .and_then(|n| n.strip_prefix(&prefix))
                .and_then(|n| n.split_once(".tmp"))
            else {
                continue;
            };
            if matches!(suffix, "" | "-wal" | "-shm" | "-journal") && id.parse::<u64>().is_ok() {
                let _ = std::fs::remove_file(f.path());
            }
        }
        let _ = std::fs::remove_dir(e.path());
    }
}

fn copies() -> Result<&'static Path, String> {
    DIR.get_or_init(|| {
        let tmp = std::env::temp_dir();
        clean_snapshots(&tmp);
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default();
        let dir = tmp.join(format!(
            "zwei-db-{}-{}",
            std::process::id(),
            stamp.as_nanos()
        ));
        use std::os::unix::fs::DirBuilderExt;
        std::fs::DirBuilder::new()
            .mode(0o700)
            .create(&dir)
            .map_err(|e| e.to_string())?;
        Ok(dir)
    })
    .as_deref()
    .map_err(Clone::clone)
}

fn sidecar(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    name.into()
}

struct Snapshot(PathBuf);

impl Drop for Snapshot {
    fn drop(&mut self) {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let _ = std::fs::remove_file(sidecar(&self.0, suffix));
        }
    }
}

type FileSig = (u64, u64, u64, i64, i64, i64, i64);
type Signature = (FileSig, Option<FileSig>, Option<FileSig>);

type Cached = Arc<Mutex<Option<(Signature, Arc<Snapshot>)>>>;
struct Entry {
    src: PathBuf,
    last: Instant,
    slot: Cached,
    bytes: u64,
}
type Cache = VecDeque<Entry>;
static CACHE: Mutex<Cache> = Mutex::new(VecDeque::new());

pub(crate) fn clear_snapshots() {
    CACHE.lock().unwrap().clear();
}

fn cache_slot(cache: &mut Cache, src: &Path) -> Cached {
    cache.retain(|e| e.last.elapsed() < Duration::from_secs(300));
    let mut entry = cache
        .iter()
        .position(|e| e.src == src)
        .and_then(|i| cache.remove(i))
        .unwrap_or_else(|| Entry {
            src: src.into(),
            last: Instant::now(),
            slot: Cached::default(),
            bytes: 0,
        });
    entry.last = Instant::now();
    if cache.len() >= 8 {
        cache.pop_front();
    }
    let slot = entry.slot.clone();
    cache.push_back(entry);
    slot
}

fn set_size(cache: &mut Cache, slot: &Cached, bytes: u64) {
    if let Some(entry) = cache.iter_mut().find(|e| Arc::ptr_eq(&e.slot, slot)) {
        entry.bytes = bytes;
    }
    let mut total = cache.iter().map(|e| e.bytes).sum::<u64>();
    while total > 256 << 20 {
        total -= cache.pop_front().unwrap().bytes;
    }
}

fn signature(path: &Path) -> std::io::Result<Signature> {
    let stat = |p: &Path| {
        std::fs::metadata(p).map(|m| {
            (
                m.dev(),
                m.ino(),
                m.len(),
                m.mtime(),
                m.mtime_nsec(),
                m.ctime(),
                m.ctime_nsec(),
            )
        })
    };
    let optional = |suffix| match stat(&sidecar(path, suffix)) {
        Ok(s) => Ok(Some(s)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    };
    Ok((stat(path)?, optional("-wal")?, optional("-journal")?))
}

fn backup(src: &Path, dst: &Path, flags: c_int) -> Result<(), String> {
    let from = open_file(src, flags);
    if let Some(e) = &from.err {
        return Err(e.clone());
    }
    let mut to = open_file(dst, RW);
    if let Some(e) = &to.err {
        return Err(e.clone());
    }
    // SAFETY: both connections outlive the backup, which is finished exactly once.
    unsafe {
        sqlite3_busy_timeout(from.db, 100);
        sqlite3_busy_timeout(to.db, 100);
        let b = sqlite3_backup_init(to.db, c"main".as_ptr(), from.db, c"main".as_ptr());
        if b.is_null() {
            return Err(errmsg(to.db));
        }
        let step = sqlite3_backup_step(b, -1);
        let finish = sqlite3_backup_finish(b);
        if step != DONE || finish != 0 {
            return Err(errmsg(to.db));
        }
    }
    run(
        &mut to,
        "pragma journal_mode=delete",
        &Params {
            list: vec![],
            named: HashMap::new(),
        },
        Mode::Exec,
    )?;
    Ok(())
}

fn copy_snapshot(src: &Path, dst: &Path) -> Result<Signature, String> {
    // Some apps hold SQLite's exclusive lock. Copy their files only if the source stays put.
    use std::fs::{File, OpenOptions};
    use std::os::unix::fs::OpenOptionsExt;
    let copy = |from: &Path, to: &Path| {
        let mut from = File::open(from)?;
        let mut to = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(to)?;
        std::io::copy(&mut from, &mut to)
    };
    for _ in 0..3 {
        let before = signature(src).map_err(|e| e.to_string())?;
        copy(src, dst).map_err(|e| e.to_string())?;
        let mut retry = false;
        for (suffix, present) in [
            ("-wal", before.1.is_some()),
            ("-journal", before.2.is_some()),
        ] {
            let to = sidecar(dst, suffix);
            let _ = std::fs::remove_file(&to);
            if present {
                match copy(&sidecar(src, suffix), &to) {
                    Ok(_) => {}
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => retry = true,
                    Err(e) => return Err(e.to_string()),
                }
            }
        }
        if !retry && signature(src).is_ok_and(|after| after == before) {
            return Ok(before);
        }
    }
    Err("The database changed while creating a snapshot. Try again.".into())
}

fn snapshot(src: &Path) -> Result<Arc<Snapshot>, String> {
    let slot = cache_slot(&mut CACHE.lock().unwrap(), src);
    let mut cached = slot.lock().unwrap();
    let before = signature(src).map_err(|e| {
        *cached = None;
        format!("{}: {e}", src.display())
    })?;
    if let Some((sig, snapshot)) = &*cached {
        if *sig == before && snapshot.0.is_file() {
            return Ok(snapshot.clone());
        }
    }
    let new_snapshot = || {
        let (path, _) = crate::writer::temp(copies()?, 0o600).map_err(|e| e.to_string())?;
        Ok::<_, String>(Arc::new(Snapshot(path)))
    };
    let mut next = new_snapshot()?;
    let sig = if backup(src, &next.0, RO).is_ok() {
        signature(src).ok().filter(|&after| after == before)
    } else {
        let staging = new_snapshot()?;
        let sig = copy_snapshot(src, &staging.0).map_err(|e| format!("{}: {e}", src.display()))?;
        next = new_snapshot()?;
        backup(&staging.0, &next.0, RW).map_err(|e| format!("{}: {e}", src.display()))?;
        Some(sig)
    };
    let bytes = next.0.metadata().map_err(|e| e.to_string())?.len();
    *cached = sig.map(|sig| (sig, next.clone()));
    set_size(
        &mut CACHE.lock().unwrap(),
        &slot,
        if sig.is_some() { bytes } else { 0 },
    );
    Ok(next)
}

fn open_file(file: &Path, flags: c_int) -> Conn {
    let mut c = Conn::unopened(None);
    let Ok(cname) = CString::new(file.as_os_str().as_bytes()) else {
        c.err = Some("bad path".into());
        return c;
    };
    // SAFETY: plain FFI open; the handle is owned by `c`.
    let rc = unsafe {
        sqlite3_open_v2(
            cname.as_ptr(),
            &mut c.db,
            flags | FULLMUTEX,
            std::ptr::null(),
        )
    };
    if rc != 0 {
        c.err = Some(format!("can't open {}: {}", file.display(), errmsg(c.db)));
        return c;
    }
    // SAFETY: live handle.
    unsafe { sqlite3_busy_timeout(c.db, 3000) };
    c
}

fn open(path: &str, readonly: bool, copy: bool) -> Conn {
    let file = Path::new(path);
    let mut c = if copy {
        match snapshot(file) {
            Ok(snapshot) => {
                let mut c = open_file(&snapshot.0, RO);
                c._snapshot = Some(snapshot);
                c
            }
            Err(error) => Conn::unopened(Some(error)),
        }
    } else {
        if path != ":memory:" && !readonly {
            if let Some(dir) = file.parent() {
                let _ = std::fs::create_dir_all(dir);
            }
        }
        open_file(file, if readonly { RO } else { RW | CREATE })
    };
    if copy || readonly {
        if let Err(e) = run(
            &mut c,
            "pragma query_only = 1",
            &Params {
                list: vec![],
                named: HashMap::new(),
            },
            Mode::Exec,
        ) {
            c.err = Some(e);
        }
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
        for i in 1..=n {
            let name = sqlite3_bind_parameter_name(s, i);
            let v = if name.is_null() || *name == b'?' as c_char {
                p.list.get(i as usize - 1)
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
    if c.db.is_null() {
        return Ok(Out::Rows(vec![], vec![]));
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
            let mut n = 0;
            loop {
                match sqlite3_step(s) {
                    ROW => {
                        if mode != Mode::Exec {
                            // SQLite can recompile a cached statement during the first step.
                            if n == 0 {
                                n = sqlite3_column_count(s);
                                let mut names = Vec::with_capacity(n as usize);
                                for i in 0..n {
                                    let name = sqlite3_column_name(s, i);
                                    if name.is_null() {
                                        done(s);
                                        return Err("Could not read the column names".into());
                                    }
                                    names.push(CStr::from_ptr(name).to_string_lossy().into_owned());
                                }
                                if !cols.is_empty() && cols != names {
                                    done(s);
                                    return Err(
                                        "Query result columns differ. Run each query separately."
                                            .into(),
                                    );
                                }
                                cols = names;
                            }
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
            let optional = copy && flag("_optional");
            let path = if path == ":memory:" {
                path
            } else {
                crate::paths::expand(&path).to_string_lossy().into_owned()
            };
            let (tx, rx) = channel::<Job>();
            std::thread::Builder::new()
                .name("zwei.db".into())
                .spawn(move || {
                    let mut c = if optional && matches!(Path::new(&path).try_exists(), Ok(false)) {
                        Conn::unopened(None)
                    } else {
                        open(&path, readonly, copy)
                    };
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

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch_db() -> Snapshot {
        let (path, _) = crate::writer::temp(copies().unwrap(), 0o600).unwrap();
        Snapshot(path)
    }

    fn no_params() -> Params {
        Params {
            list: vec![],
            named: HashMap::new(),
        }
    }

    fn numbers(db: &mut Conn, sql: &str, p: &Params) -> Vec<i64> {
        let Out::Rows(_, rows) = run(db, sql, p, Mode::One).unwrap() else {
            panic!("expected rows");
        };
        rows.into_iter()
            .flatten()
            .map(|val| match val {
                Val::Int(n) => n,
                _ => panic!("expected integer"),
            })
            .collect()
    }

    #[test]
    fn binds_positional_values_by_sqlite_slot() {
        let mut db = open(":memory:", false, false);
        let p = Params {
            list: vec![Val::Int(10), Val::Int(20), Val::Int(30), Val::Int(40)],
            named: HashMap::from([("name".into(), Val::Int(7))]),
        };
        assert_eq!(numbers(&mut db, "select ?1, ?, ?1", &p), [10, 20, 10]);
        assert_eq!(numbers(&mut db, "select ?3, ?", &p), [30, 40]);
        assert_eq!(numbers(&mut db, "select :name, ?, ?3", &p), [7, 20, 30]);
    }

    #[test]
    fn recompiled_queries_use_current_columns_and_batches_cannot_mix_labels() {
        let mut db = open(":memory:", false, false);
        let p = no_params();
        run(
            &mut db,
            "create table t(x); insert into t values (1)",
            &p,
            Mode::Exec,
        )
        .unwrap();
        assert_eq!(numbers(&mut db, "select * from t", &p), [1]);
        run(
            &mut db,
            "alter table t add column y; update t set y=2",
            &p,
            Mode::Exec,
        )
        .unwrap();
        assert_eq!(numbers(&mut db, "select * from t", &p), [1, 2]);
        let out = run(
            &mut db,
            "select 1 as x; select 2 as y, 3 as z",
            &p,
            Mode::All,
        );
        assert!(matches!(out, Err(e) if e.contains("columns differ")));
        let out = run(&mut db, "select 1 as x; select 2 as x", &p, Mode::All);
        assert!(matches!(out, Ok(Out::Rows(_, rows)) if rows.len() == 2));
    }

    #[test]
    fn stale_snapshot_cleanup_ignores_symlinks_and_unrelated_names() {
        use std::fs;
        use std::os::unix::fs::{symlink, DirBuilderExt};
        let dir = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
        let file = ".zwei-write-2147483647-33.tmp-wal";
        let stale = dir.join("zwei-db-2147483647-100");
        let other = dir.join("zwei-db-2147483647-other");
        for path in [&stale, &other] {
            fs::DirBuilder::new().mode(0o700).create(path).unwrap();
            fs::write(path.join(file), b"").unwrap();
        }
        let keep = stale.join(format!("{file}.txt"));
        fs::write(&keep, b"").unwrap();
        symlink(&other, dir.join("zwei-db-2147483647-200")).unwrap();
        clean_snapshots(&dir);
        assert!(!stale.join(file).exists());
        assert!(keep.is_file() && other.join(file).is_file());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn snapshot_cache_reuses_hot_paths_and_limits_disk_cost() {
        let mut cache = Cache::new();
        let hot = cache_slot(&mut cache, Path::new("hot"));
        for n in 1..=15 {
            cache_slot(&mut cache, Path::new(&n.to_string()));
            assert!(Arc::ptr_eq(&hot, &cache_slot(&mut cache, Path::new("hot"))));
        }
        assert_eq!(cache.len(), 8);
        set_size(&mut cache, &hot, 200 << 20);
        let next = cache_slot(&mut cache, Path::new("new"));
        set_size(&mut cache, &next, 100 << 20);
        assert_eq!(cache.len(), 1);
        assert!(Arc::ptr_eq(&cache[0].slot, &next));
    }

    #[test]
    fn snapshots_include_wal_and_keep_active_generations_isolated() {
        let source = scratch_db();
        let mut writer = open_file(&source.0, RW);
        let p = no_params();
        run(&mut writer,
            "pragma journal_mode=wal; pragma wal_autocheckpoint=0; create table t(v); insert into t values (1)",
            &p, Mode::Exec).unwrap();

        let open_copy = || open(source.0.to_str().unwrap(), true, true);
        let mut old = open_copy();
        let same = open_copy();
        assert!(Arc::ptr_eq(
            old._snapshot.as_ref().unwrap(),
            same._snapshot.as_ref().unwrap()
        ));
        assert_eq!(numbers(&mut old, "select sum(v) from t", &p), [1]);
        run(&mut writer, "insert into t values (2)", &p, Mode::Exec).unwrap();
        let mut new = open_copy();
        assert_eq!(numbers(&mut new, "select sum(v) from t", &p), [3]);
        assert_eq!(numbers(&mut old, "select sum(v) from t", &p), [1]);
        run(&mut new, "pragma query_only=off", &p, Mode::Exec).unwrap();
        assert!(run(&mut new, "delete from t", &p, Mode::Exec).is_err());
    }

    #[test]
    fn snapshots_read_wal_while_the_source_is_exclusively_locked() {
        let source = scratch_db();
        let mut writer = open_file(&source.0, RW);
        let p = no_params();
        run(&mut writer,
            "pragma locking_mode=exclusive; pragma journal_mode=wal; create table t(v); insert into t values (7)",
            &p, Mode::Exec).unwrap();
        let mut reader = open_file(&source.0, RO);
        unsafe { sqlite3_busy_timeout(reader.db, 50) };
        assert!(run(&mut reader, "select v from t", &p, Mode::One).is_err());
        let mut snapshot = open(source.0.to_str().unwrap(), true, true);
        assert_eq!(numbers(&mut snapshot, "select v from t", &p), [7]);
    }
}
