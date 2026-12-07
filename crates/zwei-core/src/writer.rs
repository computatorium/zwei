//! One background thread for file writes that must land in order.
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::OnceLock;

type Job = Box<dyn FnOnce() + Send>;

static TX: OnceLock<Sender<Job>> = OnceLock::new();
static NEXT_WRITE: AtomicU64 = AtomicU64::new(0);

pub fn submit(job: Job) {
    let tx = TX.get_or_init(|| {
        let (tx, rx) = channel::<Job>();
        std::thread::Builder::new()
            .name("zwei-writer".into())
            .spawn(move || {
                for job in rx {
                    job();
                }
            })
            .expect("writer thread");
        tx
    });
    let _ = tx.send(job);
}

/// Wait until everything submitted so far has been written.
pub fn sync() {
    if TX.get().is_none() {
        return;
    }
    let (tx, rx) = channel();
    submit(Box::new(move || {
        let _ = tx.send(());
    }));
    let _ = rx.recv();
}

/// Write through a temporary file so readers never see a partial file.
pub fn atomic(path: &Path, data: &[u8]) -> io::Result<()> {
    let dir = path.parent().filter(|d| !d.as_os_str().is_empty()).unwrap_or(Path::new("."));
    fs::create_dir_all(dir)?;
    let (tmp, mut file) = loop {
        let id = NEXT_WRITE.fetch_add(1, Ordering::Relaxed);
        let tmp = dir.join(format!(".zwei-write-{}-{id}.tmp", std::process::id()));
        match OpenOptions::new().write(true).create_new(true).open(&tmp) {
            Ok(file) => break (tmp, file),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    };
    let result = file.write_all(data).and_then(|_| fs::rename(&tmp, path));
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}
