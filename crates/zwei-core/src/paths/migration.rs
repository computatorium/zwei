//! Retire the pre-0.3 settings once, keeping the user's Lua recoverable.
use super::{home, rename_excl, Paths};
use std::fs::{self, File, OpenOptions};
use std::io::{self, ErrorKind, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

const RESET: &str = "0.3.0";
const MARK: &str = ".zwei-0.3.0";

struct ConfigLock(File);

impl Drop for ConfigLock {
    fn drop(&mut self) {
        // A concurrent fork can keep another descriptor alive until exec.
        unsafe { libc::flock(self.0.as_raw_fd(), libc::LOCK_UN) };
    }
}

fn config_lock(dir: &Path) -> io::Result<ConfigLock> {
    let file = File::open(dir)?;
    // Share the directory lock with Settings and headless config edits.
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(ConfigLock(file))
}

fn marked(dir: &Path) -> io::Result<bool> {
    match dir.join(MARK).symlink_metadata() {
        Ok(m) if m.is_file() => Ok(true),
        Ok(_) => Err(io::Error::other(
            "Move the invalid .zwei-0.3.0 marker aside",
        )),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e),
    }
}

fn mark(dir: &Path) -> io::Result<()> {
    OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(dir.join(MARK))?;
    Ok(())
}

fn generated(dir: &Path) -> bool {
    ["CLAUDE.md", "AGENTS.md"].iter().any(|name| {
        let path = dir.join(name);
        path.symlink_metadata()
            .is_ok_and(|m| m.is_file() && m.len() <= 131_072)
            && fs::read_to_string(path).is_ok_and(|s| crate::runtime::pristine(&s))
    })
}

fn legacy_version(version: &str) -> bool {
    let version = version.strip_prefix('v').unwrap_or(version);
    let core = version.split(['+', '-']).next().unwrap_or_default();
    let Some((series, patch)) = core.rsplit_once('.') else {
        return false;
    };
    matches!(series, "0.0" | "0.1" | "0.2")
        && !patch.is_empty()
        && patch.bytes().all(|b| b.is_ascii_digit())
}

fn installed(exe: &Path) -> bool {
    let Some(app) = exe.ancestors().nth(3) else {
        return false;
    };
    (exe.ends_with("Contents/MacOS/Zwei")
        || (exe.ends_with("Contents/Helpers/zwei")
            && app
                .join("Contents/MacOS/Zwei")
                .symlink_metadata()
                .is_ok_and(|m| m.is_file())
            && app
                .join("Contents/Info.plist")
                .symlink_metadata()
                .is_ok_and(|m| m.is_file())))
        && app
            .extension()
            .is_some_and(|s| s.eq_ignore_ascii_case("app"))
        && !app.starts_with("/Volumes")
        && !app.ancestors().any(|p| {
            matches!(
                p.file_name().and_then(|s| s.to_str()),
                Some("dist" | ".build" | "target" | "AppTranslocation" | "Downloads" | ".Trash")
            )
        })
}

fn retire(dir: &Path, bin: &Path) -> io::Result<Option<PathBuf>> {
    let mut names = Vec::new();
    for name in ["init.lua.bak", "init.lua"] {
        match dir.join(name).symlink_metadata() {
            Ok(m) if m.is_file() || m.is_symlink() => names.push(name),
            Ok(_) => {
                return Err(io::Error::other(format!(
                    "Move {name} aside before upgrading"
                )))
            }
            Err(e) if e.kind() == ErrorKind::NotFound => (),
            Err(e) => return Err(e),
        }
    }
    if names.is_empty() {
        mark(dir)?;
        return Ok(None);
    }
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default();
    let name = format!("Zwei Config before 0.3.0 ({})", stamp.as_millis());
    let backup = dir.join(&name);
    fs::DirBuilder::new().mode(0o700).create(&backup)?;
    let mut moved = 0;
    let result = names
        .iter()
        .try_for_each(|name| {
            rename_excl(&dir.join(name), &backup.join(name))?;
            moved += 1;
            Ok(())
        })
        .and_then(|()| mark(dir));
    if let Err(e) = result {
        for name in &names[..moved] {
            if rename_excl(&backup.join(name), &dir.join(name)).is_err() {
                return Err(io::Error::other(format!(
                    "{e}. Recover the settings in {}",
                    backup.display()
                )));
            }
        }
        let _ = fs::remove_dir(&backup);
        return Err(e);
    }
    // macOS can deny access to Trash. Keep the private recovery folder in place then.
    let _ = fs::DirBuilder::new().mode(0o700).create(bin);
    let dest = bin.join(name);
    if bin
        .symlink_metadata()
        .is_ok_and(|m| m.is_dir() && m.uid() == unsafe { libc::geteuid() })
        && rename_excl(&backup, &dest).is_ok()
    {
        return Ok(Some(dest));
    }
    Ok(Some(backup))
}

impl Paths {
    pub(crate) fn initialize_config(&self) -> io::Result<()> {
        if self.init_lua.symlink_metadata().is_ok() {
            return Ok(());
        }
        let _lock = config_lock(&self.config)?;
        let Some(template) = crate::runtime::file("zwei/template.lua") else {
            return Ok(());
        };
        let (tmp, mut f) = crate::writer::temp(&self.config, 0o600)?;
        let result = f
            .write_all(template.as_bytes())
            .and_then(|()| rename_excl(&tmp, &self.init_lua));
        if let Err(e) = result {
            let _ = fs::remove_file(tmp);
            return if e.kind() == ErrorKind::AlreadyExists {
                Ok(())
            } else {
                Err(e)
            };
        }
        if !marked(&self.config)?
            && self
                .config
                .join("init.lua.bak")
                .symlink_metadata()
                .is_err_and(|e| e.kind() == ErrorKind::NotFound)
        {
            mark(&self.config)?;
        }
        Ok(())
    }

    /// Covers drag installs and updates placed by the old app's helper.
    pub(crate) fn migrate_installed_app(&self) -> io::Result<Option<PathBuf>> {
        if std::env::var_os("ZWEI_RUNTIME").is_some()
            || !std::env::current_exe().is_ok_and(|p| installed(&p))
        {
            return Ok(None);
        }
        self.migrate(crate::VERSION, None, true)
    }

    /// Call after a verified bundle has replaced the old one and the old writer has exited.
    pub fn migrate_config(
        &self,
        version: &str,
        previous: Option<&str>,
    ) -> io::Result<Option<PathBuf>> {
        self.migrate(version, previous, false)
    }

    fn migrate(
        &self,
        version: &str,
        previous: Option<&str>,
        launching: bool,
    ) -> io::Result<Option<PathBuf>> {
        let default = self.config == super::xdg_dir("XDG_CONFIG_HOME", ".config");
        self.migrate_at(version, previous, launching, &home(), default)
    }

    fn migrate_at(
        &self,
        version: &str,
        previous: Option<&str>,
        launching: bool,
        home: &Path,
        default: bool,
    ) -> io::Result<Option<PathBuf>> {
        let dir = &self.config;
        if version != RESET
            || !dir.is_absolute()
            || dir.parent().is_none()
            || dir.join(MARK).symlink_metadata().is_ok_and(|m| m.is_file())
            || dir
                .ancestors()
                .take_while(|p| p.parent().is_some_and(|d| d.parent().is_some()))
                .any(Path::is_symlink)
            || !dir.try_exists()?
        {
            return Ok(None);
        }
        let home = home.canonicalize()?;
        if home.starts_with(dir.canonicalize()?)
            || dir.metadata()?.uid() != unsafe { libc::geteuid() }
        {
            return Ok(None);
        }
        let _lock = config_lock(dir)?;
        if marked(dir)? {
            return Ok(None);
        }
        let owned = generated(dir);
        if !owned && !default && !launching {
            return Ok(None);
        }
        let legacy = match previous {
            Some(v) => legacy_version(v),
            None => {
                owned
                    || (default
                        && self.types.join(".runtime.stamp").is_file()
                        && self.types.join("zwei.lua").is_file())
            }
        };
        if legacy {
            retire(dir, &home.join(".Trash"))
        } else {
            mark(dir)?;
            Ok(None)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    struct Profile {
        home: PathBuf,
        paths: Paths,
    }

    impl Profile {
        fn new() -> Self {
            let home = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
            let paths = Paths::in_dirs(home.join(".config/zwei"), home.join(".local/share/zwei"));
            paths.ensure();
            Self { home, paths }
        }
        fn upgrade(&self) -> io::Result<Option<PathBuf>> {
            self.paths
                .migrate_at(RESET, Some("0.2.1"), false, &self.home, true)
        }
    }

    impl Drop for Profile {
        fn drop(&mut self) {
            fs::remove_dir_all(&self.home).unwrap();
        }
    }

    #[test]
    fn install_retires_only_legacy_settings_once() {
        let p = Profile::new();
        let paths = &p.paths;
        let init = &paths.init_lua;
        let bak = paths.config.join("init.lua.bak");
        fs::write(init, "old").unwrap();
        fs::write(&bak, "older").unwrap();
        let keep = [
            paths.config.join("flows/test.lua"),
            paths.plugins.join("plugin.lua"),
            paths.store.join("notes.json"),
            paths.config.join("unrelated"),
        ];
        fs::create_dir(paths.config.join("flows")).unwrap();
        for f in &keep {
            fs::write(f, "kept").unwrap();
        }
        paths.initialize_config().unwrap();
        assert!(!marked(&paths.config).unwrap());
        assert!(paths
            .migrate_at("0.2.1", None, false, &p.home, true)
            .unwrap()
            .is_none());
        let saved = p.upgrade().unwrap().unwrap();
        assert!(saved.starts_with(p.home.canonicalize().unwrap().join(".Trash")));
        assert_eq!(fs::read(saved.join("init.lua")).unwrap(), b"old");
        assert_eq!(fs::read(saved.join("init.lua.bak")).unwrap(), b"older");
        assert!(!init.exists() && !bak.exists());
        for f in &keep {
            assert_eq!(fs::read(f).unwrap(), b"kept");
        }
        paths.initialize_config().unwrap();
        fs::write(init, "edited").unwrap();
        fs::write(&bak, "new backup").unwrap();
        assert!(p.upgrade().unwrap().is_none());
        assert_eq!(fs::read(init).unwrap(), b"edited");
        assert_eq!(fs::read(&bak).unwrap(), b"new backup");
    }

    #[test]
    fn fresh_cli_and_reinstall_preserve_new_settings() {
        let p = Profile::new();
        p.paths.initialize_config().unwrap();
        assert!(marked(&p.paths.config).unwrap());
        fs::write(&p.paths.init_lua, "new").unwrap();
        assert!(p.upgrade().unwrap().is_none());
        fs::remove_file(p.paths.config.join(MARK)).unwrap();
        assert!(p
            .paths
            .migrate_at(RESET, Some(RESET), false, &p.home, true)
            .unwrap()
            .is_none());
        assert_eq!(fs::read(&p.paths.init_lua).unwrap(), b"new");
    }

    #[test]
    fn old_helper_and_drag_install_use_previous_profile_evidence() {
        let p = Profile::new();
        let paths = &p.paths;
        fs::write(&paths.init_lua, "legacy").unwrap();
        assert!(paths
            .migrate_at(RESET, None, false, &p.home, false)
            .unwrap()
            .is_none());
        assert!(!marked(&paths.config).unwrap());
        crate::runtime::write_owned(&paths.config.join("AGENTS.md"), "guide");
        let dest = paths
            .migrate_at(RESET, None, true, &p.home, false)
            .unwrap()
            .unwrap();
        assert_eq!(fs::read(dest.join("init.lua")).unwrap(), b"legacy");
        assert!(installed(Path::new(
            "/Applications/Zwei.app/Contents/MacOS/Zwei"
        )));
        let bundle = p.home.join("Applications/Zwei.app/Contents");
        let helper = bundle.join("Helpers/zwei");
        assert!(!installed(&helper));
        fs::create_dir_all(bundle.join("MacOS")).unwrap();
        fs::write(bundle.join("MacOS/Zwei"), "app").unwrap();
        fs::write(bundle.join("Info.plist"), "metadata").unwrap();
        assert!(installed(&helper));
        for exe in [
            "/work/dist/Zwei.app/Contents/MacOS/Zwei",
            "/work/app/.build/release/Zwei",
            "/Volumes/Zwei/Zwei.app/Contents/MacOS/Zwei",
            "/work/dist/Zwei.app/Contents/Helpers/zwei",
            "/usr/local/bin/zwei",
        ] {
            assert!(!installed(Path::new(exe)));
        }
    }

    #[test]
    fn inaccessible_trash_and_links_never_modify_linked_files() {
        let p = Profile::new();
        let target = p.home.join("elsewhere");
        fs::write(&target, "protected").unwrap();
        symlink(&target, &p.paths.init_lua).unwrap();
        symlink(&p.paths.data, p.home.join(".Trash")).unwrap();
        let saved = p.upgrade().unwrap().unwrap();
        assert_eq!(saved.parent(), Some(p.paths.config.as_path()));
        assert!(saved.join("init.lua").is_symlink());
        p.paths.initialize_config().unwrap();
        assert!(!p.paths.init_lua.is_symlink());
        assert_eq!(fs::read(target).unwrap(), b"protected");
    }

    #[test]
    fn failed_reset_leaves_no_stamp_and_preserves_files() {
        let p = Profile::new();
        let bak = p.paths.config.join("init.lua.bak");
        fs::write(&bak, "old").unwrap();
        fs::create_dir(&p.paths.init_lua).unwrap();
        assert!(p.upgrade().is_err());
        assert_eq!(fs::read(bak).unwrap(), b"old");
        assert!(!marked(&p.paths.config).unwrap());
        let target = p.home.join("real");
        fs::rename(&p.paths.config, &target).unwrap();
        symlink(&target, &p.paths.config).unwrap();
        assert!(p.upgrade().unwrap().is_none());
        assert!(!marked(&target).unwrap());
    }

    #[test]
    fn busy_profile_or_failed_stamp_never_loses_the_originals() {
        let p = Profile::new();
        let dir = &p.paths.config;
        let bak = dir.join("init.lua.bak");
        fs::write(&p.paths.init_lua, "old").unwrap();
        fs::write(&bak, "older").unwrap();
        let lock = config_lock(dir).unwrap();
        assert!(p.upgrade().is_err());
        let _inherited = lock.0.try_clone().unwrap();
        drop(lock);
        assert!(!marked(dir).unwrap());
        let keep = p.home.join("unrelated");
        fs::write(&keep, "safe").unwrap();
        symlink(&keep, dir.join(MARK)).unwrap();
        assert!(p.upgrade().is_err());
        // Simulate the marker path becoming occupied after both files were moved.
        assert!(retire(dir, &p.home.join(".Trash")).is_err());
        assert_eq!(fs::read(keep).unwrap(), b"safe");
        assert_eq!(fs::read(&p.paths.init_lua).unwrap(), b"old");
        assert_eq!(fs::read(bak).unwrap(), b"older");
        fs::remove_file(dir.join(MARK)).unwrap();
        assert!(p.upgrade().unwrap().is_some());
    }

    #[test]
    fn previous_version_must_identify_an_old_release() {
        for old in ["0.1.0", "0.2.1", "v0.2.3-rc.1", "0.0.1+local"] {
            assert!(legacy_version(old));
        }
        for other in ["", "0.2.", "0.2.unknown", "0.2.0.3", "0.3.0", "1.0.0"] {
            assert!(!legacy_version(other));
        }
    }
}
