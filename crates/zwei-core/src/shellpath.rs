//! PATH for spawned commands: the login shell's, cached in `<state>/path`, plus common tool dirs.
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::RwLock;
use std::time::{Duration, Instant};

static PATH: RwLock<String> = RwLock::new(String::new());

/// Tool dirs that shells usually add, kept when they exist.
const DIRS: &[&str] = &[
    "/opt/homebrew/bin",
    "/opt/homebrew/sbin",
    "/usr/local/bin",
    "/usr/local/sbin",
    "/opt/local/bin",
    "/opt/local/sbin",
    "~/.nix-profile/bin",
    "/etc/profiles/per-user/$USER/bin",
    "/run/current-system/sw/bin",
    "/nix/var/nix/profiles/default/bin",
    "~/.local/share/mise/shims",
    "~/.asdf/shims",
    "~/.local/bin",
    "~/.cargo/bin",
    "~/go/bin",
    "~/.bun/bin",
    "~/Library/pnpm",
    "~/.npm-global/bin",
    "~/.volta/bin",
    "~/.deno/bin",
    "~/.pyenv/shims",
    "~/.rbenv/shims",
    "~/.orbstack/bin",
];
const MAX_AGE: Duration = Duration::from_secs(3600);

pub fn get() -> String {
    let p = PATH.read().map(|p| p.clone()).unwrap_or_default();
    if p.is_empty() {
        std::env::var("PATH").unwrap_or_default()
    } else {
        p
    }
}

fn tools() -> String {
    let user = std::env::var("USER").unwrap_or_default();
    DIRS.iter()
        .map(|d| crate::paths::expand(&d.replace("$USER", &user)))
        .filter(|p| p.is_dir())
        .map(|p| p.to_string_lossy().into_owned())
        .collect::<Vec<_>>()
        .join(":")
}

fn merge(login: &str, base: &str, extras: &str) -> String {
    let mut seen = std::collections::HashSet::new();
    [login, base, extras]
        .into_iter()
        .flat_map(|v| v.split(':'))
        .filter(|d| d.starts_with('/') && !d.contains(['\0', '\n']) && seen.insert(*d))
        .collect::<Vec<_>>()
        .join(":")
}

/// The cache stores login and optional tool directories separately so each
/// process keeps its own inherited PATH between them.
pub fn init(state: &Path, refresh: bool) {
    let cache = state.join("path");
    let cached = std::fs::read_to_string(&cache).unwrap_or_default();
    let mut lines = cached.lines();
    let login = lines.next().unwrap_or_default();
    let extras = lines.next();
    let base = std::env::var("PATH").unwrap_or_else(|_| "/usr/bin:/bin:/usr/sbin:/sbin".into());
    let path = merge(
        login,
        &base,
        &extras.map(String::from).unwrap_or_else(tools),
    );
    // SAFETY: called once from Core::new before any other thread reads the environment.
    unsafe { std::env::set_var("PATH", &path) };
    if let Ok(mut p) = PATH.write() {
        *p = path;
    }
    let fresh = extras.is_some()
        && std::fs::metadata(&cache)
            .and_then(|m| m.modified())
            .is_ok_and(|t| t.elapsed().is_ok_and(|a| a < MAX_AGE));
    if refresh && !fresh {
        std::thread::spawn(move || {
            if let Some(login) = login_path(&base) {
                let extras = tools();
                let login = login
                    .split(':')
                    .filter(|d| d.starts_with('/') && Path::new(d).is_dir())
                    .collect::<Vec<_>>()
                    .join(":");
                let path = merge(&login, &base, &extras);
                if let Ok(mut p) = PATH.write() {
                    *p = path;
                }
                let _ = crate::writer::atomic_mode(
                    &cache,
                    format!("{login}\n{extras}\n").as_bytes(),
                    0o600,
                );
            }
        });
    }
}

fn shell() -> PathBuf {
    std::env::var_os("SHELL")
        .map(PathBuf::from)
        .filter(|s| s.is_absolute())
        .unwrap_or_else(|| "/bin/zsh".into())
}

/// The PATH an interactive login shell ends up with, as VS Code resolves it.
fn login_path(base: &str) -> Option<String> {
    use std::os::fd::OwnedFd;
    use std::os::unix::net::UnixStream;
    use std::os::unix::process::CommandExt;
    let (read, write) = UnixStream::pair().ok()?;
    read.set_read_timeout(Some(Duration::from_millis(40)))
        .ok()?;
    let mut child = Command::new(shell())
        .args(["-l", "-i", "-c", "printenv PATH"])
        .env("ZWEI_RESOLVING_ENVIRONMENT", "1")
        .env("PATH", base)
        .env("TERM", "dumb")
        .stdin(Stdio::null())
        .stdout(OwnedFd::from(write))
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
        .ok()?;
    let output = drain(&mut child, read);
    if output.is_none() && matches!(child.try_wait(), Ok(None)) {
        // SAFETY: signals the shell's own process group before reaping it.
        unsafe { libc::kill(-(child.id() as i32), libc::SIGKILL) };
    }
    let status = child.wait().ok()?;
    if !status.success() {
        return None;
    }
    output?
        .lines()
        .rev()
        .map(str::trim)
        .find(|l| l.starts_with('/'))
        .map(str::to_owned)
}

fn drain(child: &mut std::process::Child, mut read: impl std::io::Read) -> Option<String> {
    use std::io::ErrorKind;
    let start = Instant::now();
    let mut out = Vec::new();
    let mut buf = [0; 8192];
    while start.elapsed() < Duration::from_secs(5) && out.len() < 1 << 20 {
        match read.read(&mut buf) {
            Ok(0) => {
                if child.try_wait().ok()?.is_some() {
                    break;
                }
                std::thread::park_timeout(Duration::from_millis(10));
            }
            Ok(n) => out.extend_from_slice(&buf[..n]),
            Err(e) if matches!(e.kind(), ErrorKind::TimedOut | ErrorKind::WouldBlock) => {
                // A descendant may keep the shell's stdout open indefinitely.
                if child.try_wait().ok()?.is_some() {
                    break;
                }
            }
            Err(e) if e.kind() == ErrorKind::Interrupted => continue,
            Err(_) => return None,
        }
    }
    if start.elapsed() >= Duration::from_secs(5) || out.len() >= 1 << 20 {
        return None;
    }
    String::from_utf8(out).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn drains_large_output_even_when_another_writer_keeps_stdout_open() {
        use std::os::fd::OwnedFd;
        use std::os::unix::net::UnixStream;
        let (read, write) = UnixStream::pair().unwrap();
        let _inherited = write.try_clone().unwrap();
        read.set_read_timeout(Some(Duration::from_millis(40)))
            .unwrap();
        let mut child = Command::new("/bin/sh")
            .args(["-c", "printf '%262144s\\n/bin:/usr/bin\\n' x"])
            .stdout(OwnedFd::from(write))
            .spawn()
            .unwrap();
        let out = drain(&mut child, read).unwrap();
        assert!(child.wait().unwrap().success());
        assert_eq!(out.len(), 262159);
        assert!(out.ends_with("/bin:/usr/bin\n"));
    }
}
