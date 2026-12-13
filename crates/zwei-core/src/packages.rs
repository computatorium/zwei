//! Installed packages: directories under `<data>/plugins`, each an `init.lua`
//! that returns a package spec. Installed from git or linked from a folder.
use crate::paths::Paths;
use serde_json::{json, Map, Value as JV};
use std::fs::{self, File};
use std::os::fd::AsRawFd;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

const GIT_DEADLINE: Duration = Duration::from_secs(300);

fn lock_path(p: &Paths) -> PathBuf {
    p.data.join("packages.lock.json")
}

/// The lock file. A damaged one is copied aside and refused, never rewritten.
fn read_lock(p: &Paths) -> Result<Map<String, JV>, String> {
    let path = lock_path(p);
    let bytes = match fs::read(&path) {
        Ok(b) => b,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Map::new()),
        Err(e) => return Err(format!("{}: {e}", path.display())),
    };
    match serde_json::from_slice::<JV>(&bytes) {
        Ok(JV::Object(m)) => Ok(m),
        _ => {
            let bad = path.with_extension("json.bad");
            let _ = fs::copy(&path, &bad);
            Err(format!(
                "{} is damaged (copy saved as {}). Fix or delete it, then try again.",
                path.display(),
                bad.display()
            ))
        }
    }
}

fn write_lock(p: &Paths, lock: &Map<String, JV>) -> Result<(), String> {
    let path = lock_path(p);
    let text = serde_json::to_string_pretty(lock).map_err(|e| e.to_string())? + "\n";
    crate::writer::atomic(&path, text.as_bytes()).map_err(|e| format!("{}: {e}", path.display()))
}

fn lock_packages(p: &Paths) -> Result<File, String> {
    lock_dir(p, true)
}

/// `wait: false` fails at once instead of blocking behind an install.
fn lock_dir(p: &Paths, wait: bool) -> Result<File, String> {
    fs::create_dir_all(&p.plugins).map_err(|e| format!("{}: {e}", p.plugins.display()))?;
    let dir = File::open(&p.plugins).map_err(|e| format!("{}: {e}", p.plugins.display()))?;
    let op = if wait {
        libc::LOCK_EX
    } else {
        libc::LOCK_EX | libc::LOCK_NB
    };
    // SAFETY: dir owns the descriptor and holds the lock until it drops.
    if unsafe { libc::flock(dir.as_raw_fd(), op) } != 0 {
        let e = std::io::Error::last_os_error();
        if e.kind() == std::io::ErrorKind::WouldBlock {
            return Err("Packages are being installed or updated. Try again in a moment.".into());
        }
        return Err(format!("Cannot lock {}: {}", p.plugins.display(), e));
    }
    Ok(dir)
}

fn installable(name: &str) -> Result<(), String> {
    valid(name)?;
    if matches!(
        name,
        "user" | "flowmenu" | "clipmenu" | "nowplaying" | "chrome"
    ) || crate::runtime::builtin_packages()
        .iter()
        .any(|n| n.eq_ignore_ascii_case(name))
    {
        return Err(format!("`{name}` is a reserved package name"));
    }
    Ok(())
}

fn git(dir: Option<&Path>, args: &[&str]) -> Result<String, String> {
    let install = "Install Git to use packages from a Git repository. On macOS, run `xcode-select --install` in Terminal.";
    let mut c = Command::new("git");
    // Its own group, so a timeout also stops the helpers that hold its pipes.
    std::os::unix::process::CommandExt::process_group(&mut c, 0);
    if let Some(d) = dir {
        c.arg("-C").arg(d);
    }
    if std::env::var_os("GIT_SSH_COMMAND").is_none() {
        c.env(
            "GIT_SSH_COMMAND",
            "ssh -o BatchMode=yes -o ConnectTimeout=15",
        );
    }
    let child = c
        .args([
            "-c",
            "http.lowSpeedLimit=1000",
            "-c",
            "http.lowSpeedTime=30",
        ])
        .args(args)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_ALLOW_PROTOCOL", "https:ssh:git:file")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| {
            if e.kind() == std::io::ErrorKind::NotFound {
                install.into()
            } else {
                format!("could not run git: {e}")
            }
        })?;
    let pid = child.id() as libc::pid_t;
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let _ = tx.send(child.wait_with_output());
    });
    let out = match rx.recv_timeout(GIT_DEADLINE) {
        Ok(out) => out.map_err(|e| format!("could not run git: {e}"))?,
        Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
            // SAFETY: signals the group of the git child we spawned; the waiting thread still reaps it.
            unsafe { libc::kill(-pid, libc::SIGKILL) };
            return Err("git took longer than 5 minutes and was stopped".into());
        }
        Err(_) => return Err("could not run git".into()),
    };
    if out.status.success() {
        return Ok(String::from_utf8_lossy(&out.stdout).trim().to_string());
    }
    let stderr = String::from_utf8_lossy(&out.stderr);
    if stderr.contains("xcode-select:") && stderr.contains("No developer tools were found") {
        return Err(install.into());
    }
    Err(stderr.trim().into())
}

pub fn name_of(source: &str) -> String {
    let base = source
        .trim_end_matches('/')
        .rsplit(['/', ':'])
        .next()
        .unwrap_or(source);
    let base = base.strip_suffix(".git").unwrap_or(base);
    let base = base.strip_prefix("zwei-").unwrap_or(base);
    let base = base
        .strip_suffix(".zwei")
        .or_else(|| base.strip_suffix("-zwei"))
        .unwrap_or(base);
    base.chars()
        .map(|c| {
            if c.is_alphanumeric() || c == '_' {
                c.to_ascii_lowercase()
            } else {
                '_'
            }
        })
        .collect()
}

/// The clone URL for `user/repo` or a git URL with an allowed scheme.
fn remote(source: &str) -> Result<String, String> {
    if let Some((scheme, _)) = source.split_once("://") {
        return match scheme.to_ascii_lowercase().as_str() {
            "https" | "ssh" | "git" | "file" => Ok(source.to_string()),
            _ => Err(format!(
                "`{scheme}://` is not allowed. Use an https, ssh, git or file URL."
            )),
        };
    }
    if source.starts_with("git@") {
        return Ok(source.to_string());
    }
    if source.split('/').count() == 2 && !source.starts_with('-') {
        return Ok(format!("https://github.com/{source}.git"));
    }
    Err(format!(
        "`{source}` is not user/repo, a git URL, or a folder"
    ))
}

fn valid(name: &str) -> Result<(), String> {
    if name.is_empty() || name.starts_with('.') || name.contains(['/', '\\']) {
        return Err(format!("`{name}` is not a package name"));
    }
    Ok(())
}

const METADATA: &[&str] = &[
    "name",
    "title",
    "icon",
    "summary",
    "group",
    "version",
    "author",
    "homepage",
    "load_reason",
];

fn metadata_path(p: &Paths, name: &str) -> PathBuf {
    p.state.join("packages").join(format!("{name}.json"))
}

fn metadata(spec: &Map<String, JV>) -> Map<String, JV> {
    METADATA
        .iter()
        .filter_map(|&k| {
            let v = spec.get(k)?.as_str()?;
            Some((k.to_string(), json!(v)))
        })
        .collect()
}

pub fn disabled_info(p: &Paths, name: &str) -> Option<JV> {
    valid(name).ok()?;
    let spec: Option<Map<String, JV>> = fs::read(metadata_path(p, name))
        .ok()
        .and_then(|data| serde_json::from_slice(&data).ok());
    let spec = spec.or_else(|| {
        let src = fs::read_to_string(p.plugins.join(name).join("init.lua")).ok()?;
        crate::flow::returned_literals(&src)
    })?;
    Some(JV::Object(metadata(&spec)))
}

pub fn remember_disabled(p: &Paths, name: &str, spec: &JV) -> Result<(), String> {
    valid(name)?;
    let Some(spec) = spec.as_object() else {
        return Ok(());
    };
    let path = metadata_path(p, name);
    let data = serde_json::to_vec(&metadata(spec)).map_err(|e| e.to_string())?;
    crate::writer::atomic(&path, &data).map_err(|e| format!("{}: {e}", path.display()))
}

pub fn list(p: &Paths) -> JV {
    let lock = read_lock(p).unwrap_or_default();
    let mut dirs: Vec<PathBuf> = fs::read_dir(&p.plugins)
        .map(|rd| rd.flatten().map(|e| e.path()).collect())
        .unwrap_or_default();
    dirs.sort();
    let out: Vec<JV> = dirs
        .iter()
        .filter_map(|d| {
            let name = d.file_name()?.to_string_lossy().into_owned();
            if name.starts_with('.') {
                return None;
            }
            let info = lock.get(&name);
            let meta = fs::symlink_metadata(d).ok()?;
            let linked = meta.file_type().is_symlink();
            if !d.join("init.lua").is_file() && !((linked || meta.is_dir()) && info.is_some()) {
                return None;
            }
            Some(json!({
                "name": name, "path": d.to_string_lossy(),
                "source": info.and_then(|i| i.get("source")), "rev": info.and_then(|i| i.get("rev")),
                "linked": linked,
            }))
        })
        .collect();
    JV::Array(out)
}

pub fn is_installed(p: &Paths, name: &str) -> Result<bool, String> {
    valid(name)?;
    Ok(fs::symlink_metadata(p.plugins.join(name)).is_ok())
}

pub fn installed_alias<'a>(catalog: &'a JV, name: &str) -> Option<&'a str> {
    catalog.as_array()?.iter().find(|p| p["name"] == name)?["install_name"].as_str()
}

pub fn install(p: &Paths, source: &str) -> Result<JV, String> {
    let source = source.trim();
    if source.is_empty() {
        return Err("give a source: user/repo, a git URL, or a folder".into());
    }
    p.ensure();
    let local = crate::paths::expand(source);
    let is_local = source.starts_with(['/', '.', '~']);
    let abs = if is_local {
        local
            .canonicalize()
            .map_err(|e| format!("{}: {e}", local.display()))?
    } else {
        PathBuf::new()
    };
    let name = name_of(if is_local {
        abs.to_str().unwrap_or(source)
    } else {
        source
    });
    installable(&name)?;
    let _guard = lock_packages(p)?;
    let mut lock = read_lock(p)?;
    let dest = p.plugins.join(&name);
    if fs::symlink_metadata(&dest).is_ok() {
        return Err(format!("`{name}` is already installed"));
    }
    let mut entry = Map::new();
    if is_local {
        if !abs.join("init.lua").is_file() {
            return Err(format!("{} has no init.lua", abs.display()));
        }
        std::os::unix::fs::symlink(&abs, &dest).map_err(|e| e.to_string())?;
        entry.insert("source".into(), json!(abs.to_string_lossy()));
    } else {
        let url = remote(source)?;
        git(
            None,
            &[
                "clone",
                "--depth",
                "1",
                "--quiet",
                "--",
                &url,
                &dest.to_string_lossy(),
            ],
        )
        .map_err(|e| {
            // A clone cut short leaves a partial folder that would block the retry.
            let _ = fs::remove_dir_all(&dest);
            format!("git clone failed: {e}")
        })?;
        if !dest.join("init.lua").is_file() {
            discard(&dest, false)?;
            return Err(format!("{url} has no init.lua at its root"));
        }
        entry.insert("source".into(), json!(url));
        entry.insert(
            "rev".into(),
            json!(git(Some(&dest), &["rev-parse", "--short", "HEAD"]).unwrap_or_default()),
        );
    }
    lock.insert(name.clone(), JV::Object(entry.clone()));
    if let Err(e) = write_lock(p, &lock) {
        discard(&dest, is_local)?;
        return Err(e);
    }
    Ok(json!({ "name": name, "path": dest.to_string_lossy(), "source": entry.get("source") }))
}

fn discard(path: &Path, linked: bool) -> Result<(), String> {
    if linked {
        fs::remove_file(path)
    } else {
        fs::remove_dir_all(path)
    }
    .map_err(|e| format!("{}: {e}", path.display()))
}

pub fn remove(p: &Paths, name: &str) -> Result<JV, String> {
    valid(name)?;
    let _guard = lock_packages(p)?;
    let dest = p.plugins.join(name);
    let meta = fs::symlink_metadata(&dest).map_err(|_| format!("`{name}` is not installed"))?;
    let linked = meta.file_type().is_symlink();
    if !linked && !meta.is_dir() {
        return Err(format!("`{name}` is not an installed package"));
    }
    let mut lock = read_lock(p)?;
    if let Some(entry) = lock.remove(name) {
        write_lock(p, &lock)?;
        if let Err(e) = discard(&dest, linked) {
            lock.insert(name.into(), entry);
            write_lock(p, &lock)?;
            return Err(e);
        }
    } else {
        discard(&dest, linked)?;
    }
    Ok(json!({ "name": name }))
}

pub fn update(p: &Paths, only: Option<&str>) -> Result<JV, String> {
    let _guard = lock_packages(p)?;
    let mut lock = read_lock(p)?;
    let names: Vec<String> = match only {
        Some(n) => {
            valid(n)?;
            vec![n.to_string()]
        }
        None => lock.keys().cloned().collect(),
    };
    let mut out = Vec::new();
    let mut lock_changed = false;
    for name in names {
        if valid(&name).is_err() {
            continue;
        }
        let dir = p.plugins.join(&name);
        let installed = fs::symlink_metadata(&dir).ok();
        if only.is_some() && installed.is_none() {
            return Err(format!("`{name}` is not installed"));
        }
        if !installed.is_some_and(|m| m.is_dir() && !m.file_type().is_symlink())
            || !dir.join(".git").exists()
        {
            if only.is_some() {
                return Err(format!("`{name}` was not installed from git"));
            }
            continue;
        }
        let rev = |d: &Path| git(Some(d), &["rev-parse", "--short", "HEAD"]).unwrap_or_default();
        let before = rev(&dir);
        match git(Some(&dir), &["pull", "--ff-only", "--quiet"]) {
            Ok(_) => {
                let after = rev(&dir);
                if let Some(JV::Object(e)) = lock.get_mut(&name) {
                    lock_changed |= e.get("rev").and_then(JV::as_str) != Some(after.as_str());
                    e.insert("rev".into(), json!(after));
                }
                out.push(json!({ "name": name, "from": before, "to": after, "changed": before != after }));
            }
            Err(e) => out.push(json!({ "name": name, "error": e })),
        }
    }
    if lock_changed {
        write_lock(p, &lock)?;
    }
    Ok(JV::Array(out))
}

pub fn scaffold(p: &Paths, name: &str) -> Result<JV, String> {
    let name = name_of(name);
    installable(&name)?;
    p.ensure();
    // The app calls this on its main thread, so it never waits behind an install.
    let _guard = lock_dir(p, false)?;
    let dir = p.plugins.join(&name);
    fs::create_dir(&dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let template = crate::runtime::file("zwei/scaffold.lua").unwrap_or_default();
    let title = crate::options::title_case(&name);
    let init = template.replace("{name}", &name).replace("{title}", &title);
    let path = dir.join("init.lua");
    if let Err(e) = fs::write(&path, init) {
        discard(&dir, false)?;
        return Err(format!("{}: {e}", path.display()));
    }
    crate::runtime::write_luarc(p, &dir);
    Ok(json!({ "name": name, "path": dir.to_string_lossy() }))
}

#[cfg(test)]
mod tests {
    #[test]
    fn remotes_allow_only_plain_git_transports() {
        assert_eq!(
            super::remote("me/pkg").unwrap(),
            "https://github.com/me/pkg.git"
        );
        for ok in [
            "https://x.org/a.git",
            "SSH://git@x.org/a",
            "git@x.org:a.git",
            "file:///tmp/a",
        ] {
            assert_eq!(super::remote(ok).unwrap(), ok);
        }
        for bad in [
            "ext::sh -c touch% /tmp/pwned",
            "ext://x",
            "fd::3",
            "http://x.org/a",
            "-u/x",
            "a/b/c",
        ] {
            assert!(super::remote(bad).is_err(), "{bad}");
        }
    }
}
