//! Calls go to the running app over IPC, else to a headless engine on the same files.
use serde_json::Value as JV;
use std::rc::Rc;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::{Duration, Instant};
use zwei_core::{ipc, paths::Paths, Client, Core};

pub struct Engine {
    pub paths: Paths,
    pub core: Option<Rc<Core>>,
    wait: Duration,
    pub app_route: Option<bool>,
    pub cancel: Arc<AtomicBool>,
    watch: bool,
    last: Option<(Instant, u64)>,
}

impl Engine {
    pub fn new(paths: Paths, wait: Duration) -> Self {
        Engine {
            paths,
            core: None,
            wait,
            app_route: None,
            cancel: Arc::default(),
            watch: false,
            last: None,
        }
    }

    pub fn running(&self) -> bool {
        ipc::running(&self.paths)
    }

    pub fn begin_request(&mut self) {
        self.app_route = None;
        self.watch = true;
    }

    pub fn headless(&mut self) -> Result<Rc<Core>, String> {
        if std::mem::take(&mut self.watch)
            && (self.core.is_none()
                || self
                    .last
                    .is_none_or(|(t, _)| t.elapsed() >= Duration::from_millis(200)))
        {
            let version = stamp(&self.paths);
            if self.last.is_some_and(|(_, before)| before != version) {
                self.close();
            }
            self.last = Some((Instant::now(), version));
        }

        if let Some(core) = &self.core {
            return Ok(core.clone());
        }
        let core = Core::installed(None)?;
        core.st.quiet.set(true);
        core.boot();
        self.core = Some(core.clone());
        Ok(core)
    }

    /// Run quit handlers and drop the headless engine, if one was started.
    pub fn close(&mut self) {
        if let Some(core) = self.core.take() {
            core.shutdown();
        }
    }

    /// `Ok(None)` when the app isn't running.
    pub fn request(&self, method: &str, args: JV) -> Result<Option<JV>, String> {
        ipc::request(&self.paths, method, args, Some(self.wait))
    }

    pub fn rpc(&mut self, method: &str, args: JV) -> Result<JV, String> {
        match self.app_route {
            Some(true) => return self.app_only(method, args),
            Some(false) => return self.local(method, args),
            None => {}
        }
        if let Some(v) = self.request(method, args.clone())? {
            self.app_route = Some(true);
            return Ok(v);
        }
        self.app_route = Some(false);
        self.local(method, args)
    }

    pub fn cancelled(&self) -> bool {
        self.cancel.load(Ordering::Relaxed)
    }

    pub fn app_only(&self, method: &str, args: JV) -> Result<JV, String> {
        self.request(method, args)?
            .ok_or_else(|| "Zwei is not running. Start it with `zwei app start`.".to_string())
    }

    pub fn reload_saved(&self, what: &str, installed: Option<&str>) -> Result<(), String> {
        let check = || -> Result<(), String> {
            if self.request("reload", JV::Null)?.is_none() {
                return Ok(());
            }
            if let Some(name) = installed {
                return loaded(&self.app_only("packages", JV::Null)?, name);
            }
            let st = self.app_only("status", JV::Null)?;
            let errors = st["errors"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(JV::as_str)
                .collect::<Vec<_>>();
            if errors.is_empty() {
                Ok(())
            } else {
                Err(errors.join("\n"))
            }
        };
        check().map_err(|e| {
            format!("{what}. Reload reported errors. Fix them and run `zwei reload`: {e}")
        })
    }

    pub fn local(&mut self, method: &str, args: JV) -> Result<JV, String> {
        let core = self.headless()?;
        if method == "query" {
            return core
                .query_wait(args, Duration::from_secs(1))
                .map(|o| o.into_json());
        }
        let r = core
            .call(Client::Remote, method, args)
            .map(|o| o.into_json());
        core.pump();
        r
    }
}

pub fn loaded(list: &JV, name: &str) -> Result<(), String> {
    let entry = list
        .as_array()
        .into_iter()
        .flatten()
        .find(|p| p["install_name"] == name);
    match entry {
        Some(p) if p["load_error"] != true => Ok(()),
        _ => {
            let why = entry
                .and_then(|p| p["reason"].as_str())
                .unwrap_or("Check the package in Settings");
            Err(format!("`{name}` is on disk but failed to load: {why}. Fix it and run `zwei reload`, or remove it with `zwei pkg rm {name}`."))
        }
    }
}

/// Changes whenever a Lua file under the config or packages dir changes.
fn stamp(paths: &Paths) -> u64 {
    use std::hash::{DefaultHasher, Hash, Hasher};
    use std::os::unix::fs::MetadataExt;
    let mut pending = vec![paths.config.clone(), paths.plugins.clone()];
    let mut seen = std::collections::HashSet::new();
    let mut result = 0;
    while let Some(dir) = pending.pop() {
        let Ok(meta) = dir.metadata() else { continue };
        if !seen.insert((meta.dev(), meta.ino())) {
            continue;
        }
        for entry in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            let path = entry.path();
            if entry.file_name().to_string_lossy().starts_with('.') {
                continue;
            }
            let Ok(meta) = path.metadata() else { continue };
            if meta.is_dir() {
                if dir == paths.plugins || !path.is_symlink() {
                    pending.push(path);
                }
            } else if path.extension().is_some_and(|e| e == "lua") {
                let mut hash = DefaultHasher::new();
                (
                    path,
                    meta.ino(),
                    meta.len(),
                    meta.mtime(),
                    meta.mtime_nsec(),
                    meta.ctime(),
                    meta.ctime_nsec(),
                )
                    .hash(&mut hash);
                result ^= hash.finish();
            }
        }
    }
    result
}
