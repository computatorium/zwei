//! Installing, updating and removing the Zwei app and this CLI.
use serde_json::{json, Value as JV};
use std::io::{Read, Seek, SeekFrom};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};
use zwei_core::paths::Paths;

pub const BUNDLE_ID: &str = "net.computatorium.zwei";
const LEGACY_BUNDLE_ID: &str = "dev.zwei.app";
const DEFAULT_MANIFEST: Option<&str> = option_env!("ZWEI_UPDATE_URL");
const DEFAULT_REPO: Option<&str> = option_env!("ZWEI_REPO");
const HELPER: &str = "Contents/Helpers/zwei";
const OFFICIAL_REPO: &str = "computatorium/zwei";

pub struct Release {
    pub version: String,
    pub notes: String,
    asset: ReleaseAsset,
}

enum ReleaseAsset {
    Archive { url: String, sha256: String },
    Source(String),
    Missing(String),
}

impl Release {
    pub fn source_url(&self) -> Option<&str> {
        match &self.asset {
            ReleaseAsset::Source(url) => Some(url),
            _ => None,
        }
    }

    /// Why this Mac can't install the release, when it can't.
    pub fn unavailable(&self) -> Option<&str> {
        match &self.asset {
            ReleaseAsset::Missing(why) => Some(why),
            _ => None,
        }
    }
}

fn source_page<'a>(value: &'a JV, version: &str) -> Option<&'a str> {
    let page = nonblank(value.as_str())?;
    let (repo, tag) = page
        .strip_prefix("https://github.com/")?
        .split_once("/releases/tag/")?;
    let (owner, name) = repo.split_once('/')?;
    let repo_part = |part: &str| {
        !part.is_empty()
            && !part.starts_with('.')
            && part
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"-_.".contains(&c))
    };
    (repo_part(owner) && repo_part(name) && release_version(tag) == version && valid_tag(tag))
        .then_some(page)
}

/// The tags site/install.sh builds: `v1.2.3` or `v1.2.3-rc.1`.
fn valid_tag(tag: &str) -> bool {
    let Some(rest) = tag.strip_prefix('v') else {
        return false;
    };
    let (core, pre) = rest
        .split_once('-')
        .map_or((rest, None), |(c, p)| (c, Some(p)));
    let parts: Vec<_> = core.split('.').collect();
    parts.len() == 3
        && parts
            .iter()
            .all(|p| !p.is_empty() && p.bytes().all(|c| c.is_ascii_digit()))
        && pre.is_none_or(|p| {
            !p.is_empty()
                && p.bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b".-".contains(&c))
        })
}

/// Homebrew put Zwei in a default location, so only `brew uninstall` should take it away.
fn brew_owns(copies: &[PathBuf], defaults: &[PathBuf], brew: bool) -> bool {
    brew && copies.iter().any(|c| defaults.contains(c))
}

fn sh(cmd: &str, args: &[&str]) -> Result<String, String> {
    let out = Command::new(cmd)
        .args(args)
        .output()
        .map_err(|e| format!("{cmd}: {e}"))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_string())
    }
}

/// Fetches over https only, giving up on a stalled transfer rather than a slow one.
fn curl(url: &str, args: &[&str]) -> Result<String, String> {
    let mut all = vec![
        "-q",
        "-fsSL",
        "--proto",
        "=https",
        "--proto-redir",
        "=https",
        "--connect-timeout",
        "15",
        "--speed-limit",
        "1024",
        "--speed-time",
        "60",
    ];
    all.extend(args);
    all.push(url);
    sh("/usr/bin/curl", &all)
}

fn fetch(url: &str) -> Result<String, String> {
    curl(url, &["-H", "Accept: application/json"])
        .map_err(|e| format!("could not reach {url}: {e}"))
}

fn nonblank(value: Option<&str>) -> Option<&str> {
    value.map(str::trim).filter(|s| !s.is_empty())
}

fn default_manifest_url(manifest: Option<&str>, repo: Option<&str>) -> String {
    if let Some(url) = nonblank(manifest) {
        return url.to_string();
    }
    let repo = nonblank(repo).unwrap_or(OFFICIAL_REPO);
    format!("https://api.github.com/repos/{repo}/releases/latest")
}

pub fn manifest_url(paths: &Paths) -> String {
    let env = std::env::var("ZWEI_UPDATE_URL").ok();
    if let Some(url) = nonblank(env.as_deref()) {
        return url.to_string();
    }
    let settings = std::fs::read_to_string(paths.data.join("update-url")).ok();
    if let Some(url) = nonblank(settings.as_deref()) {
        return url.to_string();
    }
    default_manifest_url(DEFAULT_MANIFEST, DEFAULT_REPO)
}

fn arch() -> &'static str {
    if cfg!(target_arch = "aarch64") {
        "arm64"
    } else {
        "x86_64"
    }
}

fn release_version(value: &str) -> &str {
    value.trim().trim_start_matches('v')
}

pub fn latest(paths: &Paths) -> Result<Release, String> {
    let url = manifest_url(paths);
    let body: JV = serde_json::from_str(&fetch(&url)?).map_err(|e| format!("bad manifest: {e}"))?;
    manifest_release(&url, &body, fetch)
}

fn manifest_release(
    url: &str,
    body: &JV,
    checksum: impl Fn(&str) -> Result<String, String>,
) -> Result<Release, String> {
    let archive_missing = |version| {
        format!(
            "Zwei {version} has no archive for {} Macs yet; try again later",
            arch()
        )
    };
    let checksum_missing = |version| {
        format!(
            "Zwei {version} has no SHA-256 checksum for {} yet; try again later",
            arch()
        )
    };
    if let Some(v) = body.get("version").and_then(JV::as_str) {
        let version = nonblank(Some(release_version(v))).ok_or("manifest has no version")?;
        let asset = if let Some(page) = source_page(&body["source"], version) {
            ReleaseAsset::Source(page.into())
        } else {
            let pick = match body.get("assets") {
                Some(assets) => assets.get(arch()),
                None => Some(body),
            };
            match pick.map(|p| (nonblank(p["url"].as_str()), nonblank(p["sha256"].as_str()))) {
                None | Some((None, _)) => ReleaseAsset::Missing(archive_missing(version)),
                Some((_, None)) => ReleaseAsset::Missing(checksum_missing(version)),
                Some((Some(asset), Some(sha))) => {
                    let url = if asset.contains("://") {
                        asset.to_string()
                    } else {
                        let base = url
                            .rsplit_once('/')
                            .map(|(base, _)| base)
                            .unwrap_or_default();
                        format!("{base}/{}", asset.trim_start_matches('/'))
                    };
                    ReleaseAsset::Archive {
                        url,
                        sha256: sha.into(),
                    }
                }
            }
        };
        return Ok(Release {
            version: version.to_string(),
            notes: body["notes"].as_str().unwrap_or("").to_string(),
            asset,
        });
    }

    let tag = nonblank(body["tag_name"].as_str()).ok_or("manifest has no version")?;
    let version = nonblank(Some(release_version(tag))).ok_or("manifest has no version")?;
    let find = |suffix: &str| {
        body["assets"].as_array()?.iter().find_map(|asset| {
            let name = asset["name"].as_str()?;
            if name.contains(arch()) && name.ends_with(suffix) {
                nonblank(asset["browser_download_url"].as_str())
            } else {
                None
            }
        })
    };
    let asset = match (find(".tar.gz"), find(".tar.gz.sha256")) {
        (Some(url), Some(sha_url)) => match checksum(sha_url)?.split_whitespace().next() {
            Some(sha) => ReleaseAsset::Archive {
                url: url.into(),
                sha256: sha.into(),
            },
            None => ReleaseAsset::Missing(checksum_missing(version)),
        },
        (Some(_), None) => ReleaseAsset::Missing(checksum_missing(version)),
        (None, _) => source_page(&body["html_url"], version).map_or_else(
            || ReleaseAsset::Missing(archive_missing(version)),
            |p| ReleaseAsset::Source(p.into()),
        ),
    };
    Ok(Release {
        version: version.to_string(),
        notes: body["body"].as_str().unwrap_or("").to_string(),
        asset,
    })
}

/// Whether version `a` is newer than `b`; a prerelease (`1.0.0-rc1`) sorts before its release.
pub fn newer(a: &str, b: &str) -> bool {
    let parse = |s: &str| {
        let (core, pre) = s.split_once('-').map_or((s, None), |(c, p)| (c, Some(p)));
        let nums: Vec<u64> = core.split('.').map(|p| p.parse().unwrap_or(0)).collect();
        (nums, pre.is_none(), pre.map(str::to_owned))
    };
    parse(a) > parse(b)
}

fn home() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
}

fn plist_value(app: &Path, key: &str) -> Result<String, String> {
    let plist = app.join("Contents/Info.plist");
    sh(
        "/usr/bin/plutil",
        &["-extract", key, "raw", "-o", "-", &plist.to_string_lossy()],
    )
}

fn bundle_id(app: &Path) -> Option<String> {
    if !app.symlink_metadata().is_ok_and(|m| m.is_dir())
        || !app.join("Contents/MacOS/Zwei").is_file()
    {
        return None;
    }
    plist_value(app, "CFBundleIdentifier")
        .ok()
        .filter(|s| matches!(s.as_str(), BUNDLE_ID | LEGACY_BUNDLE_ID))
}

fn helper_bundle(helper: &Path) -> Option<&Path> {
    let app = helper.ancestors().nth(3)?;
    (app.extension()
        .is_some_and(|s| s.eq_ignore_ascii_case("app"))
        && helper.strip_prefix(app).ok()? == Path::new(HELPER))
    .then_some(app)
}

fn default_apps(home: Option<&Path>) -> Vec<PathBuf> {
    let mut paths = vec![PathBuf::from("/Applications/Zwei.app")];
    paths.extend(home.map(|p| p.join("Applications/Zwei.app")));
    paths
}

fn managed_app() -> Option<PathBuf> {
    if let Some(exe) = std::env::current_exe()
        .ok()
        .and_then(|p| p.canonicalize().ok())
    {
        if let Some(app) = helper_bundle(&exe).filter(|app| bundle_id(app).is_some()) {
            return Some(app.to_path_buf());
        }
    }
    default_apps(home().as_deref())
        .into_iter()
        .find(|p| bundle_id(p).is_some())
}

pub fn app_path() -> Option<PathBuf> {
    managed_app().or_else(|| {
        let found = sh(
            "mdfind",
            &[&format!("kMDItemCFBundleIdentifier == '{BUNDLE_ID}' || kMDItemCFBundleIdentifier == '{LEGACY_BUNDLE_ID}'")],
        ).ok()?;
        found.lines().map(PathBuf::from).find(|p| p.is_absolute() && bundle_id(p).is_some())
    })
}

pub fn via_brew() -> bool {
    ["/opt/homebrew/Caskroom/zwei", "/usr/local/Caskroom/zwei"]
        .iter()
        .any(|p| Path::new(p).is_dir())
}

fn cli_locations(home: Option<&Path>, create: bool) -> Vec<PathBuf> {
    let mut paths = Vec::new();
    if let Some(mut dir) = home
        .and_then(|p| p.canonicalize().ok())
        .filter(|p| p.is_dir())
    {
        for part in [".local", "bin"] {
            dir.push(part);
            if create
                && dir
                    .symlink_metadata()
                    .is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound)
            {
                let _ = std::fs::create_dir(&dir);
            }
            if !dir.symlink_metadata().is_ok_and(|m| m.is_dir()) {
                break;
            }
            if part == "bin" {
                paths.push(dir.join("zwei"));
            }
        }
    }
    let system = Path::new("/usr/local/bin");
    if system.canonicalize().is_ok_and(|p| p == system) {
        paths.push(system.join("zwei"));
    }
    paths
}

fn known_helper(path: &Path) -> bool {
    (executable_on(path, "arm64") || executable_on(path, "x86_64"))
        && verify_code(
            path,
            &format!("identifier \"{BUNDLE_ID}\" or identifier \"{LEGACY_BUNDLE_ID}\""),
            false,
        )
        .is_ok()
}

fn resolved_dangling(path: &Path) -> Option<PathBuf> {
    for parent in path.ancestors().skip(1) {
        if let Ok(real) = parent.canonicalize() {
            let suffix = path.strip_prefix(parent).ok()?;
            if suffix
                .components()
                .all(|c| matches!(c, std::path::Component::Normal(_)))
            {
                return Some(real.join(suffix));
            }
            return None;
        }
    }
    None
}

fn owned_cli(path: &Path, meta: &std::fs::Metadata, admitted: &[PathBuf]) -> bool {
    if meta.is_file() {
        return std::env::current_exe()
            .and_then(|exe| exe.canonicalize())
            .ok()
            .zip(path.canonicalize().ok())
            .is_some_and(|(exe, link)| exe == link && known_helper(path));
    }
    if !meta.file_type().is_symlink() {
        return false;
    }
    let Ok(link) = std::fs::read_link(path) else {
        return false;
    };
    let target = path.parent().unwrap_or(Path::new("")).join(link);
    match target.canonicalize() {
        Ok(real) => helper_bundle(&real).is_some_and(|app| {
            admitted
                .iter()
                .any(|path| path.canonicalize().ok().as_deref() == Some(app))
                && bundle_id(app).is_some()
                && known_helper(&real)
        }),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => resolved_dangling(&target)
            .is_some_and(|target| {
                admitted
                    .iter()
                    .filter_map(|app| resolved_dangling(app))
                    .any(|app| target == app.join(HELPER))
            }),
        Err(_) => false,
    }
}

fn admitted_apps(home: Option<&Path>, app: Option<&Path>) -> Vec<PathBuf> {
    default_apps(home)
        .into_iter()
        .chain(app.map(Path::to_path_buf))
        .collect()
}

fn unchanged(path: &Path, previous: &std::fs::Metadata) -> bool {
    path.symlink_metadata()
        .is_ok_and(|m| m.dev() == previous.dev() && m.ino() == previous.ino())
}

fn link_cli_at(path: &Path, helper: &Path, admitted: &[PathBuf], create: bool) -> bool {
    let meta = match path.symlink_metadata() {
        Ok(meta) if owned_cli(path, &meta, admitted) => meta,
        Err(e) if create && e.kind() == std::io::ErrorKind::NotFound => {
            return std::os::unix::fs::symlink(helper, path).is_ok();
        }
        _ => return false,
    };
    if std::fs::read_link(path).is_ok_and(|p| p == helper) {
        return true;
    }
    let Some(parent) = path.parent() else {
        return false;
    };
    let Ok(stage) = Stage::in_dir(parent) else {
        return false;
    };
    let staged_link = stage.0.join("zwei");
    std::os::unix::fs::symlink(helper, &staged_link).is_ok()
        && unchanged(path, &meta)
        && std::fs::rename(staged_link, path).is_ok()
}

/// Completion files where shells already look; rc files are never edited.
fn completion_paths(home: &Path) -> Vec<(&'static str, PathBuf)> {
    let first = |dirs: Vec<PathBuf>| dirs.into_iter().find(|d| d.is_dir());
    let mut out = Vec::new();
    if home.join(".config/fish").is_dir() {
        out.push(("fish", home.join(".config/fish/completions/zwei.fish")));
    }
    let site = [
        "/opt/homebrew/share/zsh/site-functions",
        "/usr/local/share/zsh/site-functions",
    ];
    if let Some(d) = first(site.map(PathBuf::from).to_vec()) {
        out.push(("zsh", d.join("_zwei")));
    }
    if let Some(d) = first(vec![
        home.join(".local/share/bash-completion/completions"),
        "/opt/homebrew/etc/bash_completion.d".into(),
        "/usr/local/etc/bash_completion.d".into(),
    ]) {
        out.push(("bash", d.join("zwei")));
    }
    if let Some(d) = first(vec![
        home.join("Library/Application Support/nushell"),
        home.join(".config/nushell"),
    ]) {
        out.push(("nu", d.join("autoload/zwei.nu")));
    }
    out
}

fn install_completions(home: &Path) {
    for (shell, path) in completion_paths(home) {
        if let (Some(text), Some(dir)) = (crate::completion(shell), path.parent()) {
            if std::fs::create_dir_all(dir).is_ok() {
                let _ = std::fs::write(&path, text);
            }
        }
    }
}

fn link_cli(app: &Path, local_only: bool) -> PathBuf {
    let home = home();
    if let Some(h) = &home {
        install_completions(h);
    }
    let admitted = if local_only {
        vec![app.to_path_buf()]
    } else {
        admitted_apps(home.as_deref(), Some(app))
    };
    let helper = app.join(HELPER);
    let locations = cli_locations(home.as_deref(), true);
    let local = home
        .as_ref()
        .and_then(|p| p.canonicalize().ok())
        .map(|p| p.join(".local/bin/zwei"));
    let mut cli = None;
    for path in locations {
        let user = local.as_ref() == Some(&path);
        if (!local_only || user) && link_cli_at(&path, &helper, &admitted, user) && cli.is_none() {
            cli = Some(path);
        }
    }
    cli.unwrap_or(helper)
}

fn running(paths: &Paths) -> bool {
    std::os::unix::net::UnixStream::connect(&paths.socket).is_ok()
}

pub fn quit(paths: &Paths) -> Result<(), String> {
    if !running(paths) {
        return Ok(());
    }
    let _ = zwei_core::ipc::request(
        paths,
        "eval",
        json!({ "code": "_zwei_native.host('app.terminate', {})" }),
        Some(Duration::from_secs(3)),
    );
    let end = Instant::now() + Duration::from_secs(8);
    while running(paths) && Instant::now() < end {
        std::thread::sleep(Duration::from_millis(100));
    }
    if running(paths) {
        return Err("Zwei is still running. Save open documents and quit the app.".into());
    }
    Ok(())
}

pub fn launch(app: &Path) {
    let _ = Command::new("open").arg(app).status();
}

fn verify(file: &Path, want: &str) -> Result<(), String> {
    if want.is_empty() {
        return Err("release has no checksum; refusing to install".into());
    }
    let got = sh("/usr/bin/shasum", &["-a", "256", &file.to_string_lossy()])?;
    let got = got.split_whitespace().next().unwrap_or("");
    if !got.eq_ignore_ascii_case(want) {
        return Err(format!("checksum mismatch: expected {want}, got {got}"));
    }
    Ok(())
}

/// Swaps two paths in one step, so no failure can leave `b` missing.
fn exchange(a: &Path, b: &Path) -> bool {
    use std::os::unix::ffi::OsStrExt;
    let c = |p: &Path| std::ffi::CString::new(p.as_os_str().as_bytes());
    let (Ok(a), Ok(b)) = (c(a), c(b)) else {
        return false;
    };
    unsafe { libc::renamex_np(a.as_ptr(), b.as_ptr(), libc::RENAME_SWAP) == 0 }
}

struct Stage(PathBuf);

impl Stage {
    fn in_dir(dir: &Path) -> Result<Self, String> {
        let template = dir.join(".zwei-install.XXXXXXXX");
        Ok(Self(PathBuf::from(sh(
            "/usr/bin/mktemp",
            &["-d", &template.to_string_lossy()],
        )?)))
    }
}

impl Drop for Stage {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn swap(new: &Path, target: &Path) -> Result<(), String> {
    let stage = Stage::in_dir(target.parent().ok_or("invalid installation directory")?)?;
    use std::os::unix::fs::MetadataExt;
    let staged = stage.0.join("new.app");
    let origin = new.metadata().map_err(|e| e.to_string())?.dev();
    let destination = stage.0.metadata().map_err(|e| e.to_string())?.dev();
    let new = if origin != destination {
        sh(
            "/usr/bin/ditto",
            &[&new.to_string_lossy(), &staged.to_string_lossy()],
        )?;
        &staged
    } else {
        new
    };
    let old = stage.0.join("previous.app");
    if target.symlink_metadata().is_ok() && exchange(new, target) {
        let _ = std::fs::rename(new, &old);
        return Ok(());
    }
    if target.exists() {
        std::fs::rename(target, &old).map_err(|e| format!("{}: {e}", target.display()))?;
    }
    if let Err(e) = std::fs::rename(new, target) {
        if old.exists() && std::fs::rename(&old, target).is_err() {
            std::mem::forget(stage);
            return Err(format!(
                "Could not install Zwei. Your previous copy is at {}.",
                old.display()
            ));
        }
        return Err(format!("{}: {e}", target.display()));
    }
    Ok(())
}

fn writable(dir: &Path) -> bool {
    Stage::in_dir(dir).is_ok()
}

/// Moving a folder to another folder rewrites its `..`, which needs write access to the folder itself.
fn can_write(path: &Path) -> bool {
    use std::os::unix::ffi::OsStrExt;
    std::ffi::CString::new(path.as_os_str().as_bytes())
        .is_ok_and(|p| unsafe { libc::access(p.as_ptr(), libc::W_OK) } == 0)
}

fn macho_executable(path: &Path, architecture: &str) -> std::io::Result<bool> {
    let (cpu, subtype) = if architecture == "arm64" {
        (0x0100_000c, 0)
    } else {
        (0x0100_0007, 3)
    };
    let mut file = std::fs::File::open(path)?;
    let len = file.metadata()?.len();
    let mut header = [0; 32];
    file.read_exact(&mut header)?;
    let le32 = |bytes: &[u8]| u32::from_le_bytes(bytes.try_into().unwrap());
    let be32 = |bytes: &[u8]| u32::from_be_bytes(bytes.try_into().unwrap());
    let be64 = |bytes: &[u8]| u64::from_be_bytes(bytes.try_into().unwrap());
    let compatible =
        |cpu_type: u32, cpu_subtype: u32| cpu_type == cpu && cpu_subtype & 0x00ff_ffff == subtype;
    let executable = |h: &[u8]| {
        h[..4] == [0xcf, 0xfa, 0xed, 0xfe]
            && compatible(le32(&h[4..8]), le32(&h[8..12]))
            && le32(&h[12..16]) == 2
    };
    let wide = match header[..4] {
        [0xca, 0xfe, 0xba, 0xbe] => false,
        [0xca, 0xfe, 0xba, 0xbf] => true,
        _ => return Ok(executable(&header)),
    };
    let count = u64::from(be32(&header[4..8]));
    let stride = if wide { 32 } else { 20 };
    let table_end = 8 + count * stride;
    if table_end > len {
        return Ok(false);
    }
    for entry in 0..count {
        file.seek(SeekFrom::Start(8 + entry * stride))?;
        file.read_exact(&mut header[..stride as usize])?;
        if !compatible(be32(&header[..4]), be32(&header[4..8])) {
            continue;
        }
        let (offset, size) = if wide {
            (be64(&header[8..16]), be64(&header[16..24]))
        } else {
            (
                u64::from(be32(&header[8..12])),
                u64::from(be32(&header[12..16])),
            )
        };
        if offset >= table_end && size >= 32 && size <= len.saturating_sub(offset) {
            file.seek(SeekFrom::Start(offset))?;
            file.read_exact(&mut header)?;
            if executable(&header) {
                return Ok(true);
            }
        }
    }
    Ok(false)
}

fn executable_on(path: &Path, architecture: &str) -> bool {
    let mode_ok = path
        .symlink_metadata()
        .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0);
    mode_ok && macho_executable(path, architecture).unwrap_or(false)
}

fn verify_executable(path: &Path, component: &str) -> Result<(), String> {
    // Verify the running CLI architecture, including Intel builds under Rosetta.
    if executable_on(path, arch()) {
        Ok(())
    } else {
        Err(format!(
            "downloaded {component} is not a runnable {} Mach-O executable",
            arch()
        ))
    }
}

fn verify_code(path: &Path, requirement: &str, deep: bool) -> Result<(), String> {
    let mut args = vec!["--verify", "--strict"];
    if deep {
        args.push("--deep");
    }
    let path = path.to_string_lossy();
    let requirement = format!("={requirement}");
    args.extend(["-R", &requirement, &path]);
    sh("/usr/bin/codesign", &args).map(|_| ())
}

fn signing_team(details: &str) -> Result<Option<&str>, String> {
    let mut teams = details
        .lines()
        .filter_map(|l| l.strip_prefix("TeamIdentifier="));
    let team = teams
        .next()
        .ok_or("code signature does not report a Team ID")?;
    let adhoc = details.lines().any(|line| line == "Signature=adhoc");
    if teams.next().is_none() {
        if adhoc && team == "not set" {
            return Ok(None);
        }
        if !adhoc
            && team.len() == 10
            && team
                .bytes()
                .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
        {
            return Ok(Some(team));
        }
    }
    Err("code signature has inconsistent Team ID metadata".into())
}

fn code_details(path: &Path) -> Result<String, String> {
    let out = Command::new("/usr/bin/codesign")
        .args(["-d", "--verbose=4"])
        .arg(path)
        .output()
        .map_err(|e| e.to_string())?;
    let details = String::from_utf8_lossy(&out.stderr).into_owned();
    if out.status.success() {
        Ok(details)
    } else {
        Err(details.trim().into())
    }
}

fn developer_id_requirement(team: &str) -> String {
    format!("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"{team}\"")
}

fn match_signer(
    previous: &Path,
    candidate: &Path,
    details: impl Fn(&Path) -> Result<String, String>,
    verify: impl Fn(&Path, &str) -> Result<(), String>,
) -> Result<(), String> {
    let prior_details = details(previous)?;
    let Some(team) = signing_team(&prior_details)? else {
        return Ok(());
    };
    let requirement = developer_id_requirement(team);
    for path in [
        previous.to_path_buf(),
        previous.join(HELPER),
        candidate.to_path_buf(),
        candidate.join(HELPER),
    ] {
        if signing_team(&details(&path)?)? != Some(team) {
            return Err(format!(
                "{} must have Developer ID Application Team ID {team}",
                path.display()
            ));
        }
        verify(&path, &requirement).map_err(|e| {
            format!(
                "{} must be signed with Developer ID Application Team ID {team}: {e}",
                path.display()
            )
        })?;
    }
    Ok(())
}

fn verify_installed(app: &Path) -> Result<(), String> {
    let id =
        bundle_id(app).ok_or_else(|| format!("{} is not a recognized Zwei app", app.display()))?;
    verify_code(app, &format!("identifier \"{id}\""), true)
        .map_err(|e| format!("could not verify installed Zwei at {}: {e}", app.display()))
}

fn verify_bundle(app: &Path, advertised: &str) -> Result<(), String> {
    if plist_value(app, "CFBundleIdentifier")? != BUNDLE_ID {
        return Err("downloaded app has a different bundle identifier".into());
    }
    let version = plist_value(app, "CFBundleShortVersionString")
        .map_err(|e| format!("could not read downloaded app version: {e}"))?;
    let expected = release_version(advertised);
    if version.is_empty() || version != expected {
        return Err(format!(
            "release advertises {expected}, but the downloaded app is version {version}"
        ));
    }
    verify_executable(&app.join("Contents/MacOS/Zwei"), "Zwei app")?;
    verify_executable(&app.join(HELPER), "Zwei CLI helper")?;
    verify_code(app, &format!("identifier \"{BUNDLE_ID}\""), true)
}

/// Where a failed update leaves its reason for the app, which shows it and removes the file.
pub const UPDATE_ERROR: &str = "update-error";

/// Installs `rel`. When that fails after quitting Zwei, the previous copy is opened again;
/// `note` then receives the reason first, so the reopened app can show it.
pub fn install(
    paths: &Paths,
    rel: &Release,
    dir: Option<PathBuf>,
    relaunch: bool,
    note: Option<&Path>,
) -> Result<JV, String> {
    let was = running(paths);
    let res = match &rel.asset {
        ReleaseAsset::Archive { url, sha256 } => {
            install_archive(paths, rel, url, sha256, dir, relaunch)
        }
        ReleaseAsset::Source(_) => build_from_source(rel, dir, relaunch),
        ReleaseAsset::Missing(why) => Err(why.clone()),
    };
    res.inspect_err(|e| {
        if let Some(note) = note {
            let _ = std::fs::write(note, e);
        }
        if was && !running(paths) {
            if let Some(app) = managed_app() {
                launch(&app);
            }
        }
    })
}

/// `zwei update`: one at a time, reporting failure to `<data>/update-error` when `report` is set.
pub fn update(paths: &Paths, rel: &Release, relaunch: bool, report: bool) -> Result<JV, String> {
    let _ = std::fs::create_dir_all(&paths.data);
    let note = paths.data.join(UPDATE_ERROR);
    let _lock = lock(&paths.data.join("update.lock")).inspect_err(|e| {
        if report {
            let _ = std::fs::write(&note, e);
        }
    })?;
    let _ = std::fs::remove_file(&note);
    install(paths, rel, None, relaunch, report.then_some(note.as_path()))
}

/// Holds an exclusive lock on `path` until the returned file closes.
fn lock(path: &Path) -> Result<std::fs::File, String> {
    use std::os::fd::AsRawFd;
    let file = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)
        .map_err(|e| format!("{}: {e}", path.display()))?;
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Err("Another Zwei update is running. Wait for it to finish.".into());
    }
    Ok(file)
}

fn install_archive(
    paths: &Paths,
    rel: &Release,
    url: &str,
    sha256: &str,
    dir: Option<PathBuf>,
    relaunch: bool,
) -> Result<JV, String> {
    if !url.starts_with("https://") {
        return Err(format!(
            "refusing to download {url}: release archives must use https"
        ));
    }
    let stage = Stage::in_dir(&std::env::temp_dir())?;
    let tmp = &stage.0;
    let archive = tmp.join("zwei.tar.gz");
    curl(url, &["-o", &archive.to_string_lossy()]).map_err(|e| format!("download failed: {e}"))?;
    verify(&archive, sha256)?;
    sh(
        "/usr/bin/tar",
        &[
            "-xzf",
            &archive.to_string_lossy(),
            "-C",
            &tmp.to_string_lossy(),
        ],
    )?;
    let new_app = tmp.join("Zwei.app");
    if !new_app.symlink_metadata().is_ok_and(|m| m.is_dir())
        || !new_app.join("Contents/MacOS/Zwei").is_file()
    {
        return Err("archive does not contain Zwei.app".into());
    }
    install_bundle(paths, &new_app, &rel.version, dir, relaunch, false)
}

fn absolute(dir: PathBuf) -> Result<PathBuf, String> {
    Ok(std::env::current_dir()
        .map_err(|e| e.to_string())?
        .join(dir))
}

/// Runs the release's own installer, which builds Zwei from source and installs it.
fn build_from_source(rel: &Release, dir: Option<PathBuf>, relaunch: bool) -> Result<JV, String> {
    let page = rel.source_url().ok_or("release has no source page")?;
    let (repo, tag) = page
        .strip_prefix("https://github.com/")
        .and_then(|p| p.split_once("/releases/tag/"))
        .ok_or("release has no source page")?;
    if !valid_tag(tag) {
        return Err(format!("Zwei {} has an invalid release tag.", rel.version));
    }
    let trusted = nonblank(DEFAULT_REPO).unwrap_or(OFFICIAL_REPO);
    if repo != trusted {
        return Err(format!(
            "Zwei {} builds from {repo}, not {trusted}. If you trust it, run: curl -fsSL https://raw.githubusercontent.com/{repo}/{tag}/site/install.sh | sh -s -- --repo {repo} --tag {tag}",
            rel.version
        ));
    }
    let stage = Stage::in_dir(&std::env::temp_dir())?;
    let script = stage.0.join("install.sh");
    let url = format!("https://raw.githubusercontent.com/{repo}/{tag}/site/install.sh");
    curl(&url, &["-o", &script.to_string_lossy()])
        .map_err(|e| format!("could not download the installer: {e}"))?;
    let dir = match dir {
        Some(dir) => Some(absolute(dir)?),
        None => managed_app().and_then(|app| app.parent().map(Path::to_path_buf)),
    };
    let mut cmd = Command::new("/bin/sh");
    cmd.arg(&script)
        .arg("--non-interactive")
        .args(["--repo", repo, "--tag", tag]);
    if !relaunch {
        cmd.arg("--no-launch");
    }
    if let Some(dir) = dir {
        cmd.arg("--dir").arg(dir);
    }
    let status = cmd
        .status()
        .map_err(|e| format!("could not run the installer: {e}"))?;
    if !status.success() {
        return Err("The update did not finish. See ~/Library/Logs/Zwei/install.log, then run zwei update again.".into());
    }
    Ok(json!({ "version": rel.version, "app": managed_app() }))
}

pub fn install_local(
    paths: &Paths,
    source: &Path,
    dir: Option<PathBuf>,
    launch: bool,
) -> Result<JV, String> {
    if !source.symlink_metadata().is_ok_and(|m| m.is_dir()) {
        return Err("Choose a local Zwei.app bundle.".into());
    }
    let stage = Stage::in_dir(&std::env::temp_dir())?;
    let app = stage.0.join("Zwei.app");
    sh(
        "/usr/bin/ditto",
        &[&source.to_string_lossy(), &app.to_string_lossy()],
    )?;
    install_bundle(paths, &app, zwei_core::VERSION, dir, launch, true)
}

fn install_bundle(
    paths: &Paths,
    new_app: &Path,
    version: &str,
    dir: Option<PathBuf>,
    relaunch: bool,
    local: bool,
) -> Result<JV, String> {
    verify_bundle(new_app, version)?;
    let installed = if dir.is_some() {
        None
    } else if local {
        default_apps(home().as_deref())
            .into_iter()
            .find(|p| bundle_id(p).is_some())
    } else {
        managed_app()
    };
    let target = if let Some(dir) = dir {
        absolute(dir)?.join("Zwei.app")
    } else if let Some(app) = installed {
        app
    } else {
        let sys = PathBuf::from("/Applications");
        let dir = if writable(&sys) {
            sys
        } else {
            home()
                .ok_or("choose an installation directory with --dir")?
                .join("Applications")
        };
        dir.join("Zwei.app")
    };
    let previous = match target.symlink_metadata() {
        Ok(meta) => {
            bundle_id(&target)
                .ok_or_else(|| format!("{} is not Zwei; move it away first", target.display()))?;
            // A damaged install has no trustworthy signer to pin, so it is repaired in place.
            if verify_installed(&target).is_ok() {
                match_signer(&target, new_app, code_details, |p, req| {
                    verify_code(p, req, false)
                })?;
            }
            Some(meta)
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(format!("{}: {e}", target.display())),
    };
    let target_dir = target.parent().ok_or("invalid installation directory")?;
    std::fs::create_dir_all(target_dir).map_err(|e| e.to_string())?;
    if !writable(target_dir) || previous.is_some() && !can_write(&target) {
        return Err(format!(
            "Can't replace {}. Choose another folder with --dir, or fix its permissions.",
            target.display()
        ));
    }
    if local {
        if running(paths) {
            return Err("Quit Zwei, then run the install command again.".into());
        }
    } else {
        quit(paths)?;
    }
    let same_target = match previous {
        Some(meta) => unchanged(&target, &meta),
        None => target
            .symlink_metadata()
            .is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound),
    };
    if !same_target {
        return Err(format!(
            "{} changed during installation; retry the update",
            target.display()
        ));
    }
    swap(new_app, &target)?;
    let cli = link_cli(&target, local);
    if relaunch {
        launch(&target);
    }
    Ok(json!({ "version": version, "app": target, "cli": cli }))
}

/// A name in `bin` that nothing uses yet.
fn trash_name(bin: &Path, stamp: u64) -> PathBuf {
    (0..)
        .map(|n| {
            bin.join(if n == 0 {
                format!("Zwei {stamp}.app")
            } else {
                format!("Zwei {stamp} {n}.app")
            })
        })
        .find(|p| p.symlink_metadata().is_err())
        .unwrap()
}

/// Moves an app to the Trash. Never deletes it.
fn trash(app: &Path, home: Option<&Path>) -> Result<(), String> {
    let fail = |e: String| {
        format!(
            "Could not move {} to the Trash ({e}). Move it there yourself.",
            app.display()
        )
    };
    let bin = home.ok_or("HOME is not set")?.join(".Trash");
    let _ = std::fs::create_dir(&bin);
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    std::fs::rename(app, trash_name(&bin, stamp)).map_err(|e| fail(e.to_string()))
}

fn owned_profile(path: &Path, home: Option<&Path>, xdg: &str, fallback: &str) -> bool {
    let base = std::env::var_os(xdg)
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| home.map(|p| p.join(fallback)));
    if !path.symlink_metadata().is_ok_and(|m| m.is_dir()) {
        return false;
    }
    let Ok(real) = path.canonicalize() else {
        return false;
    };
    if real.parent().is_none()
        || home
            .and_then(|p| p.canonicalize().ok())
            .is_some_and(|h| h.starts_with(&real))
    {
        return false;
    }
    if base.is_some_and(|base| base.join("zwei").canonicalize().is_ok_and(|p| p == real)) {
        return true;
    }
    let (initialized, entries): (bool, &[&str]) = if xdg == "XDG_CONFIG_HOME" {
        let stamped = ["CLAUDE.md", "AGENTS.md"].iter().any(|name| {
            let mut text = String::new();
            std::fs::File::open(path.join(name))
                .and_then(|f| f.take(131_072).read_to_string(&mut text))
                .is_ok()
                && zwei_core::runtime::pristine(&text)
        });
        (
            stamped && path.join("init.lua").is_file(),
            &["init.lua", "AGENTS.md", "CLAUDE.md", "flows", ".luarc.json"],
        )
    } else {
        (
            path.join("types/zwei.lua").is_file() && path.join("types/.options.stamp").is_file(),
            &[
                "types",
                "plugins",
                "state",
                "store",
                "source",
                "packages.lock.json",
                "update-url",
                "update.lock",
                UPDATE_ERROR,
                "zwei.log",
                "zwei.lock",
                "zwei.sock",
            ],
        )
    };
    initialized
        && std::fs::read_dir(path).is_ok_and(|mut items| {
            items.all(|entry| {
                entry.is_ok_and(|e| {
                    e.file_name()
                        .to_str()
                        .is_some_and(|name| entries.contains(&name))
                })
            })
        })
}

pub fn uninstall(paths: &Paths, purge: bool) -> Result<JV, String> {
    let app = managed_app();
    let home = home();
    let copies: Vec<_> = app
        .iter()
        .cloned()
        .chain(
            default_apps(home.as_deref())
                .into_iter()
                .filter(|p| bundle_id(p).is_some()),
        )
        .fold(Vec::new(), |mut all, p| {
            if !all.contains(&p) {
                all.push(p)
            }
            all
        });
    if brew_owns(&copies, &default_apps(home.as_deref()), via_brew()) {
        return Err("Zwei was installed with Homebrew; run `brew uninstall --cask zwei`".into());
    }
    let admitted = copies.clone();
    let links = cli_locations(home.as_deref(), false)
        .into_iter()
        .filter_map(|path| {
            let meta = path.symlink_metadata().ok()?;
            owned_cli(&path, &meta, &admitted).then_some((path, meta))
        })
        .collect::<Vec<_>>();
    if running(paths) {
        let _ = zwei_core::ipc::request(
            paths,
            "eval",
            json!({ "code": "return _zwei_native.host('login.unregister', {})" }),
            Some(Duration::from_secs(3)),
        );
    }
    if !copies.is_empty() || purge {
        quit(paths)?;
    }
    let mut removed = Vec::new();
    let mut retained = Vec::new();
    for app in copies {
        match trash(&app, home.as_deref()) {
            Ok(()) => removed.push(app.to_string_lossy().into_owned()),
            Err(e) => {
                eprintln!("{e}");
                retained.push(app.to_string_lossy().into_owned());
            }
        }
    }
    // The installer keeps its backups, lock and log beside these; leave them to it.
    if let Some(home) = &home {
        for (_, path) in completion_paths(home) {
            if std::fs::remove_file(&path).is_ok() {
                removed.push(path.to_string_lossy().into_owned());
            }
        }
        let cache = home.join("Library/Caches/Zwei/install");
        for leftover in ["source", "target", "probe", "release.json"] {
            let path = cache.join(leftover);
            let gone = if path.is_dir() {
                std::fs::remove_dir_all(&path)
            } else {
                std::fs::remove_file(&path)
            };
            if gone.is_ok() {
                removed.push(path.to_string_lossy().into_owned());
            }
        }
    }
    if purge {
        for (d, xdg, fallback) in [
            (&paths.data, "XDG_DATA_HOME", ".local/share"),
            (&paths.config, "XDG_CONFIG_HOME", ".config"),
        ] {
            if d.symlink_metadata()
                .is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound)
            {
                continue;
            }
            if owned_profile(d, home.as_deref(), xdg, fallback) {
                match trash(d, home.as_deref()) {
                    Ok(()) => removed.push(d.to_string_lossy().into_owned()),
                    Err(e) => {
                        eprintln!("{e}");
                        retained.push(d.to_string_lossy().into_owned());
                    }
                }
            } else {
                eprintln!(
                    "Kept {}. The directory could contain files from another application.",
                    d.display()
                );
                retained.push(d.to_string_lossy().into_owned());
            }
        }
        let _ = sh("defaults", &["delete", BUNDLE_ID]);
    }
    for (path, meta) in links {
        if unchanged(&path, &meta) && std::fs::remove_file(&path).is_ok() {
            removed.push(path.to_string_lossy().into_owned());
        }
    }
    let mut result = json!({ "removed": removed });
    if !retained.is_empty() {
        result["retained"] = json!(retained);
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn portable_purge_requires_a_dedicated_initialized_profile() {
        let stage = Stage::in_dir(&std::env::temp_dir()).unwrap();
        let profile = stage.0.join("portable");
        std::fs::create_dir(&profile).unwrap();
        std::fs::write(profile.join("init.lua"), "-- settings").unwrap();
        let owned = || owned_profile(&profile, Some(&stage.0), "XDG_CONFIG_HOME", ".config");
        assert!(!owned());
        assert!(zwei_core::runtime::write_owned(
            &profile.join("CLAUDE.md"),
            "@AGENTS.md\n"
        ));
        assert!(owned());
        std::fs::write(profile.join("other-project.txt"), "keep").unwrap();
        assert!(!owned());
        assert!(!owned_profile(
            &profile,
            Some(&profile),
            "XDG_CONFIG_HOME",
            ".config"
        ));
    }

    #[test]
    fn cli_link_repairs_only_admitted_targets_and_keeps_adjacent_files() {
        let stage = Stage::in_dir(&std::env::temp_dir()).unwrap();
        let bin = stage.0.join("bin");
        std::fs::create_dir(&bin).unwrap();
        let cli = bin.join("zwei");
        let adjacent = bin.join("zwei.new");
        let app = stage.0.join("Custom.app");
        let helper = app.join(HELPER);
        let old = stage.0.join("Zwei.app");
        let admitted = [old.clone(), app];
        std::fs::write(&adjacent, "adjacent").unwrap();
        std::fs::write(&cli, "foreign").unwrap();
        assert!(!link_cli_at(&cli, &helper, &admitted, true));
        assert_eq!(std::fs::read_to_string(&cli).unwrap(), "foreign");
        std::fs::remove_file(&cli).unwrap();
        std::os::unix::fs::symlink(stage.0.join("Other.app").join(HELPER), &cli).unwrap();
        assert!(!link_cli_at(&cli, &helper, &admitted, true));
        std::fs::remove_file(&cli).unwrap();
        std::os::unix::fs::symlink(Path::new("../Zwei.app").join(HELPER), &cli).unwrap();
        assert!(link_cli_at(&cli, &helper, &admitted, true));
        assert_eq!(std::fs::read_link(&cli).unwrap(), helper);
        assert_eq!(std::fs::read_to_string(adjacent).unwrap(), "adjacent");
        assert!(owned_cli(&cli, &cli.symlink_metadata().unwrap(), &admitted));
        assert!(!owned_cli(&cli, &cli.symlink_metadata().unwrap(), &[]));
        std::fs::remove_file(&cli).unwrap();
        assert!(link_cli_at(&cli, &helper, &admitted, true));
    }

    #[test]
    fn recognizes_only_the_enclosing_helper_path() {
        let app = Path::new("/Applications/Renamed Utility.app");
        assert_eq!(helper_bundle(&app.join(HELPER)), Some(app));
        assert!(helper_bundle(&app.join("Contents/MacOS/Zwei")).is_none());
        assert!(helper_bundle(Path::new("/tmp/target/release/zwei")).is_none());
    }

    #[test]
    fn developer_id_verification_pins_both_apps_and_both_helpers() {
        let previous = Path::new("/previous/Legacy.app");
        let next = Path::new("/staged/Zwei.app");
        let trusted = "TeamIdentifier=ABCDEF1234\n";
        let adhoc = "Signature=adhoc\nTeamIdentifier=not set";
        let checked = std::cell::RefCell::new(Vec::new());
        let verify = |p: &Path, req: &str| {
            assert!(req.contains("anchor apple generic"));
            assert!(req.contains("certificate 1[field.1.2.840.113635.100.6.2.6] exists"));
            assert!(req.contains("certificate leaf[field.1.2.840.113635.100.6.1.13] exists"));
            assert!(req.contains("certificate leaf[subject.OU] = \"ABCDEF1234\""));
            checked.borrow_mut().push(p.to_path_buf());
            Ok(())
        };
        assert!(match_signer(previous, next, |_| Ok(trusted.into()), verify).is_ok());
        assert_eq!(
            *checked.borrow(),
            [
                previous.into(),
                previous.join(HELPER),
                next.into(),
                next.join(HELPER)
            ]
        );
        for path in [previous.join(HELPER), next.to_path_buf(), next.join(HELPER)] {
            let details = |p: &Path| Ok(if p == path { adhoc } else { trusted }.into());
            assert!(match_signer(previous, next, details, verify).is_err());
        }
        assert!(match_signer(
            previous,
            next,
            |_| Ok(trusted.into()),
            |_, _| Err("untrusted".into())
        )
        .is_err());
        assert!(match_signer(
            previous,
            next,
            |_| Ok(adhoc.into()),
            |_, _| panic!("ad-hoc install")
        )
        .is_ok());
        for bad in [
            "TeamIdentifier=not set",
            "Signature=adhoc\nTeamIdentifier=ABCDEF1234",
            "TeamIdentifier=\"injected",
            "TeamIdentifier=ABCDEF1234\nTeamIdentifier=ABCDEF1234",
        ] {
            assert!(signing_team(bad).is_err());
        }
    }

    #[test]
    fn prereleases_sort_before_their_release() {
        assert!(newer("0.1.1", "0.1.0"));
        assert!(newer("1.0.0", "1.0.0-rc1"));
        assert!(!newer("1.0.0-rc1", "1.0.0"));
        assert!(newer("1.0.0-rc2", "1.0.0-rc1"));
        assert!(newer("0.10.0", "0.9.9"));
        assert!(!newer("0.1.0", "0.1.0"));
    }

    #[test]
    fn trims_update_defaults_and_uses_official_repo() {
        assert_eq!(
            default_manifest_url(Some(" \t"), Some("")),
            "https://api.github.com/repos/computatorium/zwei/releases/latest"
        );
        assert_eq!(
            default_manifest_url(Some(" file:///tmp/latest.json\n"), None),
            "file:///tmp/latest.json"
        );
        assert_eq!(
            default_manifest_url(None, Some(" owner/fork ")),
            "https://api.github.com/repos/owner/fork/releases/latest"
        );
    }

    #[test]
    fn requires_archive_and_checksum_for_selected_release() {
        let manifest = "file:///tmp/latest.json";
        let parse = |body: JV| manifest_release(manifest, &body, |_| panic!("unexpected fetch"));
        let release =
            parse(json!({"version": " v0.1.0 ", "url": "archive.tar.gz ", "sha256": " abc "}))
                .unwrap();
        assert_eq!(release.version, "0.1.0");
        assert!(
            matches!(&release.asset, ReleaseAsset::Archive { url, sha256 }
            if url == "file:///tmp/archive.tar.gz" && sha256 == "abc")
        );
        let missing_arch = json!({
            "version": "0.1.0", "url": "legacy.tar.gz", "sha256": "abc",
            "assets": {"other": {"url": "other.tar.gz", "sha256": "abc"}}
        });
        let why = |body| parse(body).unwrap().unavailable().unwrap().to_string();
        assert!(why(missing_arch).contains(arch()));
        let missing_url =
            json!({"version": "0.1.0", "assets": {(arch()): {"url": " ", "sha256": "abc"}}});
        assert!(why(missing_url).contains("no archive"));
        let missing_sha =
            json!({"version": "0.1.0", "assets": {(arch()): {"url": "archive.tar.gz"}}});
        assert!(why(missing_sha).contains("no SHA-256 checksum"));
        assert!(release.unavailable().is_none());
    }

    #[test]
    fn keeps_github_asset_and_checksum_format() {
        let name = format!("Zwei-0.1.0-macos-{}.tar.gz", arch());
        let mut body = json!({"tag_name": "v0.1.0", "body": "notes", "assets": [
            {"name": name, "browser_download_url": "file:///tmp/app.tar.gz"},
            {"name": format!("{name}.sha256"), "browser_download_url": "file:///tmp/app.tar.gz.sha256"}
        ]});
        let parse = |body: &JV| {
            manifest_release("https://example.test/latest", body, |url| {
                assert_eq!(url, "file:///tmp/app.tar.gz.sha256");
                Ok("abc  app.tar.gz\n".into())
            })
        };
        let release = parse(&body).unwrap();
        assert_eq!(release.version, "0.1.0");
        assert!(
            matches!(&release.asset, ReleaseAsset::Archive { url, sha256 }
            if url == "file:///tmp/app.tar.gz" && sha256 == "abc")
        );
        body["assets"].as_array_mut().unwrap().pop();
        assert!(parse(&body)
            .unwrap()
            .unavailable()
            .unwrap()
            .contains("no SHA-256 checksum"));
        body["assets"] = json!([{"name": "Zwei-0.1.0-macos-other.tar.gz", "browser_download_url": "file:///tmp/o"}]);
        assert!(parse(&body)
            .unwrap()
            .unavailable()
            .unwrap()
            .contains("no archive"));
        body["html_url"] = json!("https://github.com/computatorium/zwei/releases/tag/v0.1.0");
        let built = parse(&body).unwrap();
        assert_eq!(built.source_url(), body["html_url"].as_str());
        assert!(built.unavailable().is_none());
    }

    #[test]
    fn handles_source_only_site_and_github_releases_without_a_download() {
        let page = "https://github.com/computatorium/zwei/releases/tag/v0.1.0";
        for body in [
            json!({"version": "0.1.0", "source": page, "notes": "Build from source"}),
            json!({"tag_name": "v0.1.0", "html_url": page, "assets": [], "body": "Build from source"}),
        ] {
            let release = manifest_release("file:///tmp/latest.json", &body, |_| {
                panic!("unexpected fetch")
            })
            .unwrap();
            assert_eq!(release.version, "0.1.0");
            assert_eq!(release.notes, "Build from source");
            assert_eq!(release.source_url(), Some(page));
        }
        let fork = json!("https://github.com/another-owner/another.repo/releases/tag/v0.1.0");
        assert_eq!(source_page(&fork, "0.1.0"), fork.as_str());
        assert!(source_page(&fork, "0.2.0").is_none());
        assert!(source_page(
            &json!("https://github.com.invalid/example/zwei/releases/tag/v0.1.0"),
            "0.1.0"
        )
        .is_none());
        assert!(source_page(
            &json!("https://github.com/example/zwei/releases/tag/v0.\u{001b}1.0"),
            "0.\u{001b}1.0"
        )
        .is_none());
    }

    fn test_header(cpu: u32, subtype: u32, filetype: u32) -> [u8; 32] {
        let mut bytes = [0; 32];
        for (i, n) in [0xfeed_facf, cpu, subtype, filetype]
            .into_iter()
            .enumerate()
        {
            bytes[i * 4..i * 4 + 4].copy_from_slice(&n.to_le_bytes());
        }
        bytes
    }

    #[test]
    fn requires_executable_architecture_in_thin_and_universal_binaries() {
        let stage = Stage::in_dir(&std::env::temp_dir()).unwrap();
        let path = stage.0.join("binary");
        let (cpu, subtype, other, other_subtype) = if arch() == "arm64" {
            (0x0100_000c, 0, 0x0100_0007, 3)
        } else {
            (0x0100_0007, 3, 0x0100_000c, 0)
        };
        let executable = test_header(cpu, subtype, 2);
        for (bytes, expected) in [
            (executable, true),
            (test_header(other, other_subtype, 2), false),
            (test_header(cpu, subtype, 6), false),
        ] {
            std::fs::write(&path, bytes).unwrap();
            assert_eq!(macho_executable(&path, arch()).unwrap(), expected);
        }
        assert!(verify_executable(&path, "fixture").is_err());
        std::fs::write(&path, executable).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert!(verify_executable(&path, "fixture").is_ok());

        let mut universal = Vec::new();
        for n in [
            0xcafe_babeu32,
            2,
            other,
            other_subtype,
            48,
            32,
            0,
            cpu,
            subtype,
            80,
            32,
            0,
        ] {
            universal.extend_from_slice(&n.to_be_bytes());
        }
        universal.extend_from_slice(&test_header(other, other_subtype, 2));
        universal.extend_from_slice(&executable);
        std::fs::write(&path, &universal).unwrap();
        assert!(macho_executable(&path, arch()).unwrap());
        universal.truncate(88);
        std::fs::write(&path, &universal).unwrap();
        assert!(!macho_executable(&path, arch()).unwrap());
    }

    #[test]
    fn install_script_agrees_with_this_installer() {
        let script = include_str!("../../../site/install.sh");
        for line in [
            format!("repo='{OFFICIAL_REPO}'"),
            format!("bundle_id='{BUNDLE_ID}'"),
            format!("\"$bundle_id\"|{LEGACY_BUNDLE_ID})"),
            "rm -rf \"$cache/source\" \"$cache/target\" \"$cache/probe\" \"$cache/release.json\""
                .into(),
            "[ -d /opt/homebrew/Caskroom/zwei ] || [ -d /usr/local/Caskroom/zwei ]".into(),
        ] {
            assert!(script.contains(&line), "site/install.sh lacks {line}");
        }
    }

    #[test]
    fn release_tags_follow_the_install_script() {
        for tag in ["v0.1.1", "v1.2.3-rc.1", "v10.0.0-beta-2"] {
            assert!(valid_tag(tag), "{tag}");
        }
        for tag in [
            "0.1.1",
            "v1.2",
            "v1.2.3-",
            "v1.2.3+build",
            "v1.2.3.4",
            "v1..3",
            "v1.2.3-rc_1",
            "V1.2.3",
        ] {
            assert!(!valid_tag(tag), "{tag}");
        }
        assert!(
            source_page(&json!("https://github.com/o/r/releases/tag/0.1.0"), "0.1.0").is_none()
        );
    }

    #[test]
    fn homebrew_keeps_its_own_copy() {
        let defaults = default_apps(Some(Path::new("/Users/x")));
        let other = PathBuf::from("/Volumes/Work/Zwei.app");
        assert!(brew_owns(
            &[other.clone(), defaults[0].clone()],
            &defaults,
            true
        ));
        assert!(!brew_owns(std::slice::from_ref(&other), &defaults, true));
        assert!(!brew_owns(&[defaults[0].clone(), other], &defaults, false));
    }

    #[test]
    fn trash_names_never_collide() {
        let stage = Stage::in_dir(&std::env::temp_dir()).unwrap();
        let first = trash_name(&stage.0, 7);
        std::fs::create_dir(&first).unwrap();
        let second = trash_name(&stage.0, 7);
        assert_ne!(first, second);
        std::fs::write(&second, "").unwrap();
        assert!(![first, second].contains(&trash_name(&stage.0, 7)));
    }

    #[test]
    fn trash_keeps_the_app_when_it_cannot_move_it() {
        let stage = Stage::in_dir(&std::env::temp_dir()).unwrap();
        let app = stage.0.join("Zwei.app");
        std::fs::create_dir(&app).unwrap();
        std::fs::write(stage.0.join(".Trash"), "not a folder").unwrap();
        assert!(trash(&app, Some(&stage.0)).is_err());
        assert!(app.is_dir());
        std::fs::remove_file(stage.0.join(".Trash")).unwrap();
        trash(&app, Some(&stage.0)).unwrap();
        assert!(!app.exists());
        assert_eq!(
            std::fs::read_dir(stage.0.join(".Trash")).unwrap().count(),
            1
        );
    }

    #[test]
    fn swap_exchanges_in_one_step() {
        let stage = Stage::in_dir(&std::env::temp_dir()).unwrap();
        let target = stage.0.join("Zwei.app");
        for (dir, marker) in [(&target, "old"), (&stage.0.join("new.app"), "new")] {
            std::fs::create_dir(dir).unwrap();
            std::fs::write(dir.join("marker"), marker).unwrap();
        }
        swap(&stage.0.join("new.app"), &target).unwrap();
        assert_eq!(
            std::fs::read_to_string(target.join("marker")).unwrap(),
            "new"
        );
        assert_eq!(std::fs::read_dir(&stage.0).unwrap().count(), 1);
    }

    #[test]
    fn update_lock_is_exclusive() {
        let stage = Stage::in_dir(&std::env::temp_dir()).unwrap();
        let path = stage.0.join("update.lock");
        let held = lock(&path).unwrap();
        assert!(lock(&path).is_err());
        drop(held);
        assert!(lock(&path).is_ok());
    }

    #[test]
    fn swap_restores_previous_app_if_replacement_rename_fails() {
        let stage = Stage::in_dir(&std::env::temp_dir()).unwrap();
        let target = stage.0.join("Zwei.app");
        let first = stage.0.join("first.app");
        std::fs::create_dir(&first).unwrap();
        std::fs::write(first.join("marker"), "previous").unwrap();
        swap(&first, &target).unwrap();
        let nested = target.join("new.app");
        std::fs::create_dir(&nested).unwrap();
        assert!(swap(&nested, &target).is_err());
        assert_eq!(
            std::fs::read_to_string(target.join("marker")).unwrap(),
            "previous"
        );
        assert!(nested.is_dir());
        assert_eq!(std::fs::read_dir(&stage.0).unwrap().count(), 1);
    }
}
