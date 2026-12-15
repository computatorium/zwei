//! One background thread for file writes that must land in order; call `sync` before exiting.
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::OnceLock;

type Job = Box<dyn FnOnce() + Send>;

static TX: OnceLock<Option<Sender<Job>>> = OnceLock::new();
static NEXT_WRITE: AtomicU64 = AtomicU64::new(0);

pub fn submit(job: Job) {
    let tx = TX.get_or_init(|| {
        let (tx, rx) = channel::<Job>();
        std::thread::Builder::new()
            .name("zwei-writer".into())
            .spawn(move || {
                for job in rx {
                    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(job));
                }
            })
            .ok()
            .map(|_| tx)
    });
    // Keep saves working under thread pressure.
    if let Some(tx) = tx {
        if let Err(e) = tx.send(job) {
            e.0();
        }
    } else {
        job();
    }
}

/// Wait until everything submitted so far has been written.
pub fn sync() {
    if !matches!(TX.get(), Some(Some(_))) {
        return;
    }
    let (tx, rx) = channel();
    submit(Box::new(move || {
        let _ = tx.send(());
    }));
    let _ = rx.recv();
}

pub fn temp_dir(dir: &Path) -> io::Result<PathBuf> {
    loop {
        let id = NEXT_WRITE.fetch_add(1, Ordering::Relaxed);
        let tmp = dir.join(format!(".zwei-stage-{}-{id}", std::process::id()));
        match fs::DirBuilder::new().mode(0o700).create(&tmp) {
            Ok(()) => return Ok(tmp),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    }
}

/// A new, empty file in `dir` for staging a write, created with `mode` (less the umask).
pub fn temp(dir: &Path, mode: u32) -> io::Result<(PathBuf, File)> {
    loop {
        let id = NEXT_WRITE.fetch_add(1, Ordering::Relaxed);
        let tmp = dir.join(format!(".zwei-write-{}-{id}.tmp", std::process::id()));
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(mode)
            .open(&tmp)
        {
            Ok(file) => return Ok((tmp, file)),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    }
}

/// Write through a temporary file so readers never see a partial file.
/// A symlink keeps pointing at its file, and the file keeps its permissions.
pub fn atomic(path: &Path, data: &[u8]) -> io::Result<()> {
    atomic_mode(path, data, 0o666)
}

/// `atomic`, creating a missing file with `mode` (less the umask).
pub fn atomic_mode(path: &Path, data: &[u8], mode: u32) -> io::Result<()> {
    atomic_with(path, mode, |file| file.write_all(data))
}

pub fn json(path: &Path, value: &impl serde::Serialize) -> io::Result<()> {
    atomic_with(path, 0o600, |file| {
        let mut out = io::BufWriter::new(file);
        serde_json::to_writer(&mut out, value)?;
        out.flush()
    })
}

fn atomic_with(
    path: &Path,
    mode: u32,
    write: impl FnOnce(&mut File) -> io::Result<()>,
) -> io::Result<()> {
    let real = path
        .is_symlink()
        .then(|| fs::canonicalize(path).ok())
        .flatten();
    let path = real.as_deref().unwrap_or(path);
    replace(path, mode, |file| {
        if let Ok(m) = fs::metadata(path) {
            file.set_permissions(m.permissions())?;
        }
        write(file)
    })
}

/// Replace the directory entry itself, leaving linked files alone.
pub fn replace(
    path: &Path,
    mode: u32,
    write: impl FnOnce(&mut File) -> io::Result<()>,
) -> io::Result<()> {
    let dir = path
        .parent()
        .filter(|d| !d.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(dir)?;
    let (tmp, mut file) = temp(dir, mode)?;
    let result = write(&mut file)
        .and_then(|_| file.sync_all())
        .and_then(|_| fs::rename(&tmp, path));
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}
