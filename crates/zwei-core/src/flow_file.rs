//! Atomic writes and revision checks for workflow documents.
use std::fs::{self, File, Metadata, OpenOptions};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io::{self, Read, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

const CONFLICT: &str = "The workflow changed on disk. Reload it or save your draft as a copy.";
static NEXT: AtomicU64 = AtomicU64::new(0);

pub fn path(raw: &str) -> Result<PathBuf, String> {
    let path = crate::paths::expand(raw);
    let name = path.as_os_str().as_encoded_bytes();
    if path.extension().is_none_or(|ext| ext != "lua")
        || name.ends_with(b"/")
        || name.ends_with(b"/.")
        || name.contains(&0)
    {
        return Err("Choose a path to a .lua workflow.".into());
    }
    if path.is_absolute() {
        Ok(path)
    } else {
        Ok(std::env::current_dir()
            .map_err(|e| e.to_string())?
            .join(path))
    }
}

fn revision(meta: &Metadata, bytes: &[u8]) -> String {
    let mut hash = DefaultHasher::new();
    bytes.hash(&mut hash);
    format!(
        "{:x}:{:x}:{:x}:{:x}:{:x}:{:x}",
        meta.dev(),
        meta.ino(),
        meta.mode(),
        meta.mtime(),
        meta.mtime_nsec(),
        hash.finish()
    )
}

fn current(path: &Path) -> Result<Option<(Vec<u8>, String, Metadata)>, String> {
    let meta = match fs::symlink_metadata(path) {
        Ok(meta) if meta.is_file() => meta,
        Ok(_) => return Err(
            "The workflow path must be a regular file, without a symbolic link at the file itself."
                .into(),
        ),
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e.to_string()),
    };
    let mut file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .map_err(|e| e.to_string())?;
    let before = file.metadata().map_err(|e| e.to_string())?;
    if !before.is_file() || before.dev() != meta.dev() || before.ino() != meta.ino() {
        return Err(CONFLICT.into());
    }
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes).map_err(|e| e.to_string())?;
    let after = fs::symlink_metadata(path).map_err(|e| e.to_string())?;
    let rev = revision(&before, &bytes);
    if before.len() != bytes.len() as u64 || rev != revision(&after, &bytes) {
        return Err(CONFLICT.into());
    }
    Ok(Some((bytes, rev, before)))
}

pub fn read(path: &Path) -> Result<(String, String), String> {
    let (bytes, rev, _) = current(path)?.ok_or("The workflow file no longer exists.")?;
    let source = String::from_utf8(bytes).map_err(|_| "The workflow is not valid UTF-8.")?;
    Ok((source, rev))
}

pub enum Expected {
    AtStart,
    Revision(Option<String>),
}

pub struct Save {
    path: PathBuf,
    requested_parent: PathBuf,
    temp: PathBuf,
    expected: Option<String>,
    revision: String,
}

impl Save {
    pub fn stage(path: &Path, source: &str, expected: Expected) -> Result<Self, String> {
        let requested_parent = path.parent().unwrap().to_path_buf();
        if !matches!(&expected, Expected::Revision(Some(_))) {
            fs::create_dir_all(&requested_parent).map_err(|e| e.to_string())?;
        }
        let parent = requested_parent.canonicalize().map_err(|e| e.to_string())?;
        let path = parent.join(path.file_name().unwrap());
        let (existing, expected) = match expected {
            Expected::AtStart => match current(&path)? {
                Some((_, rev, meta)) => (Some(meta), Some(rev)),
                None => (None, None),
            },
            Expected::Revision(rev) => (Self::check(&path, rev.as_deref())?, rev),
        };
        if let Some(meta) = &existing {
            if meta.mode() & 0o222 == 0 {
                return Err("The workflow file is read-only.".into());
            }
            OpenOptions::new()
                .write(true)
                .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
                .open(&path)
                .map_err(|e| e.to_string())?;
        }
        let (temp, mut file) = loop {
            let n = NEXT.fetch_add(1, Ordering::Relaxed);
            let temp = parent.join(format!(".zwei-save-{}-{n}.tmp", std::process::id()));
            match OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&temp)
            {
                Ok(file) => break (temp, file),
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(e.to_string()),
            }
        };
        let mut save = Self {
            path,
            requested_parent,
            temp,
            expected,
            revision: String::new(),
        };
        let result = (|| -> io::Result<_> {
            file.write_all(source.as_bytes())?;
            if let Some(meta) = existing {
                file.set_permissions(meta.permissions())?;
            }
            file.sync_all()?;
            Ok(revision(&file.metadata()?, source.as_bytes()))
        })();
        save.revision = result.map_err(|e| e.to_string())?;
        Ok(save)
    }

    fn check(path: &Path, expected: Option<&str>) -> Result<Option<Metadata>, String> {
        let existing = current(path)?;
        if existing.as_ref().map(|(_, rev, _)| rev.as_str()) != expected {
            return Err(CONFLICT.into());
        }
        Ok(existing.map(|(_, _, meta)| meta))
    }

    pub fn publish(self) -> Result<String, String> {
        let parent = self.path.parent().unwrap();
        if self.requested_parent.canonicalize().ok().as_deref() != Some(parent) {
            return Err(CONFLICT.into());
        }
        Self::check(&self.path, self.expected.as_deref())?;
        if self.expected.is_some() {
            fs::rename(&self.temp, &self.path).map_err(|e| e.to_string())?;
        } else {
            // Linking publishes a new file without replacing a concurrently created destination.
            fs::hard_link(&self.temp, &self.path).map_err(|e| e.to_string())?;
        }
        let _ = fs::remove_file(&self.temp);
        let _ = File::open(parent).and_then(|dir| dir.sync_all());
        Ok(self.revision.clone())
    }
}

impl Drop for Save {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.temp);
    }
}
