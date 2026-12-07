//! Filesystem layout. XDG-style, overridable for tests and portable installs.
use std::path::PathBuf;

#[derive(Clone, Debug)]
pub struct Paths {
    pub config: PathBuf,
    pub data: PathBuf,
    pub plugins: PathBuf,
    pub state: PathBuf,
    pub types: PathBuf,
    pub store: PathBuf,
    pub socket: PathBuf,
    pub init_lua: PathBuf,
    pub log: PathBuf,
}

fn home() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp"))
}

fn dir(var: &str, xdg: &str, fallback: &str) -> PathBuf {
    if let Some(v) = std::env::var_os(var).filter(|v| !v.is_empty()) {
        return PathBuf::from(v);
    }
    if let Some(v) = std::env::var_os(xdg).filter(|v| !v.is_empty()) {
        return PathBuf::from(v).join("zwei");
    }
    home().join(fallback).join("zwei")
}

impl Paths {
    pub fn discover() -> Paths {
        let config = dir("ZWEI_CONFIG_DIR", "XDG_CONFIG_HOME", ".config");
        let data = dir("ZWEI_DATA_DIR", "XDG_DATA_HOME", ".local/share");
        Paths {
            plugins: data.join("plugins"),
            state: data.join("state"),
            types: data.join("types"),
            store: data.join("store"),
            socket: data.join("zwei.sock"),
            log: data.join("zwei.log"),
            init_lua: config.join("init.lua"),
            config,
            data,
        }
    }

    pub fn ensure(&self) {
        for d in [
            &self.config,
            &self.data,
            &self.plugins,
            &self.state,
            &self.types,
            &self.store,
        ] {
            use std::os::unix::fs::DirBuilderExt;
            let _ = std::fs::DirBuilder::new().recursive(true).mode(0o700).create(d);
        }
    }
}

/// Expand a leading `~` to the home directory.
pub fn expand(p: &str) -> PathBuf {
    if p == "~" {
        home()
    } else if let Some(rest) = p.strip_prefix("~/") {
        home().join(rest)
    } else {
        PathBuf::from(p)
    }
}

pub fn relocate(
    sources: &[String],
    destination: &str,
    moving: bool,
) -> std::io::Result<Vec<String>> {
    use std::{collections::HashSet, fs, io, path::Path};

    if sources.is_empty() {
        return Ok(Vec::new());
    }
    if destination.is_empty() {
        return Err(io::Error::other("Choose a destination first"));
    }
    let dest = expand(destination);
    let is_dir = dest.is_dir();
    if sources.len() > 1 && !is_dir {
        return Err(io::Error::other(
            "Choose an existing destination folder for multiple files",
        ));
    }
    let sensitive = sources.len() > 1 && case_sensitive(&dest);
    let mut targets = HashSet::new();
    let mut plan = Vec::with_capacity(sources.len());
    for source in sources {
        let from = expand(source);
        let invalid = |e| io::Error::other(format!("{}: {e}", from.display()));
        let metadata = if moving {
            fs::symlink_metadata(&from)
        } else {
            fs::metadata(&from)
        }
        .map_err(invalid)?;
        if !moving && !metadata.is_file() {
            return Err(io::Error::other(format!(
                "Choose a file to copy: {}",
                from.display()
            )));
        }
        let name = from
            .file_name()
            .ok_or_else(|| io::Error::other(format!("Invalid source: {}", from.display())))?;
        let to = if is_dir {
            dest.join(name)
        } else {
            dest.clone()
        };
        let spelling = to.to_string_lossy();
        let key = if sensitive {
            spelling.into_owned()
        } else {
            spelling.to_lowercase()
        };
        if !targets.insert(key) {
            return Err(io::Error::other(format!(
                "Multiple inputs would write {}",
                to.display()
            )));
        }
        let parent = to
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        if !parent.is_dir() {
            return Err(io::Error::other(format!(
                "Choose an existing destination folder: {}",
                parent.display()
            )));
        }
        match fs::symlink_metadata(&to) {
            Ok(_) => {
                return Err(io::Error::other(format!(
                    "Destination already exists: {}",
                    to.display()
                )))
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(io::Error::other(format!("{}: {e}", to.display()))),
        }
        if moving && metadata.is_dir() && parent.canonicalize()?.starts_with(from.canonicalize()?) {
            return Err(io::Error::other(format!(
                "Cannot move a folder into itself: {}",
                from.display()
            )));
        }
        plan.push((from, to));
    }
    let mut out = Vec::with_capacity(plan.len());
    for (from, to) in plan {
        transfer(&from, &to, moving)
            .map_err(|e| io::Error::other(format!("{} → {}: {e}", from.display(), to.display())))?;
        out.push(to.to_string_lossy().into_owned());
    }
    Ok(out)
}

fn case_sensitive(path: &std::path::Path) -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::{ffi::CString, os::unix::ffi::OsStrExt};
        CString::new(path.as_os_str().as_bytes()).is_ok_and(
            |path| unsafe { libc::pathconf(path.as_ptr(), libc::_PC_CASE_SENSITIVE) } == 1,
        )
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = path;
        true
    }
}

#[cfg(target_os = "macos")]
fn transfer(from: &std::path::Path, to: &std::path::Path, moving: bool) -> std::io::Result<()> {
    use std::{ffi::CString, io, os::unix::ffi::OsStrExt, ptr};
    if moving {
        return move_exclusive(from, to);
    }
    let from = CString::new(from.as_os_str().as_bytes())?;
    let to = CString::new(to.as_os_str().as_bytes())?;
    let result = unsafe {
        libc::copyfile(
            from.as_ptr(),
            to.as_ptr(),
            ptr::null_mut(),
            libc::COPYFILE_DATA | libc::COPYFILE_METADATA | libc::COPYFILE_EXCL,
        )
    };
    if result == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[cfg(not(target_os = "macos"))]
fn transfer(from: &std::path::Path, to: &std::path::Path, moving: bool) -> std::io::Result<()> {
    use std::{fs, io};
    if moving {
        return move_exclusive(from, to);
    }
    let mut src = fs::File::open(from)?;
    let mut dst = fs::File::create_new(to)?;
    io::copy(&mut src, &mut dst)?;
    dst.set_permissions(src.metadata()?.permissions())
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
pub fn move_exclusive(from: &std::path::Path, to: &std::path::Path) -> std::io::Result<()> {
    use std::{ffi::CString, io, os::unix::ffi::OsStrExt};
    let from = CString::new(from.as_os_str().as_bytes())?;
    let to = CString::new(to.as_os_str().as_bytes())?;
    #[cfg(target_os = "macos")]
    let result = unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL) };
    #[cfg(target_os = "linux")]
    let result = unsafe {
        libc::syscall(
            libc::SYS_renameat2,
            libc::AT_FDCWD,
            from.as_ptr(),
            libc::AT_FDCWD,
            to.as_ptr(),
            libc::RENAME_NOREPLACE,
        )
    };
    if result == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[cfg(not(any(target_os = "macos", target_os = "linux")))]
pub fn move_exclusive(_from: &std::path::Path, _to: &std::path::Path) -> std::io::Result<()> {
    Err(std::io::Error::new(
        std::io::ErrorKind::Unsupported,
        "Moving without replacement is unavailable",
    ))
}
