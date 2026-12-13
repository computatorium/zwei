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

/// `$HOME`, or the account's home folder when it is unset or not absolute.
fn home() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(account_home)
        .unwrap_or_else(|| PathBuf::from("/var/empty"))
}

fn account_home() -> Option<PathBuf> {
    use std::os::unix::ffi::OsStrExt;
    // SAFETY: getpwuid returns a pointer into static storage or NULL; it is read at once.
    unsafe {
        let pw = libc::getpwuid(libc::getuid());
        if pw.is_null() || (*pw).pw_dir.is_null() {
            return None;
        }
        let dir = std::ffi::CStr::from_ptr((*pw).pw_dir).to_bytes();
        Some(PathBuf::from(std::ffi::OsStr::from_bytes(dir))).filter(|p| p.is_absolute())
    }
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
            let _ = std::fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(d);
        }
    }
}

/// The first executable named `name` on PATH.
pub fn which(name: &str) -> Option<PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    let runnable = |p: &PathBuf| {
        std::fs::metadata(p).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
    };
    if name.contains('/') {
        return Some(expand(name)).filter(runnable);
    }
    if name.is_empty() {
        return None;
    }
    crate::shellpath::get()
        .split(':')
        .filter(|d| !d.is_empty())
        .map(|d| std::path::Path::new(d).join(name))
        .find(runnable)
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

type Place = fn(&std::path::Path, &std::path::Path) -> std::io::Result<()>;

/// Whether no process `pid` exists any more.
pub fn exited(pid: libc::pid_t) -> bool {
    // SAFETY: signal 0 only checks whether the process exists.
    let gone = unsafe { libc::kill(pid, 0) != 0 };
    gone && std::io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH)
}

/// Rename without replacing; across volumes, copy then delete the source.
pub fn move_exclusive(from: &std::path::Path, to: &std::path::Path) -> std::io::Result<()> {
    moved(from, to, rename_excl, true)
}

/// `fs::rename`, falling back to copy and delete across volumes.
pub fn rename(from: &std::path::Path, to: &std::path::Path) -> std::io::Result<()> {
    moved(from, to, |a, b| std::fs::rename(a, b), false)
}

fn moved(
    from: &std::path::Path,
    to: &std::path::Path,
    place: Place,
    exclusive: bool,
) -> std::io::Result<()> {
    match place(from, to) {
        Err(e) if e.raw_os_error() == Some(libc::EXDEV) => move_across(from, to, place, exclusive),
        r => r,
    }
}

fn remove_any(p: &std::path::Path) -> std::io::Result<()> {
    if std::fs::symlink_metadata(p)?.is_dir() {
        std::fs::remove_dir_all(p)
    } else {
        std::fs::remove_file(p)
    }
}

/// Copy next to `to`, place it, then delete `from`.
/// Fails before copying when `exclusive` and `to` exists, or when the temporary name is taken.
fn move_across(
    from: &std::path::Path,
    to: &std::path::Path,
    place: Place,
    exclusive: bool,
) -> std::io::Result<()> {
    use std::io;
    let name = to
        .file_name()
        .ok_or_else(|| io::Error::other("Invalid destination"))?;
    let mut part = std::ffi::OsString::from(".");
    part.push(name);
    part.push(format!(".{}.part", std::process::id()));
    let tmp = to.with_file_name(part);
    for taken in [exclusive.then_some(to), Some(tmp.as_path())]
        .into_iter()
        .flatten()
    {
        if taken.symlink_metadata().is_ok() {
            return Err(io::Error::from(io::ErrorKind::AlreadyExists));
        }
    }
    if let Err(e) = copy_all(from, &tmp).and_then(|_| place(&tmp, to)) {
        let _ = remove_any(&tmp);
        return Err(e);
    }
    remove_any(from).map_err(|e| {
        io::Error::other(format!(
            "Copied, but could not remove {}: {e}",
            from.display()
        ))
    })
}

#[cfg(target_os = "macos")]
fn copy_all(from: &std::path::Path, to: &std::path::Path) -> std::io::Result<()> {
    use std::{ffi::CString, os::unix::ffi::OsStrExt};
    let a = CString::new(from.as_os_str().as_bytes())?;
    let b = CString::new(to.as_os_str().as_bytes())?;
    let flags = libc::COPYFILE_DATA
        | libc::COPYFILE_METADATA
        | libc::COPYFILE_RECURSIVE
        | libc::COPYFILE_NOFOLLOW
        | libc::COPYFILE_EXCL;
    if unsafe { libc::copyfile(a.as_ptr(), b.as_ptr(), std::ptr::null_mut(), flags) } == 0 {
        Ok(())
    } else {
        Err(std::io::Error::last_os_error())
    }
}

#[cfg(not(target_os = "macos"))]
fn copy_all(_from: &std::path::Path, _to: &std::path::Path) -> std::io::Result<()> {
    Err(std::io::Error::from_raw_os_error(libc::EXDEV))
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
fn rename_excl(from: &std::path::Path, to: &std::path::Path) -> std::io::Result<()> {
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
fn rename_excl(_from: &std::path::Path, _to: &std::path::Path) -> std::io::Result<()> {
    Err(std::io::Error::new(
        std::io::ErrorKind::Unsupported,
        "Moving without replacement is unavailable",
    ))
}

#[cfg(test)]
mod tests {
    #[test]
    fn which_takes_paths_to_executables() {
        assert_eq!(super::which("/bin/sh"), Some("/bin/sh".into()));
        assert_eq!(super::which("/etc/hosts"), None);
        assert_eq!(super::which("/no/such/tool"), None);
        assert_eq!(super::which(""), None);
    }

    #[test]
    fn move_across_copies_trees_and_removes_the_source() {
        let root = std::env::temp_dir().join(format!("zwei-move-test-{}", std::process::id()));
        let src = root.join("a");
        std::fs::create_dir_all(src.join("sub")).unwrap();
        std::fs::write(src.join("sub/f.txt"), "hi").unwrap();
        std::os::unix::fs::symlink("sub/f.txt", src.join("link")).unwrap();
        let dst = root.join("b");
        super::move_across(&src, &dst, super::rename_excl, true).unwrap();
        assert!(!src.exists());
        assert_eq!(
            std::fs::read_to_string(dst.join("sub/f.txt")).unwrap(),
            "hi"
        );
        assert!(std::fs::symlink_metadata(dst.join("link"))
            .unwrap()
            .file_type()
            .is_symlink());
        std::fs::create_dir_all(&src).unwrap();
        let e = super::move_across(&src, &dst, super::rename_excl, true).unwrap_err();
        assert_eq!(e.kind(), std::io::ErrorKind::AlreadyExists);
        assert!(src.exists());
        assert_eq!(std::fs::read_dir(&root).unwrap().count(), 2);
        let theirs = root.join(format!(".c.{}.part", std::process::id()));
        std::fs::write(&theirs, "not ours").unwrap();
        assert!(super::move_across(&src, &root.join("c"), super::rename_excl, false).is_err());
        assert_eq!(std::fs::read_to_string(&theirs).unwrap(), "not ours");
        assert!(src.exists());
        std::fs::remove_dir_all(root).unwrap();
    }
}
