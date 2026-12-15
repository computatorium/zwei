use crate::engine::{ActionSnapshot, ResultRef, Source, View};
use crate::frecency::Frecency;
use crate::options::Options;
use crate::paths::Paths;
use mlua::{Function, RegistryKey};
use serde_json::Value as JV;
use std::cell::{Cell, LazyCell, RefCell};
use std::cmp::Reverse;
use std::collections::{BinaryHeap, HashMap, VecDeque};
use std::ffi::{c_char, CStr, CString};
use std::fs::File;
use std::io::Write;
use std::process::{Child, ExitStatus};
use std::rc::{Rc, Weak};
use std::sync::atomic::AtomicBool;
use std::sync::mpsc::{self, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub type HostFn = extern "C" fn(*const c_char, *const c_char) -> *mut c_char;
pub type Job = Box<dyn FnOnce(&crate::Core) + Send>;

#[derive(Clone)]
pub struct Spawner {
    pub tx: Sender<Job>,
    pub host: Option<HostFn>,
}

impl Spawner {
    pub fn post(&self, job: Job) {
        let _ = self.tx.send(job);
        self.wake();
    }

    pub fn wake(&self) {
        if let Some(h) = self.host {
            let out = h(c"wake".as_ptr(), c"null".as_ptr());
            if !out.is_null() {
                // SAFETY: host replies are malloc'd and owned by us.
                unsafe { libc::free(out.cast()) };
            }
        }
    }
}

pub enum Timer {
    Lua {
        cb: RegistryKey,
        every: Option<f64>,
        due: Instant,
    },
    Debounce {
        source: u64,
        client: Client,
        request: u64,
    },
    RemoteQuery,
    Flush,
}

enum TimerMsg {
    At(Instant, u64, u64),
    Cancel(u64),
    /// Forget timers from epochs before this one.
    Epoch(u64),
}

pub struct TimerQueue(Sender<TimerMsg>);

impl TimerQueue {
    pub fn start(spawner: Spawner) -> TimerQueue {
        let (tx, rx) = mpsc::channel();
        std::thread::Builder::new()
            .name("zwei-timers".into())
            .spawn(move || {
                let mut heap = BinaryHeap::<Reverse<(Instant, u64, u64)>>::new();
                loop {
                    let msg = if let Some(&Reverse((due, id, epoch))) = heap.peek() {
                        let delay = due.saturating_duration_since(Instant::now());
                        if delay.is_zero() {
                            heap.pop();
                            spawner.post(Box::new(move |core| core.fire_timer(id, epoch)));
                            continue;
                        }
                        match rx.recv_timeout(delay) {
                            Ok(next) => next,
                            Err(RecvTimeoutError::Timeout) => continue,
                            Err(RecvTimeoutError::Disconnected) => break,
                        }
                    } else {
                        let Ok(next) = rx.recv() else { break };
                        next
                    };
                    match msg {
                        TimerMsg::At(due, id, epoch) => heap.push(Reverse((due, id, epoch))),
                        TimerMsg::Cancel(id) => heap.retain(|r| r.0 .1 != id),
                        TimerMsg::Epoch(e) => heap.retain(|r| r.0 .2 >= e),
                    }
                }
            })
            .expect("timer thread");
        TimerQueue(tx)
    }

    pub fn at(&self, id: u64, epoch: u64, due: Instant) {
        let _ = self.0.send(TimerMsg::At(due, id, epoch));
    }

    pub fn cancel(&self, id: u64) {
        let _ = self.0.send(TimerMsg::Cancel(id));
    }

    pub fn epoch(&self, epoch: u64) {
        let _ = self.0.send(TimerMsg::Epoch(epoch));
    }
}

pub fn secs(v: f64) -> Duration {
    Duration::from_secs_f64(if v.is_finite() {
        v.clamp(0.0, 3.0e9)
    } else {
        3.0e9
    })
}

#[derive(Clone)]
pub struct ChildPid(Arc<Mutex<Option<u32>>>);

impl ChildPid {
    pub fn new(child: &Child) -> Self {
        Self(Arc::new(Mutex::new(Some(child.id()))))
    }

    pub fn exited(&self) -> bool {
        self.0.lock().unwrap().is_none()
    }

    pub fn signal(&self, sig: i32) -> bool {
        let guard = self.0.lock().unwrap();
        // The worker retires the PID under this lock before reaping it.
        // Children lead their own process group, so this reaches what they started too.
        guard.is_some_and(|pid| unsafe {
            libc::kill(-(pid as i32), sig) == 0 || libc::kill(pid as i32, sig) == 0
        })
    }

    pub fn wait(&self, child: &mut Child) -> std::io::Result<ExitStatus> {
        let mut info = std::mem::MaybeUninit::uninit();
        loop {
            // Observe exit without reaping so cancellation stays available during the wait.
            let r = unsafe {
                libc::waitid(
                    libc::P_PID,
                    child.id(),
                    info.as_mut_ptr(),
                    libc::WEXITED | libc::WNOWAIT,
                )
            };
            if r == 0 || std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted {
                break;
            }
        }
        self.0.lock().unwrap().take();
        child.wait()
    }
}

pub struct Proc {
    pub pid: ChildPid,
    pub stdin: Option<mpsc::SyncSender<Vec<u8>>>,
}

pub struct Trampolines {
    pub run: Function,
    pub items: Function,
    pub query: Function,
    pub cancel_query: Function,
}

#[derive(Default)]
pub struct Results {
    pub gen: u64,
    pub view: u64,
    pub refs: Vec<ResultRef>,
    pub loading: Vec<u64>,
}

#[derive(Clone, Copy, PartialEq)]
pub enum Client {
    Ui,
    Remote,
}

pub struct State {
    me: RefCell<Weak<State>>,
    pub paths: Paths,
    pub host: Option<HostFn>,
    pub spawner: Spawner,
    pub timer_queue: TimerQueue,
    pub started: Instant,
    pub epoch: Cell<u64>,
    ids: Cell<u64>,
    pub depth: Cell<u32>,

    pub sources: RefCell<Vec<Source>>,
    pub(crate) search_policy: RefCell<Option<Rc<crate::engine::Policy>>>,
    pub views: RefCell<Vec<View>>,
    pub view_gen: Cell<u64>,
    pub results: RefCell<[Results; 2]>,
    pub(crate) action_snapshot: RefCell<Option<ActionSnapshot>>,
    pub query_text: RefCell<String>,
    pub frecency: RefCell<Frecency>,
    pub matcher: Rc<LazyCell<RefCell<nucleo_matcher::Matcher>>>,
    pub options: RefCell<Options>,
    pub tramp: RefCell<Option<Trampolines>>,

    pub callbacks: RefCell<HashMap<u64, RegistryKey>>,
    pub timers: RefCell<HashMap<u64, Timer>>,
    pub replies: RefCell<HashMap<u64, Sender<JV>>>,
    pub holds: RefCell<HashMap<u64, u32>>,
    pub procs: RefCell<HashMap<u64, Proc>>,
    pub workers: RefCell<HashMap<u64, Arc<AtomicBool>>>,

    pub canvas: crate::canvas::Canvas,
    pub index: Arc<crate::index::Index>,

    pub owner: RefCell<String>,
    pub errors: RefCell<Vec<String>>,
    pub log: RefCell<VecDeque<String>>,
    log_file: RefCell<Option<File>>,
    last_report: RefCell<(String, Instant)>,
    pub reload_pending: Cell<bool>,
    pub ui_dirty: Cell<bool>,
    pub view_dirty: Cell<bool>,
    pub flush_scheduled: Cell<bool>,
    pub quiet: Cell<bool>,
    /// The last rooted empty query's ranking, reused until its inputs change.
    pub(crate) empty_rank: RefCell<Option<crate::engine::rank::Cached>>,
}

pub(crate) fn new_matcher() -> nucleo_matcher::Matcher {
    let mut config = nucleo_matcher::Config::DEFAULT;
    config.prefer_prefix = true;
    nucleo_matcher::Matcher::new(config)
}

pub(crate) fn shared_matcher() -> Rc<LazyCell<RefCell<nucleo_matcher::Matcher>>> {
    Rc::new(LazyCell::new(|| RefCell::new(new_matcher())))
}

impl Drop for State {
    fn drop(&mut self) {
        self.index.stop();
    }
}

impl State {
    pub fn new(paths: Paths, host: Option<HostFn>, spawner: Spawner) -> Rc<State> {
        if std::fs::metadata(&paths.log).is_ok_and(|m| m.len() > 1 << 20) {
            let _ = std::fs::rename(&paths.log, paths.log.with_extension("log.1"));
        }
        let mut index = crate::index::Index::new(paths.state.join("index.bin"));
        let notifier = spawner.clone();
        index.on_publish(move || {
            notifier.post(Box::new(|core| {
                core.st.refresh_file_sources();
            }));
        });
        let index = Arc::new(index);
        let st = Rc::new(State {
            me: RefCell::new(Weak::new()),
            frecency: RefCell::new(Frecency::load(paths.state.join("frecency.json"))),
            options: RefCell::new(Options::new(paths.init_lua.clone())),
            timer_queue: TimerQueue::start(spawner.clone()),
            log_file: RefCell::new(
                std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(&paths.log)
                    .ok(),
            ),
            paths,
            host,
            spawner,
            started: Instant::now(),
            epoch: Cell::new(1),
            ids: Cell::new(1),
            depth: Cell::new(0),
            sources: RefCell::default(),
            search_policy: RefCell::default(),
            views: RefCell::default(),
            view_gen: Cell::new(1),
            results: RefCell::default(),
            action_snapshot: RefCell::default(),
            query_text: RefCell::default(),
            matcher: shared_matcher(),
            tramp: RefCell::new(None),
            callbacks: RefCell::default(),
            timers: RefCell::default(),
            replies: RefCell::default(),
            holds: RefCell::default(),
            procs: RefCell::default(),
            workers: RefCell::default(),
            canvas: crate::canvas::Canvas::default(),
            index,
            owner: RefCell::default(),
            errors: RefCell::default(),
            log: RefCell::default(),
            last_report: RefCell::new((String::new(), Instant::now())),
            reload_pending: Cell::new(false),
            ui_dirty: Cell::new(false),
            view_dirty: Cell::new(false),
            flush_scheduled: Cell::new(false),
            quiet: Cell::new(false),
            empty_rank: RefCell::new(None),
        });
        *st.me.borrow_mut() = Rc::downgrade(&st);
        st
    }

    pub fn rc(&self) -> Rc<State> {
        self.me.borrow().upgrade().expect("state alive")
    }

    pub fn next_id(&self) -> u64 {
        let id = self.ids.get();
        self.ids.set(id + 1);
        id
    }

    pub fn headless(&self) -> bool {
        self.host.is_none()
    }

    pub fn host_call(&self, op: &str, args: &JV) -> JV {
        let Some(host) = self.host else {
            return JV::Null;
        };
        let (Ok(op), Ok(args)) = (CString::new(op), CString::new(args.to_string())) else {
            return JV::Null;
        };
        let out = host(op.as_ptr(), args.as_ptr());
        if out.is_null() {
            return JV::Null;
        }
        // SAFETY: the host returns a NUL-terminated malloc'd buffer that we now own.
        let text = unsafe { CStr::from_ptr(out) }
            .to_string_lossy()
            .into_owned();
        unsafe { libc::free(out.cast()) };
        serde_json::from_str(&text).unwrap_or(JV::Null)
    }

    pub(crate) fn refresh_file_sources(&self) {
        crate::engine::mark_dirty(self, Some("files"));
        crate::engine::mark_dirty(self, Some("files.root"));
    }

    pub fn opt(&self, key: &str) -> JV {
        self.options.borrow().get(key)
    }

    pub fn opt_num(&self, key: &str, default: f64) -> f64 {
        self.options
            .borrow()
            .with(key, JV::as_f64)
            .unwrap_or(default)
    }

    pub fn opt_bool(&self, key: &str, default: bool) -> bool {
        self.options
            .borrow()
            .with(key, JV::as_bool)
            .unwrap_or(default)
    }

    pub fn opt_is(&self, key: &str, value: &str) -> bool {
        self.options
            .borrow()
            .with(key, |v| v.as_str() == Some(value))
    }

    pub fn after(&self, timer: Timer, delay: f64) -> u64 {
        let id = self.next_id();
        self.timers.borrow_mut().insert(id, timer);
        self.timer_queue
            .at(id, self.epoch.get(), Instant::now() + secs(delay));
        id
    }

    /// Persist usage data shortly, off the interaction path.
    pub fn schedule_flush(&self) {
        if !self.flush_scheduled.replace(true) {
            self.after(Timer::Flush, 0.4);
        }
    }

    pub fn flush(&self) {
        self.flush_scheduled.set(false);
        self.frecency.borrow_mut().flush();
    }

    pub fn log(&self, level: &str, msg: &str) {
        let t = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let line = format!("{t} {level:<5} {msg}");
        let rank = |l: &str| {
            ["debug", "info", "warn", "error"]
                .iter()
                .position(|x| *x == l)
                .unwrap_or(1)
        };
        let floor = self.options.try_borrow().map_or(0, |o| {
            o.def("advanced.log_level").map_or(0, |_| {
                rank(o.get("advanced.log_level").as_str().unwrap_or("debug"))
            })
        });
        if rank(level) < floor {
            return;
        }
        if let Some(f) = self.log_file.borrow_mut().as_mut() {
            let _ = writeln!(f, "{line}");
        }
        if self.headless() && !self.quiet.get() && level != "debug" {
            eprintln!("zwei: {msg}");
        }
        let mut log = self.log.borrow_mut();
        if log.len() >= 300 {
            log.pop_front();
        }
        log.push_back(line);
    }

    pub fn clear_errors(&self) {
        self.errors.borrow_mut().clear();
        self.last_report.replace((String::new(), Instant::now()));
    }

    pub fn report(&self, origin: &str, msg: &str) {
        let text = if origin.is_empty() {
            msg.to_string()
        } else {
            format!("{origin}: {msg}")
        };
        {
            let mut last = self.last_report.borrow_mut();
            if last.0 == text && last.1.elapsed() < Duration::from_secs(5) {
                return;
            }
            *last = (text.clone(), Instant::now());
        }
        self.log("error", &text);
        {
            let mut errors = self.errors.borrow_mut();
            if errors.len() < 30 && !errors.contains(&text) {
                errors.push(text);
            }
        }
        self.ui_dirty.set(true);
    }
}
