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

fn merge(login: &str) -> String {
    let user = std::env::var("USER").unwrap_or_default();
    let base = std::env::var("PATH").unwrap_or_else(|_| "/usr/bin:/bin:/usr/sbin:/sbin".into());
    let extra = DIRS.iter().map(|d| {
        let d = d.replace("$USER", &user);
        crate::paths::expand(&d).to_string_lossy().into_owned()
    });
    let mut out: Vec<String> = Vec::new();
    for d in login
        .split(':')
        .chain(base.split(':'))
        .map(str::to_owned)
        .chain(extra)
    {
        if !d.is_empty() && !out.contains(&d) && Path::new(&d).is_dir() {
            out.push(d);
        }
    }
    out.join(":")
}

/// Sets PATH from the cache at startup, before other threads read the environment.
/// With `refresh`, a stale cache is re-read from the login shell in the background.
pub fn init(state: &Path, refresh: bool) {
    let cache = state.join("path");
    let login = std::fs::read_to_string(&cache).unwrap_or_default();
    let path = merge(login.trim());
    // SAFETY: called once from Core::new before any other thread reads the environment.
    unsafe { std::env::set_var("PATH", &path) };
    if let Ok(mut p) = PATH.write() {
        *p = path;
    }
    let fresh = std::fs::metadata(&cache)
        .and_then(|m| m.modified())
        .is_ok_and(|t| t.elapsed().is_ok_and(|a| a < MAX_AGE));
    if refresh && !fresh {
        std::thread::spawn(move || {
            if let Some(login) = login_path() {
                let tmp = cache.with_extension("tmp");
                if std::fs::write(&tmp, &login).is_ok() {
                    let _ = std::fs::rename(&tmp, &cache);
                }
                if let Ok(mut p) = PATH.write() {
                    *p = merge(&login);
                }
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
fn login_path() -> Option<String> {
    use std::os::unix::process::CommandExt;
    let mut child = Command::new(shell())
        .args(["-l", "-i", "-c", "printenv PATH"])
        .env("ZWEI_RESOLVING_ENVIRONMENT", "1")
        .env("TERM", "dumb")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn()
        .ok()?;
    let start = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if start.elapsed() < Duration::from_secs(5) => {
                std::thread::sleep(Duration::from_millis(50))
            }
            _ => {
                // SAFETY: signals the shell's own process group.
                unsafe { libc::kill(-(child.id() as i32), libc::SIGKILL) };
                let _ = child.wait();
                return None;
            }
        }
    }
    let mut out = String::new();
    std::io::Read::read_to_string(child.stdout.as_mut()?, &mut out).ok()?;
    out.lines()
        .rev()
        .map(str::trim)
        .find(|l| l.starts_with('/'))
        .map(str::to_owned)
}

#[cfg(test)]
mod tests {
    #[test]
    fn merge_keeps_order_and_drops_missing() {
        let p = super::merge("/nonexistent:/usr/bin:/bin");
        assert!(p.starts_with("/usr/bin:/bin"));
        assert!(!p.contains("/nonexistent"));
        assert_eq!(p.split(':').filter(|d| *d == "/usr/bin").count(), 1);
    }
}
