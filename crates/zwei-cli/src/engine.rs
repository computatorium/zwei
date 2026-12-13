//! Calls go to the running app over IPC, else to a headless engine on the same files.
use serde_json::Value as JV;
use std::rc::Rc;
use std::time::Duration;
use zwei_core::{ipc, paths::Paths, Client, Core};

pub struct Engine {
    pub paths: Paths,
    pub core: Option<Rc<Core>>,
    wait: Duration,
}

impl Engine {
    pub fn new(paths: Paths, wait: Duration) -> Self {
        Engine {
            paths,
            core: None,
            wait,
        }
    }

    pub fn running(&self) -> bool {
        ipc::running(&self.paths)
    }

    pub fn headless(&mut self) -> Rc<Core> {
        self.core
            .get_or_insert_with(|| {
                let core = Core::new(None);
                core.st.quiet.set(true);
                core.boot();
                core
            })
            .clone()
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
        if let Some(v) = self.request(method, args.clone())? {
            return Ok(v);
        }
        let core = self.headless();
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
