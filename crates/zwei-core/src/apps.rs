//! Installed application discovery: a bounded walk of the usual roots that
//! descends into nested folders but never into bundles. Scans run on a
//! background thread; the latest list is cached for the process.
use std::collections::HashSet;
use std::path::Path;
use std::sync::{Arc, Condvar, Mutex};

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

fn walk(dir: &Path, depth: u8, seen: &mut HashSet<String>, out: &mut Vec<App>) {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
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
        } else if depth > 0 && ft.is_dir() && !crate::index::bundle(&name) {
            walk(&path, depth - 1, seen, out);
        }
    }
}

pub fn scan() -> Vec<App> {
    let mut out = Vec::with_capacity(320);
    let mut seen = HashSet::new();
    for (root, depth) in ROOTS {
        walk(&crate::paths::expand(root), *depth, &mut seen, &mut out);
    }
    for name in CORE_SERVICES {
        let path = format!("/System/Library/CoreServices/{name}.app");
        if Path::new(&path).exists() && seen.insert(path.clone()) {
            out.push(App {
                name: name.to_string(),
                path,
            });
        }
    }
    out.sort_by_cached_key(|a| (a.name.to_lowercase(), a.path.clone()));
    out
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
            let list = scan();
            let mut c = CACHE.lock().unwrap();
            if c.list.as_deref() != Some(&list) {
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
