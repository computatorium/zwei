//! Paths supplied to Lua file operations.
use super::{expand, home, parent_dir, Paths};
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::{fs, io};

const HOME_FOLDERS: &[&str] = &[
    "Desktop",
    "Documents",
    "Downloads",
    "Library",
    "Pictures",
    "Movies",
    "Music",
    "Applications",
    "Public",
    ".Trash",
    ".config",
    ".local",
];

pub(crate) fn folder(raw: &str) -> io::Result<PathBuf> {
    let path = expand(raw);
    if raw.trim().is_empty()
        || raw.contains('\0')
        || path.components().any(|c| c == Component::ParentDir)
    {
        return Err(io::Error::other(
            "Choose a path without empty names or '..'",
        ));
    }
    Ok(path)
}

pub(crate) fn target(raw: &str) -> io::Result<PathBuf> {
    let path = folder(raw)?;
    match raw.rsplit('/').next().unwrap_or_default().trim() {
        "" | "." | ".." | "~" => Err(io::Error::other("Choose a specific file or folder")),
        _ => Ok(path),
    }
}

// Only check real directories. Moving or removing a link acts on the link itself.
pub(crate) fn item(raw: &str) -> io::Result<PathBuf> {
    let path = target(raw)?;
    let meta = fs::symlink_metadata(&path)?;
    if meta.is_dir() {
        let dir = path.canonicalize()?;
        let paths = Paths::discover();
        let home = home().canonicalize()?;
        let protected = dir.parent().is_none_or(|p| p.parent().is_none())
            || fs::metadata(parent_dir(&dir))?.dev() != meta.dev()
            || home.starts_with(&dir)
            || std::env::current_dir()?.starts_with(&dir)
            || [paths.config, paths.data, std::env::temp_dir()]
                .into_iter()
                .any(|p| p.canonicalize().unwrap_or(p).starts_with(&dir))
            || dir.parent() == Some(&home)
                && dir
                    .file_name()
                    .and_then(|s| s.to_str())
                    .is_some_and(|name| HOME_FOLDERS.contains(&name));
        if protected {
            return Err(io::Error::other("Choose an item inside this folder"));
        }
    }
    Ok(path)
}

pub(crate) fn remove(raw: &str) -> io::Result<()> {
    let path = item(raw)?;
    if fs::symlink_metadata(&path)?.is_dir() {
        fs::remove_dir(path).map_err(|e| match e.kind() {
            io::ErrorKind::DirectoryNotEmpty => io::Error::other("Use Trash for a nonempty folder"),
            _ => e,
        })
    } else {
        fs::remove_file(path)
    }
}

pub(crate) fn move_item(a: &str, b: &str, exclusive: bool) -> io::Result<()> {
    let from = item(a)?;
    let to = target(b)?;
    if exclusive {
        return super::move_exclusive(&from, &to);
    }
    if to.is_dir() {
        item(b)?;
    }
    super::rename(&from, &to)
}

pub(crate) fn copy(a: &str, b: &str) -> io::Result<()> {
    let from = target(a)?;
    let to = target(b)?;
    let src = fs::metadata(&from)?;
    if let Ok(dst) = fs::metadata(&to) {
        if (src.dev(), src.ino()) == (dst.dev(), dst.ino()) {
            return Err(io::Error::other("Choose a different file to copy to"));
        }
    }
    fs::copy(from, to).map(|_| ())
}

pub(crate) fn stage_cleanup(dir: &Path) -> io::Result<impl FnOnce()> {
    let path = std::path::absolute(dir)?;
    let opened = fs::File::open(&path)?;
    Ok(move || {
        let (Ok(original), Ok(now)) = (opened.metadata(), fs::symlink_metadata(&path)) else {
            return;
        };
        if now.is_dir() && (now.dev(), now.ino()) == (original.dev(), original.ino()) {
            let _ = fs::remove_dir_all(&path);
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_are_items_even_when_their_targets_move() {
        let root = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
        let file = root.join("keep");
        let link = root.join("link");
        fs::write(&file, b"keep").unwrap();
        std::os::unix::fs::symlink(&file, &link).unwrap();
        assert!(copy(file.to_str().unwrap(), link.to_str().unwrap()).is_err());
        remove(link.to_str().unwrap()).unwrap();
        assert_eq!(fs::read(&file).unwrap(), b"keep");
        std::os::unix::fs::symlink(root.join("missing"), &link).unwrap();
        remove(link.to_str().unwrap()).unwrap();
        fs::remove_file(file).unwrap();
        remove(root.to_str().unwrap()).unwrap();
    }
}
