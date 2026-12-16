//! Filesystem layout. XDG-style, overridable for tests and portable installs.
use std::path::PathBuf;

pub(crate) mod edit;
mod migration;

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
    xdg_dir(xdg, fallback)
}

fn xdg_dir(xdg: &str, fallback: &str) -> PathBuf {
    if let Some(v) = std::env::var_os(xdg).filter(|v| !v.is_empty()) {
        return PathBuf::from(v).join("zwei");
    }
    home().join(fallback).join("zwei")
}

impl Paths {
    pub fn discover() -> Paths {
        let config = dir("ZWEI_CONFIG_DIR", "XDG_CONFIG_HOME", ".config");
        let data = dir("ZWEI_DATA_DIR", "XDG_DATA_HOME", ".local/share");
        Self::in_dirs(config, data)
    }

    pub(crate) fn in_dirs(config: PathBuf, data: PathBuf) -> Paths {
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
        home().join(rest.trim_start_matches('/'))
    } else {
        PathBuf::from(p)
    }
}

pub fn relocate(
    sources: &[String],
    destination: &str,
    moving: bool,
) -> std::io::Result<Vec<String>> {
    use std::{collections::HashSet, fs, io};

    if sources.is_empty() {
        return Ok(Vec::new());
    }
    let dest = edit::folder(destination)?;
    let is_dir = dest.is_dir();
    if !is_dir {
        edit::target(destination)?;
    }
    if sources.len() > 1 && !is_dir {
        return Err(io::Error::other(
            "Choose an existing destination folder for multiple files",
        ));
    }
    let sensitive = sources.len() > 1 && case_sensitive(&dest);
    let mut targets = HashSet::new();
    let mut inputs = HashSet::new();
    let mut directories = HashSet::new();
    let mut plan = Vec::with_capacity(sources.len());
    for source in sources {
        let from = if moving {
            edit::item(source)?
        } else {
            edit::target(source)?
        };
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
        let parent = parent_dir(&to);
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
        if moving {
            let actual = if metadata.is_dir() {
                let actual = from.canonicalize().map_err(invalid)?;
                if parent.canonicalize()?.starts_with(&actual) {
                    return Err(io::Error::other(format!(
                        "Cannot move a folder into itself: {}",
                        from.display()
                    )));
                }
                directories.insert(actual.clone());
                actual
            } else {
                parent_dir(&from)
                    .canonicalize()
                    .map_err(invalid)?
                    .join(name)
            };
            if !inputs.insert(actual) {
                return Err(io::Error::other(format!(
                    "Duplicate source: {}",
                    from.display()
                )));
            }
        }
        plan.push((from, to));
    }
    for path in &inputs {
        if path
            .ancestors()
            .skip(1)
            .any(|parent| directories.contains(parent))
        {
            return Err(io::Error::other(format!(
                "Choose either a folder or its contents: {}",
                path.display()
            )));
        }
    }
    let mut out = Vec::with_capacity(plan.len());
    let total = plan.len();
    for (from, to) in plan {
        if let Err(e) = transfer(&from, &to, moving) {
            let mut detail = format!("{} → {}: {e}", from.display(), to.display());
            if !out.is_empty() {
                let verb = if moving { "Moved" } else { "Copied" };
                detail = format!(
                    "{verb} {} of {total} items before this error. {detail}",
                    out.len()
                );
            }
            return Err(io::Error::new(e.kind(), detail));
        }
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

fn parent_dir(path: &std::path::Path) -> &std::path::Path {
    path.parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(std::path::Path::new("."))
}

#[cfg(unix)]
pub(crate) fn staging(parent: &std::path::Path) -> std::io::Result<PathBuf> {
    use std::{
        fs::DirBuilder,
        io,
        os::unix::fs::DirBuilderExt,
        sync::atomic::{AtomicU64, Ordering},
    };
    static NEXT: AtomicU64 = AtomicU64::new(0);
    loop {
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        let path = parent.join(format!(".zwei-move-{}-{id}", std::process::id()));
        match DirBuilder::new().mode(0o700).create(&path) {
            Ok(()) => return Ok(path),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    }
}

#[cfg(unix)]
fn fingerprint(path: &std::path::Path) -> std::io::Result<u64> {
    use std::{
        collections::hash_map::DefaultHasher,
        fs,
        hash::{Hash, Hasher},
        io,
        os::unix::fs::MetadataExt,
        path::Path,
    };
    fn visit(path: &Path, hash: &mut DefaultHasher) -> io::Result<()> {
        let m = fs::symlink_metadata(path)?;
        (
            path.file_name(),
            m.dev(),
            m.ino(),
            m.mode(),
            m.nlink(),
            m.size(),
            m.mtime(),
            m.mtime_nsec(),
            m.ctime(),
            m.ctime_nsec(),
        )
            .hash(hash);
        if m.is_dir() {
            let mut entries = fs::read_dir(path)?
                .map(|entry| entry.map(|entry| entry.file_name()))
                .collect::<io::Result<Vec<_>>>()?;
            entries.sort_unstable();
            entries.len().hash(hash);
            for entry in entries {
                visit(&path.join(entry), hash)?;
            }
        }
        Ok(())
    }
    let mut hash = DefaultHasher::new();
    visit(path, &mut hash)?;
    Ok(hash.finish())
}

#[cfg(unix)]
fn move_across(
    from: &std::path::Path,
    to: &std::path::Path,
    place: Place,
    exclusive: bool,
) -> std::io::Result<()> {
    use std::{fs, io};
    let name = from
        .file_name()
        .ok_or_else(|| io::Error::other("Invalid source"))?;
    if exclusive {
        match fs::symlink_metadata(to) {
            Ok(_) => return Err(io::Error::from(io::ErrorKind::AlreadyExists)),
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
    }
    let parent = parent_dir(to);
    if fs::symlink_metadata(from)?.is_dir()
        && parent.canonicalize()?.starts_with(from.canonicalize()?)
    {
        return Err(io::Error::other("Cannot move a folder into itself"));
    }
    let source_dir = staging(parent_dir(from))?;
    let source = source_dir.join(name);
    if let Err(e) = rename_excl(from, &source) {
        let _ = fs::remove_dir(&source_dir);
        return Err(e);
    }
    let restore = |error| match rename_excl(&source, from) {
        Ok(()) => {
            let _ = fs::remove_dir(&source_dir);
            error
        }
        Err(restore_error) => io::Error::other(format!(
            "{error}. Source retained at {} because restoring it failed ({restore_error})",
            source.display()
        )),
    };
    let target_dir = staging(parent).map_err(restore)?;
    let target = target_dir.join(name);
    let mut published = false;
    let result = (|| {
        let before = fingerprint(&source)?;
        copy_all(&source, &target)?;
        if fingerprint(&source)? != before {
            return Err(io::Error::other("Source changed while copying"));
        }
        place(&target, to)?;
        published = true;
        if fingerprint(&source)? != before {
            return Err(io::Error::other("Source changed while copying"));
        }
        Ok(())
    })();
    if !published {
        let _ = remove_any(&target);
    }
    let _ = fs::remove_dir(&target_dir);
    if let Err(e) = result {
        let e = if published {
            io::Error::other(format!("Destination copied, but the source was kept ({e})"))
        } else {
            e
        };
        return Err(restore(e));
    }
    remove_any(&source).map_err(|e| {
        io::Error::other(format!(
            "Destination copied, but source cleanup failed. Check {} ({e})",
            source.display()
        ))
    })?;
    let _ = fs::remove_dir(&source_dir);
    Ok(())
}

#[cfg(not(unix))]
fn move_across(
    _from: &std::path::Path,
    _to: &std::path::Path,
    _place: Place,
    _exclusive: bool,
) -> std::io::Result<()> {
    Err(std::io::Error::from_raw_os_error(libc::EXDEV))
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

#[cfg(all(unix, not(target_os = "macos")))]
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

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;
    use std::{fs, io, path::Path};

    #[test]
    fn extra_home_separators_are_relative() {
        assert_eq!(expand("~//"), home());
        assert_eq!(expand("~///Downloads"), home().join("Downloads"));
        assert_eq!(expand("/Documents"), Path::new("/Documents"));
    }

    #[test]
    fn cross_volume_cleanup_keeps_recreated_source() {
        fn place(copy: &Path, to: &Path) -> io::Result<()> {
            fs::rename(copy, to)?;
            fs::write(to.with_file_name("source"), b"replacement")
        }

        let root = staging(&std::env::temp_dir()).unwrap();
        let from = root.join("source");
        let to = root.join("destination");
        fs::write(&from, b"original").unwrap();
        move_across(&from, &to, place, true).unwrap();
        assert_eq!(fs::read(&from).unwrap(), b"replacement");
        assert_eq!(fs::read(&to).unwrap(), b"original");
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn cross_volume_cleanup_keeps_modified_source() {
        fn place(copy: &Path, to: &Path) -> io::Result<()> {
            fs::rename(copy, to)?;
            let staged_source = fs::read_dir(parent_dir(to))?
                .filter_map(Result::ok)
                .map(|entry| entry.path().join("source"))
                .find(|entry| entry.exists())
                .unwrap();
            fs::write(staged_source, b"updated after publication")
        }

        let root = staging(&std::env::temp_dir()).unwrap();
        let from = root.join("source");
        let to = root.join("destination");
        fs::write(&from, b"original").unwrap();
        let error = move_across(&from, &to, place, true).unwrap_err();
        assert!(error.to_string().contains("source was kept"));
        assert_eq!(fs::read(&from).unwrap(), b"updated after publication");
        assert_eq!(fs::read(&to).unwrap(), b"original");
        fs::remove_dir_all(root).unwrap();
    }
}
