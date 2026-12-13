//! Control socket: newline-delimited JSON over a Unix socket.
use crate::paths::Paths;
use crate::state::Spawner;
use serde_json::{json, Value as JV};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc};
use std::time::Duration;

const MAX_REQUEST: u64 = 16 << 20;
const MAX_CLIENTS: usize = 64;

pub enum ServeError {
    Running,
    Io(std::io::Error),
}

/// Take the single-instance lock, then listen. The lock file stays open for
/// the life of the process.
pub fn serve(paths: &Paths, spawner: Spawner) -> Result<(), ServeError> {
    let lock = std::fs::OpenOptions::new()
        .create(true)
        .mode(0o600)
        .truncate(false)
        .write(true)
        .open(paths.data.join("zwei.lock"))
        .map_err(ServeError::Io)?;
    // SAFETY: flock on a descriptor we own.
    if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        let error = io::Error::last_os_error();
        return Err(if error.kind() == io::ErrorKind::WouldBlock {
            ServeError::Running
        } else {
            ServeError::Io(error)
        });
    }
    let _ = std::fs::remove_file(&paths.socket);
    // The socket is born 0600: no moment where another user could connect.
    // SAFETY: umask only changes this process's file creation mask; restored right after.
    let old = unsafe { libc::umask(0o177) };
    let bound = UnixListener::bind(&paths.socket);
    unsafe { libc::umask(old) };
    let listener = bound.map_err(ServeError::Io)?;
    std::fs::set_permissions(&paths.socket, std::fs::Permissions::from_mode(0o600))
        .map_err(ServeError::Io)?;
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
        })
        .map_err(ServeError::Io)?;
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

fn handle(stream: UnixStream, spawner: Spawner) {
    let Ok(mut writer) = stream.try_clone() else {
        return;
    };
    let Ok(watch) = stream.try_clone() else {
        return;
    };
    // An idle client gives its slot back.
    let _ = stream.set_read_timeout(Some(Duration::from_secs(300)));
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
            Ok(req) => {
                let method = req
                    .get("method")
                    .and_then(|m| m.as_str())
                    .unwrap_or("")
                    .to_string();
                let args = req.get("args").cloned().unwrap_or(JV::Null);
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
                            let id = pending.load(Ordering::Relaxed);
                            spawner.post(Box::new(move |core| core.cancel_reply(id)));
                            return;
                        }
                        Err(mpsc::RecvTimeoutError::Timeout) => {}
                    }
                }
            }
            Err(e) => json!({ "ok": false, "error": format!("bad request: {e}") }),
        };
        if writeln!(writer, "{reply}").is_err() {
            break;
        }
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
    let mut stream = match UnixStream::connect(&paths.socket) {
        Ok(stream) => stream,
        Err(e)
            if matches!(
                e.kind(),
                io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
            ) =>
        {
            return Ok(None);
        }
        Err(e) => return Err(format!("{}: {e}", paths.socket.display())),
    };
    let _ = stream.set_read_timeout(wait);
    let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
    writeln!(stream, "{}", json!({ "method": method, "args": args })).map_err(|e| e.to_string())?;
    let mut line = String::new();
    BufReader::new(stream)
        .read_line(&mut line)
        .map_err(|_| "Zwei did not answer in time".to_string())?;
    let reply: JV = serde_json::from_str(&line).map_err(|e| format!("bad reply: {e}"))?;
    if reply.get("ok").and_then(|v| v.as_bool()) == Some(true) {
        Ok(Some(reply.get("result").cloned().unwrap_or(JV::Null)))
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
    fn checking_for_disconnect_does_not_consume_a_pending_request() {
        let (mut client, mut server) = UnixStream::pair().unwrap();
        assert!(!gone(&server));
        client.write_all(b"next request\n").unwrap();
        assert!(!gone(&server));
        client.shutdown(std::net::Shutdown::Write).unwrap();
        assert!(
            !gone(&server),
            "a half-closed client still waits for its reply"
        );
        writeln!(server, "reply").unwrap();
        let mut reply = [0u8; 6];
        client.read_exact(&mut reply).unwrap();
        assert_eq!(&reply, b"reply\n");
        drop(client);
        let mut request = String::new();
        server.read_to_string(&mut request).unwrap();
        assert_eq!(request, "next request\n");
        assert!(gone(&server));
    }

    #[test]
    fn oversized_requests_are_refused() {
        let (mut client, server) = UnixStream::pair().unwrap();
        let (tx, _rx) = mpsc::channel();
        let spawner = Spawner { tx, host: None };
        let t = std::thread::spawn(move || handle(server, spawner));
        let chunk = vec![b'x'; 1 << 20];
        for _ in 0..=MAX_REQUEST >> 20 {
            if client.write_all(&chunk).is_err() {
                break;
            }
        }
        let mut reply = String::new();
        BufReader::new(&client).read_line(&mut reply).unwrap();
        assert!(reply.contains("too large"), "{reply}");
        t.join().unwrap();
    }
}
