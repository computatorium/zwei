//! Control socket: newline-delimited JSON over a Unix socket.
use crate::paths::Paths;
use crate::state::Spawner;
use serde_json::{json, Value as JV};
use std::io::{self, BufRead, BufReader, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{mpsc, Arc};
use std::time::Duration;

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
    let listener = UnixListener::bind(&paths.socket).map_err(ServeError::Io)?;
    std::fs::set_permissions(&paths.socket, std::fs::Permissions::from_mode(0o600))
        .map_err(ServeError::Io)?;
    std::thread::Builder::new()
        .name("zwei-ipc".into())
        .spawn(move || {
            let _lock = lock;
            for stream in listener.incoming().flatten() {
                if !same_user(&stream) { continue; }
                let spawner = spawner.clone();
                std::thread::spawn(move || handle(stream, spawner));
            }
        })
        .map_err(ServeError::Io)?;
    Ok(())
}

#[cfg(target_os = "macos")]
fn same_user(stream: &UnixStream) -> bool {
    let (mut uid, mut gid) = (0, 0);
    unsafe { libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) == 0 && uid == libc::geteuid() }
}

#[cfg(not(target_os = "macos"))]
fn same_user(_stream: &UnixStream) -> bool { true }

fn gone(stream: &UnixStream) -> bool {
    let mut probe = [0u8; 1];
    // SAFETY: recv only peeks into this live socket using a writable one-byte buffer.
    (unsafe {
        libc::recv(
            stream.as_raw_fd(),
            probe.as_mut_ptr().cast(),
            probe.len(),
            libc::MSG_PEEK | libc::MSG_DONTWAIT,
        )
    }) == 0
}

fn handle(stream: UnixStream, spawner: Spawner) {
    let Ok(mut writer) = stream.try_clone() else {
        return;
    };
    let Ok(watch) = stream.try_clone() else {
        return;
    };
    for line in BufReader::new(stream).lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<JV>(&line) {
            Ok(req) => {
                let method = req
                    .get("method")
                    .and_then(|m| m.as_str())
                    .unwrap_or("")
                    .to_string();
                let args = req.get("args").cloned().unwrap_or(JV::Null);
                let (tx, rx) = mpsc::channel();
                let pending = Arc::new(AtomicU64::new(0));
                let slot = pending.clone();
                spawner.post(Box::new(move |core| {
                    core.call_deferred(&method, args, tx, &slot)
                }));
                loop {
                    match rx.recv_timeout(Duration::from_millis(250)) {
                        Ok(v) => break v,
                        Err(mpsc::RecvTimeoutError::Disconnected) => {
                            break json!({ "ok": false, "error": "cancelled" })
                        }
                        Err(mpsc::RecvTimeoutError::Timeout) if gone(&watch) => {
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
        Err(e) if matches!(e.kind(), io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused) => {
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
    use std::io::Read;

    #[test]
    fn checking_for_disconnect_does_not_consume_a_pending_request() {
        let (mut client, mut server) = UnixStream::pair().unwrap();
        assert!(!gone(&server));
        client.write_all(b"next request\n").unwrap();
        assert!(!gone(&server));
        drop(client);
        let mut request = String::new();
        server.read_to_string(&mut request).unwrap();
        assert_eq!(request, "next request\n");
        assert!(gone(&server));
    }
}
