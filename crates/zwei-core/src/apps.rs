//! Installed application discovery: a bounded walk of the usual roots that
//! descends into nested folders but never into bundles. Scans run on a
//! background thread; the latest list is cached for the process.
use serde_json::{json, Value as JV};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::sync::{Arc, Mutex};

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
            if !path.join("Contents/Info.plist").is_file() {
                continue;
            }
            let real = std::fs::canonicalize(&path).unwrap_or_else(|_| path.clone());
            if seen.insert(real.to_string_lossy().into_owned()) {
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

fn save(list: &[App]) {
    let Some(path) = CACHE_FILE.get() else { return };
    let apps: Vec<_> = list.iter().map(|a| json!([a.name, a.path])).collect();
    let doc = json!({ "version": CACHE_VERSION, "apps": apps });
    let _ = crate::writer::atomic(path, doc.to_string().as_bytes());
}

pub fn load(path: PathBuf) {
    let cached = std::fs::read(&path)
        .ok()
        .and_then(|b| serde_json::from_slice::<JV>(&b).ok())
        .filter(|v| v["version"] == CACHE_VERSION);
    if CACHE_FILE.set(path).is_err() {
        return;
    }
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
    let mut c = CACHE.lock().unwrap();
    if c.list.is_none() {
        c.list = Some(Arc::new(list));
        c.gen += 1;
        start(&mut c);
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

fn start(c: &mut Cache) {
    if c.scanning {
        return;
    }
    c.scanning = true;
    let spawned = std::thread::Builder::new()
        .name("zwei-apps".into())
        .spawn(|| loop {
            let list = std::panic::catch_unwind(scan).ok();
            let mut c = CACHE.lock().unwrap();
            let updated = list.filter(|l| c.list.as_deref() != Some(l)).map(Arc::new);
            if let Some(list) = &updated {
                c.list = Some(list.clone());
                c.gen += 1;
            }
            drop(c);
            if let Some(list) = updated {
                save(&list);
            }
            let mut c = CACHE.lock().unwrap();
            if std::mem::take(&mut c.again) {
                continue;
            }
            let hooks = std::mem::take(&mut c.hooks);
            let gen = c.gen;
            c.scanning = false;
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
    if c.list.is_some() && !c.scanning {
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
    if c.scanning {
        c.again = true;
    } else {
        start(&mut c);
    }
}

pub fn gen() -> u64 {
    CACHE.lock().unwrap().gen
}

/// The cached list. Before the first scan finishes it is empty, and the scan's
/// `ready` hooks see the new generation.
pub fn list() -> (Arc<Vec<App>>, u64) {
    let mut c = CACHE.lock().unwrap();
    if let Some(l) = &c.list {
        return (l.clone(), c.gen);
    }
    start(&mut c);
    if !c.scanning {
        let list = Arc::new(scan());
        c.list = Some(list.clone());
        c.gen += 1;
        return (list, c.gen);
    }
    (Arc::default(), c.gen)
}
