//! One background thread for file writes that must land in order; call `sync` before exiting.
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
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
                    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(job));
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
    let real = fs::canonicalize(path).ok().filter(|_| path.is_symlink());
    let path = real.as_deref().unwrap_or(path);
    let dir = path
        .parent()
        .filter(|d| !d.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(dir)?;
    let (tmp, mut file) = temp(dir, mode)?;
    let result = fs::metadata(path)
        .map_or(Ok(()), |m| file.set_permissions(m.permissions()))
        .and_then(|_| file.write_all(data))
        .and_then(|_| file.sync_all())
        .and_then(|_| fs::rename(&tmp, path));
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn atomic_keeps_links_and_permissions() {
        let out = std::process::Command::new("/usr/bin/mktemp")
            .arg("-d")
            .output()
            .unwrap();
        let dir = std::path::PathBuf::from(String::from_utf8(out.stdout).unwrap().trim());
        let (file, link) = (dir.join("real.json"), dir.join("link.json"));
        std::fs::write(&file, "old").unwrap();
        std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o600)).unwrap();
        std::os::unix::fs::symlink(&file, &link).unwrap();
        super::atomic(&link, b"new").unwrap();
        assert!(link.is_symlink());
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "new");
        assert_eq!(
            std::fs::metadata(&file).unwrap().permissions().mode() & 0o777,
            0o600
        );
        std::fs::remove_dir_all(dir).unwrap();
    }
}
