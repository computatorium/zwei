//! Installed application discovery: a bounded walk of the usual roots that
//! descends into nested folders but never into bundles. Scans run on a
//! background thread; the latest list is cached for the process.
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::sync::{Arc, Mutex};

#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct App {
    pub name: String,
    pub path: String,
    pub real: Option<String>,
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

type Catalog = HashMap<PathBuf, App>;

fn add(path: &Path, apps: &mut Catalog) {
    let Ok(real) = std::fs::canonicalize(path) else {
        return;
    };
    let Some(name) = path.file_stem().and_then(|s| s.to_str()) else {
        return;
    };
    let app = App {
        name: name.to_owned(),
        path: path.to_string_lossy().into_owned(),
        real: (real != path).then(|| real.to_string_lossy().into_owned()),
    };
    // A direct path wins over any alias regardless of directory enumeration order.
    if apps.get(&real).is_none_or(|old| {
        (path.is_symlink(), &app.path) < (Path::new(&old.path).is_symlink(), &old.path)
    }) {
        apps.insert(real, app);
    }
}

fn walk(dir: &Path, depth: u8, nested: bool, apps: &mut Catalog) {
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
            add(&path, apps);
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
        walk(&d, depth - 1, true, apps);
    }
}

pub fn scan() -> Vec<App> {
    let mut apps = Catalog::with_capacity(320);
    for (root, depth) in ROOTS {
        walk(&crate::paths::expand(root), *depth, false, &mut apps);
    }
    for name in CORE_SERVICES {
        add(
            Path::new(&format!("/System/Library/CoreServices/{name}.app")),
            &mut apps,
        );
    }
    let mut out: Vec<_> = apps.into_values().collect();
    out.sort_by_cached_key(|a| (a.name.to_lowercase(), a.path.clone()));
    out
}

static CACHE_FILE: OnceLock<PathBuf> = OnceLock::new();
const CACHE_VERSION: u64 = 2;

#[derive(Serialize, Deserialize)]
struct Disk<T> {
    version: u64,
    apps: T,
}

fn save(list: &[App]) {
    if let Some(path) = CACHE_FILE.get() {
        let _ = crate::writer::json(
            path,
            &Disk {
                version: CACHE_VERSION,
                apps: list,
            },
        );
    }
}

fn decode(bytes: &[u8]) -> Option<Vec<App>> {
    let mut cache = serde_json::from_slice::<Disk<Vec<App>>>(bytes).ok()?;
    if cache.version != CACHE_VERSION {
        return None;
    }
    cache.apps.retain(|a| {
        let path = Path::new(&a.path);
        path.is_absolute()
            && path
                .extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("app"))
            && path.file_stem().and_then(|s| s.to_str()) == Some(a.name.as_str())
    });
    (!cache.apps.is_empty()).then_some(cache.apps)
}

pub fn load(path: PathBuf) {
    if CACHE_FILE.set(path.clone()).is_err() {
        return;
    }
    let Some(list) = std::fs::metadata(&path)
        .ok()
        .filter(|m| m.is_file() && m.len() < 8 * 1024 * 1024)
        .and_then(|_| std::fs::read(&path).ok())
        .and_then(|b| decode(&b))
    else {
        return;
    };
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

static AVAILABLE: std::sync::Condvar = std::sync::Condvar::new();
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
                AVAILABLE.notify_all();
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
    (Arc::default(), c.gen)
}

/// A cold CLI invocation may exit before the normal refresh callback runs.
pub fn list_wait() -> (Arc<Vec<App>>, u64) {
    let (list, gen) = list();
    if gen != 0 {
        return (list, gen);
    }
    let (c, _) = AVAILABLE
        .wait_timeout_while(
            CACHE.lock().unwrap(),
            std::time::Duration::from_millis(250),
            |c| c.scanning && c.list.is_none(),
        )
        .unwrap();
    (c.list.clone().unwrap_or_default(), c.gen)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn distinct_copies_survive_but_aliases_and_nested_helpers_do_not() {
        let root = crate::paths::staging(&std::env::temp_dir()).unwrap();
        let app = root.join("Example.app");
        for p in [
            &app,
            &root.join("Other/Example.APP"),
            &app.join("Contents/Helper.app"),
        ] {
            std::fs::create_dir_all(p.join("Contents")).unwrap();
            std::fs::write(p.join("Contents/Info.plist"), b"").unwrap();
        }
        std::os::unix::fs::symlink(&app, root.join("Alias.app")).unwrap();
        let mut apps = Catalog::new();
        add(&root.join("Alias.app"), &mut apps);
        walk(&root, 4, false, &mut apps);
        let out: Vec<_> = apps.into_values().collect();
        assert!(!out.iter().any(|a| a.path.ends_with("Alias.app")));
        let cache = Disk {
            version: CACHE_VERSION,
            apps: &out,
        };
        assert!(decode(&serde_json::to_vec(&cache).unwrap()) == Some(out.clone()));
        assert_eq!(out.len(), 2);
        assert!(out.iter().any(|a| a.path.ends_with("Other/Example.APP")));
        assert!(out
            .iter()
            .any(|a| Path::new(a.real.as_ref().unwrap_or(&a.path)) == app.canonicalize().unwrap()));
        std::fs::remove_dir_all(root).unwrap();
    }
}
