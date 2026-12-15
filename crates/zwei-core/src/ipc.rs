//! Control socket: newline-delimited JSON over a Unix socket.
use crate::paths::Paths;
use crate::state::Spawner;
use serde_json::{json, Value as JV};
use std::io::{self, BufRead, BufReader, BufWriter, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc};
use std::time::{Duration, Instant};

const MAX_REQUEST: u64 = 16 << 20;
const MAX_CLIENTS: usize = 64;

pub enum ServeError {
    Running,
    Io(std::io::Error),
}

fn flock(file: &std::fs::File, op: libc::c_int) -> io::Result<()> {
    // SAFETY: file owns the descriptor for the duration of the call.
    if unsafe { libc::flock(file.as_raw_fd(), op) } == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

/// The single-instance lock; take it before anything touches shared files.
pub fn lock(paths: &Paths) -> Result<std::fs::File, ServeError> {
    paths.ensure();
    let lock = std::fs::OpenOptions::new()
        .create(true)
        .mode(0o600)
        .truncate(false)
        .write(true)
        .open(paths.data.join("zwei.lock"))
        .map_err(ServeError::Io)?;
    if let Err(error) = flock(&lock, libc::LOCK_EX | libc::LOCK_NB) {
        return Err(if error.kind() == io::ErrorKind::WouldBlock {
            ServeError::Running
        } else {
            ServeError::Io(error)
        });
    }
    Ok(lock)
}

/// Listen on the socket, keeping `lock` open for the life of the process.
/// Connecting needs write access, which the default umask never grants others;
/// the 0700 data dir and the peer check keep other users out as well.
pub fn serve(paths: &Paths, lock: std::fs::File, spawner: Spawner) -> io::Result<()> {
    let _ = std::fs::remove_file(&paths.socket);
    let listener = UnixListener::bind(&paths.socket)?;
    std::fs::set_permissions(&paths.socket, std::fs::Permissions::from_mode(0o600))?;
    std::thread::Builder::new()
        .name("zwei-ipc".into())
        .spawn(move || {
            let _lock = lock;
            let clients = Arc::new(AtomicUsize::new(0));
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else {
                    std::thread::sleep(Duration::from_millis(100));
                    continue;
                };
                if !same_user(&stream) {
                    continue;
                }
                if clients.fetch_add(1, Ordering::AcqRel) >= MAX_CLIENTS {
                    clients.fetch_sub(1, Ordering::AcqRel);
                    let _ = writeln!(
                        stream,
                        "{}",
                        json!({ "ok": false, "error": "Zwei is busy. Try again." })
                    );
                    continue;
                }
                let (spawner, done) = (spawner.clone(), clients.clone());
                let spawned = std::thread::Builder::new()
                    .name("zwei-ipc-client".into())
                    .spawn(move || {
                        let _slot = Slot(done);
                        handle(stream, spawner);
                    });
                if spawned.is_err() {
                    clients.fetch_sub(1, Ordering::AcqRel);
                }
            }
        })?;
    Ok(())
}

struct Slot(Arc<AtomicUsize>);

impl Drop for Slot {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

#[cfg(target_os = "macos")]
fn same_user(stream: &UnixStream) -> bool {
    let (mut uid, mut gid) = (0, 0);
    // SAFETY: getpeereid writes two ids for a live socket.
    unsafe {
        libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) == 0 && uid == libc::geteuid()
    }
}

#[cfg(not(target_os = "macos"))]
fn same_user(_stream: &UnixStream) -> bool {
    true
}

/// Whether the client closed its end. A client that only shut down writing still wants its reply.
fn gone(stream: &UnixStream) -> bool {
    let fd = stream.as_raw_fd();
    #[cfg(target_vendor = "apple")]
    // SAFETY: sets an int option on this live socket, so the probe below can't raise SIGPIPE.
    unsafe {
        let on: libc::c_int = 1;
        libc::setsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_NOSIGPIPE,
            (&on as *const libc::c_int).cast(),
            4,
        );
    }
    #[cfg(target_vendor = "apple")]
    let flags = libc::MSG_DONTWAIT;
    #[cfg(not(target_vendor = "apple"))]
    let flags = libc::MSG_DONTWAIT | libc::MSG_NOSIGNAL;
    // SAFETY: an empty send on this live socket only reports whether the peer can still receive.
    let sent = unsafe { libc::send(fd, [0u8; 0].as_ptr().cast(), 0, flags) };
    sent < 0
        && matches!(
            std::io::Error::last_os_error().raw_os_error(),
            Some(libc::EPIPE | libc::ECONNRESET | libc::ENOTCONN)
        )
}

fn frame(stream: &UnixStream, value: &impl serde::Serialize) -> io::Result<()> {
    let mut out = BufWriter::new(stream);
    serde_json::to_writer(&mut out, value)?;
    out.write_all(b"\n")?;
    out.flush()
}

fn handle(stream: UnixStream, spawner: Spawner) {
    let Ok(mut writer) = stream.try_clone() else {
        return;
    };
    let Ok(watch) = stream.try_clone() else {
        return;
    };
    // An idle client gives its slot back.
    let _ = stream.set_read_timeout(Some(Duration::from_secs(300)));
    // A client that stops reading must not hold its slot forever.
    let _ = writer.set_write_timeout(Some(Duration::from_secs(30)));
    let mut reader = BufReader::new(stream);
    loop {
        let mut buf = Vec::new();
        match reader
            .by_ref()
            .take(MAX_REQUEST + 1)
            .read_until(b'\n', &mut buf)
        {
            Ok(0) | Err(_) => break,
            Ok(_) => {}
        }
        if buf.len() as u64 > MAX_REQUEST {
            let _ = writeln!(
                writer,
                "{}",
                json!({ "ok": false, "error": "Request too large. Keep it under 16 MB." })
            );
            break;
        }
        let Ok(line) = std::str::from_utf8(&buf) else {
            let _ = writeln!(
                writer,
                "{}",
                json!({ "ok": false, "error": "bad request: not UTF-8" })
            );
            break;
        };
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<JV>(line) {
            Ok(mut req) => {
                let method = match req.get_mut("method").map(JV::take) {
                    Some(JV::String(m)) => m,
                    _ => String::new(),
                };
                let args = req.get_mut("args").map_or(JV::Null, JV::take);
                let (tx, rx) = mpsc::channel();
                let pending = Arc::new(AtomicU64::new(0));
                let left = Arc::new(AtomicBool::new(false));
                let (slot, abandoned) = (pending.clone(), left.clone());
                spawner.post(Box::new(move |core| {
                    if !abandoned.load(Ordering::Acquire) {
                        core.call_deferred(&method, args, tx, &slot)
                    }
                }));
                loop {
                    match rx.recv_timeout(Duration::from_millis(250)) {
                        Ok(v) => break v,
                        Err(mpsc::RecvTimeoutError::Disconnected) => {
                            break json!({ "ok": false, "error": "cancelled" })
                        }
                        Err(mpsc::RecvTimeoutError::Timeout) if gone(&watch) => {
                            left.store(true, Ordering::Release);
                            // Jobs run in order, so the id is stored by the time this runs.
                            spawner.post(Box::new(move |core| {
                                core.cancel_reply(pending.load(Ordering::Acquire))
                            }));
                            return;
                        }
                        Err(mpsc::RecvTimeoutError::Timeout) => {}
                    }
                }
            }
            Err(e) => json!({ "ok": false, "error": format!("bad request: {e}") }),
        };
        if frame(&writer, &reply).is_err() {
            break;
        }
    }
}

pub fn running(paths: &Paths) -> bool {
    UnixStream::connect(&paths.socket).is_ok()
}

fn starting(paths: &Paths) -> io::Result<bool> {
    let lock = match std::fs::File::open(paths.data.join("zwei.lock")) {
        Ok(lock) => lock,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(false),
        Err(e) => return Err(e),
    };
    match flock(&lock, libc::LOCK_SH | libc::LOCK_NB) {
        Ok(()) => flock(&lock, libc::LOCK_UN).map(|_| false),
        Err(e) if e.kind() == io::ErrorKind::WouldBlock => Ok(true),
        Err(e) => Err(e),
    }
}

/// `Ok(None)` when no app is listening. `wait` bounds how long to wait for
/// the answer; interactive requests pass `None`.
pub fn request(
    paths: &Paths,
    method: &str,
    args: JV,
    wait: Option<Duration>,
) -> Result<Option<JV>, String> {
    let start = Instant::now();
    let budget = wait.unwrap_or(Duration::MAX).min(Duration::from_secs(1));
    let stream = loop {
        match UnixStream::connect(&paths.socket) {
            Ok(stream) => break stream,
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
                ) =>
            {
                if !starting(paths).map_err(|e| e.to_string())? {
                    return Ok(None);
                }
                let left = budget.saturating_sub(start.elapsed());
                if left.is_zero() {
                    return Err("Zwei is starting. Try again.".into());
                }
                std::thread::park_timeout(left.min(Duration::from_millis(20)));
            }
            Err(e) => return Err(format!("{}: {e}", paths.socket.display())),
        }
    };
    let remaining = || {
        wait.map(|d| {
            d.saturating_sub(start.elapsed())
                .max(Duration::from_micros(1))
        })
    };
    let _ = stream.set_write_timeout(Some(
        remaining()
            .unwrap_or(Duration::MAX)
            .min(Duration::from_secs(5)),
    ));
    #[derive(serde::Serialize)]
    struct Request<'a> {
        method: &'a str,
        args: JV,
    }
    frame(&stream, &Request { method, args }).map_err(|e| e.to_string())?;
    let _ = stream.set_read_timeout(remaining());
    let mut line = String::new();
    let read = BufReader::new(stream)
        .read_line(&mut line)
        .map_err(|e| match e.kind() {
            io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut => {
                "Zwei did not answer in time".into()
            }
            _ => format!("Could not read Zwei’s reply: {e}"),
        })?;
    if read == 0 {
        return Err("Zwei closed the connection before replying.".into());
    }
    let mut reply: JV = serde_json::from_str(&line).map_err(|e| format!("bad reply: {e}"))?;
    if reply.get("ok").and_then(|v| v.as_bool()) == Some(true) {
        Ok(Some(reply.get_mut("result").map_or(JV::Null, JV::take)))
    } else {
        Err(reply
            .get("error")
            .and_then(|e| e.as_str())
            .unwrap_or("request failed")
            .to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wait_only_for_a_held_lock_and_move_large_replies() -> io::Result<()> {
        let dir = crate::writer::temp_dir(std::path::Path::new("/tmp"))?;
        let paths = Paths {
            socket: dir.join("ipc"),
            data: dir.clone(),
            ..Paths::discover()
        };
        let probe = || request(&paths, "test", JV::Null, Some(Duration::from_millis(10)));
        assert_eq!(probe().unwrap(), None);
        let path = dir.join("zwei.lock");
        assert!(!path.exists());
        let lock = std::fs::File::create(&path)?;
        flock(&lock, libc::LOCK_EX | libc::LOCK_NB)?;
        assert!(probe().unwrap_err().contains("starting"));
        let listener = UnixListener::bind(&paths.socket)?;
        let thread = std::thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut line = String::new();
            BufReader::new(&stream).read_line(&mut line).unwrap();
            let req: JV = serde_json::from_str(&line).unwrap();
            frame(&stream, &json!({"ok":true,"result":req["args"]})).unwrap();
            let (stream, _) = listener.accept().unwrap();
            line.clear();
            BufReader::new(&stream).read_line(&mut line).unwrap();
            stream.shutdown(std::net::Shutdown::Write).unwrap();
        });
        let payload = json!({"value":"雪".repeat(65536)});
        let result = request(
            &paths,
            "test",
            payload.clone(),
            Some(Duration::from_secs(3)),
        )
        .unwrap();
        assert_eq!(result, Some(payload));
        let closed = request(&paths, "test", JV::Null, Some(Duration::from_secs(3)));
        assert!(closed.unwrap_err().contains("before replying"));
        thread.join().unwrap();
        // Concurrent forks can briefly hold duplicates of both descriptors.
        std::fs::remove_file(&paths.socket)?;
        flock(&lock, libc::LOCK_UN)?;
        assert_eq!(probe().unwrap(), None);
        std::fs::remove_dir_all(dir)
    }
}
