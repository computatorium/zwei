//! Installed application discovery: a bounded walk of the usual roots that
//! descends into nested folders but never into bundles. Scans run on a
//! background thread; the latest list is cached for the process.
use serde_json::{json, Value as JV};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::sync::{Arc, Condvar, Mutex};
use std::time::UNIX_EPOCH;

#[derive(Clone, PartialEq)]
pub struct App {
    pub name: String,
    pub path: String,
}

const ROOTS: &[(&str, u8)] = &[
    ("/Applications", 4),
    ("/System/Applications", 3),
    ("/System/Cryptexes/App/System/Applications", 2),
    ("/System/Library/CoreServices/Applications", 1),
    ("~/Applications", 4),
    ("/Applications/Setapp", 1),
];

const CORE_SERVICES: &[&str] = &[
    "Finder",
    "Screen Sharing",
    "Ticket Viewer",
    "Archive Utility",
    "Directory Utility",
];

/// Folders that hold toolchains or data, never apps.
const SKIP: &[&str] = &[
    "bin",
    "include",
    "lib",
    "libexec",
    "man",
    "node_modules",
    "share",
    "site-packages",
    "src",
];

fn walk(dir: &Path, depth: u8, nested: bool, seen: &mut HashSet<String>, out: &mut Vec<App>) {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
    let mut dirs = Vec::new();
    for e in rd.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') {
            continue;
        }
        let Ok(ft) = e.file_type() else { continue };
        let path = e.path();
        let is_dir = ft.is_dir() || (ft.is_symlink() && path.is_dir());
        if !is_dir {
            continue;
        }
        if path
            .extension()
            .is_some_and(|ext| ext.eq_ignore_ascii_case("app"))
        {
            let real = std::fs::canonicalize(&path).unwrap_or_else(|_| path.clone());
            if real.join("Contents/Info.plist").is_file()
                && seen.insert(real.to_string_lossy().into_owned())
            {
                out.push(App {
                    name: name[..name.len() - ".app".len()].to_string(),
                    path: path.to_string_lossy().into_owned(),
                });
            }
        } else if depth > 0
            && ft.is_dir()
            && !crate::index::bundle(&name)
            && !SKIP.contains(&name.as_str())
        {
            dirs.push(path);
        }
    }
    // A nested folder with this many plain subfolders is a source or data tree.
    if nested && dirs.len() > 32 {
        return;
    }
    for d in dirs {
        walk(&d, depth - 1, true, seen, out);
    }
}

pub fn scan() -> Vec<App> {
    let mut out = Vec::with_capacity(320);
    let mut seen = HashSet::new();
    for (root, depth) in ROOTS {
        walk(
            &crate::paths::expand(root),
            *depth,
            false,
            &mut seen,
            &mut out,
        );
    }
    for name in CORE_SERVICES {
        let path = format!("/System/Library/CoreServices/{name}.app");
        let real = std::fs::canonicalize(&path).map(|p| p.to_string_lossy().into_owned());
        if Path::new(&path).exists() && seen.insert(real.unwrap_or_else(|_| path.clone())) {
            out.push(App {
                name: name.to_string(),
                path,
            });
        }
    }
    out.sort_by_cached_key(|a| (a.name.to_lowercase(), a.path.clone()));
    out
}

static CACHE_FILE: OnceLock<PathBuf> = OnceLock::new();
const CACHE_VERSION: u64 = 1;

/// Modification times of the roots and their folders: an install or removal changes one.
fn stamp() -> Vec<(String, u64)> {
    fn add(p: &Path, out: &mut Vec<(String, u64)>) {
        if let Ok(t) = std::fs::metadata(p).and_then(|m| m.modified()) {
            let ns = t
                .duration_since(UNIX_EPOCH)
                .map_or(0, |d| d.as_nanos() as u64);
            out.push((p.to_string_lossy().into_owned(), ns));
        }
    }
    let mut out = Vec::new();
    for (root, _) in ROOTS {
        let root = crate::paths::expand(root);
        add(&root, &mut out);
        for e in std::fs::read_dir(&root).into_iter().flatten().flatten() {
            let name = e.file_name();
            if e.file_type().is_ok_and(|t| t.is_dir())
                && !crate::index::bundle(&name.to_string_lossy())
            {
                add(&e.path(), &mut out);
            }
        }
    }
    out.sort();
    out
}

fn save(stamp: &[(String, u64)], list: &[App]) {
    let Some(path) = CACHE_FILE.get() else { return };
    let apps: Vec<_> = list.iter().map(|a| json!([a.name, a.path])).collect();
    let doc = json!({ "version": CACHE_VERSION, "stamp": stamp, "apps": apps });
    let _ = crate::writer::atomic(path, doc.to_string().as_bytes());
}

/// Start from the list saved at `path`, so boot never waits for a scan.
/// Rescans in the background when an app folder changed since.
pub fn load(path: PathBuf) {
    let cached = std::fs::read(&path)
        .ok()
        .and_then(|b| serde_json::from_slice::<JV>(&b).ok())
        .filter(|v| v["version"] == CACHE_VERSION);
    let _ = CACHE_FILE.set(path);
    let Some(v) = cached else { return };
    let list: Vec<App> = v["apps"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|a| {
            Some(App {
                name: a[0].as_str()?.into(),
                path: a[1].as_str()?.into(),
            })
        })
        .collect();
    let fresh = serde_json::to_value(stamp()).is_ok_and(|s| s == v["stamp"]);
    let mut c = CACHE.lock().unwrap();
    if c.list.is_none() {
        c.list = Some(Arc::new(list));
        c.gen += 1;
        if !fresh {
            start(&mut c);
        }
    }
}

pub type Hook = Box<dyn FnOnce(u64) + Send>;

struct Cache {
    list: Option<Arc<Vec<App>>>,
    gen: u64,
    scanning: bool,
    again: bool,
    hooks: Vec<Hook>,
}

static CACHE: Mutex<Cache> = Mutex::new(Cache {
    list: None,
    gen: 0,
    scanning: false,
    again: false,
    hooks: Vec::new(),
});
static READY: Condvar = Condvar::new();

fn start(c: &mut Cache) {
    if c.scanning {
        c.again = true;
        return;
    }
    c.scanning = true;
    let spawned = std::thread::Builder::new()
        .name("zwei-apps".into())
        .spawn(|| loop {
            let before = stamp();
            // A failed scan keeps the last good list rather than saving an empty one.
            let list = std::panic::catch_unwind(scan).ok();
            if let Some(list) = &list {
                save(&before, list);
            }
            let mut c = CACHE.lock().unwrap();
            if let Some(list) = list.filter(|l| c.list.as_deref() != Some(l)) {
                c.list = Some(Arc::new(list));
                c.gen += 1;
            }
            READY.notify_all();
            if std::mem::take(&mut c.again) {
                continue;
            }
            c.scanning = false;
            let (hooks, gen) = (std::mem::take(&mut c.hooks), c.gen);
            drop(c);
            for h in hooks {
                h(gen);
            }
            break;
        });
    if spawned.is_err() {
        c.scanning = false;
    }
}

/// Run `then` once a list is available, scanning first if there is none.
pub fn ready(then: Hook) {
    let mut c = CACHE.lock().unwrap();
    if c.list.is_some() {
        let gen = c.gen;
        drop(c);
        then(gen);
        return;
    }
    c.hooks.push(then);
    start(&mut c);
}

/// Rescan in the background; `then` gets the generation afterwards.
pub fn rescan(then: Hook) {
    let mut c = CACHE.lock().unwrap();
    c.hooks.push(then);
    start(&mut c);
}

pub fn gen() -> u64 {
    CACHE.lock().unwrap().gen
}

/// The cached list, waiting for the first scan if none has finished.
pub fn list() -> (Arc<Vec<App>>, u64) {
    let mut c = CACHE.lock().unwrap();
    loop {
        if let Some(l) = &c.list {
            return (l.clone(), c.gen);
        }
        if !c.scanning {
            start(&mut c);
            if !c.scanning {
                let list = Arc::new(scan());
                c.list = Some(list.clone());
                c.gen += 1;
                return (list, c.gen);
            }
        }
        c = READY.wait(c).unwrap();
    }
}
