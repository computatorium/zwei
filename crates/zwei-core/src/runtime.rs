//! The embedded Lua runtime: module loading, builtin package discovery and
//! the editor support files written next to the user's config.
use crate::paths::Paths;
use mlua::{Function, Lua, Table, Value as LV};
use std::borrow::Cow;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

mod embedded {
    include!(concat!(env!("OUT_DIR"), "/embedded.rs"));
}

pub use embedded::EDITORS;

mod agents;
pub use agents::{
    entries, guide, llms, pristine, runtime_files, search, type_files, write_owned, Entry,
};

/// Contents of a runtime file. `ZWEI_RUNTIME=/path/to/lua` loads from disk
/// instead, for working on the runtime without rebuilding.
pub fn file(rel: &str) -> Option<Cow<'static, str>> {
    source_file(runtime_root().as_deref(), rel)
}

fn runtime_root() -> Option<PathBuf> {
    std::env::var_os("ZWEI_RUNTIME").map(PathBuf::from)
}

fn source_file(root: Option<&Path>, rel: &str) -> Option<Cow<'static, str>> {
    let inside = Path::new(rel)
        .components()
        .all(|c| matches!(c, std::path::Component::Normal(_)));
    if let Some(root) = root.filter(|_| inside) {
        if let Ok(s) = std::fs::read_to_string(root.join(rel)) {
            return Some(Cow::Owned(s));
        }
    }
    embedded::FILES
        .iter()
        .find(|(n, _)| *n == rel)
        .map(|(_, s)| Cow::Borrowed(*s))
}

enum Module {
    Source(Cow<'static, str>),
    Bytecode(&'static [u8]),
}

fn module_file(name: &str) -> Option<(String, Module)> {
    if name != "zwei" && !name.starts_with("zwei.") {
        return None;
    }
    let base = name.replace('.', "/");
    let root = runtime_root();
    for rel in [format!("{base}.lua"), format!("{base}/init.lua")] {
        if root.is_none() {
            if let Some((_, b)) = embedded::BYTECODE.iter().find(|(n, _)| *n == rel) {
                return Some((rel, Module::Bytecode(b)));
            }
        }
        if let Some(src) = source_file(root.as_deref(), &rel) {
            return Some((rel, Module::Source(src)));
        }
    }
    None
}

fn compile(lua: &Lua, rel: &str, m: Module) -> mlua::Result<Function> {
    let name = format!("@{rel}");
    match m {
        Module::Bytecode(b) => match lua.load(b).set_name(&name).into_function() {
            Ok(f) => Ok(f),
            Err(_) => compile(lua, rel, Module::Source(file(rel).unwrap_or_default())),
        },
        Module::Source(src) => lua.load(src.as_ref()).set_name(name).into_function(),
    }
}

/// Effective source files of builtin package `name`, relative to its folder.
pub fn package_files(name: &str) -> Vec<(String, String)> {
    package_files_in(runtime_root().as_deref(), name)
}

fn package_files_in(root: Option<&Path>, name: &str) -> Vec<(String, String)> {
    if name.is_empty() || name == "." || name.contains('/') || name.contains("..") {
        return Vec::new();
    }
    let dir = format!("zwei/builtin/{name}/");
    let mut files: BTreeMap<_, _> = embedded::FILES
        .iter()
        .filter_map(|(n, s)| Some((n.strip_prefix(&dir)?.to_string(), s.to_string())))
        .collect();
    if let Some(root) = root {
        overlay_files(&root.join(dir), "", &mut files);
    }
    // The module searcher tries the flat file before the directory entry point.
    if let Some(src) = source_file(root, &format!("zwei/builtin/{name}.lua")) {
        files.insert("init.lua".into(), src.into_owned());
    }
    if !files.contains_key("init.lua") {
        return Vec::new();
    }
    files.into_iter().collect()
}

fn overlay_files(dir: &Path, prefix: &str, files: &mut BTreeMap<String, String>) {
    let mut names = Vec::new();
    walk(dir, prefix, &mut names);
    for rel in names {
        if let Ok(src) = std::fs::read_to_string(dir.join(&rel[prefix.len()..])) {
            files.insert(rel, src);
        }
    }
}

/// Runtime files under `dir`, named `prefix` + their path below it.
fn walk(dir: &Path, prefix: &str, out: &mut Vec<String>) {
    for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str() else { continue };
        let rel = format!("{prefix}{name}");
        let path = entry.path();
        if entry.file_type().is_ok_and(|ty| ty.is_dir()) {
            walk(&path, &format!("{rel}/"), out);
        } else if matches!(
            path.extension().and_then(|ext| ext.to_str()),
            Some("lua" | "json" | "md" | "js")
        ) && path.is_file()
        {
            out.push(rel);
        }
    }
}

/// Runtime file names starting with `prefix`, including files added under `ZWEI_RUNTIME`.
pub fn list(prefix: &str) -> Vec<String> {
    list_in(runtime_root().as_deref(), prefix)
}

fn list_in(root: Option<&Path>, prefix: &str) -> Vec<String> {
    let mut out: Vec<String> = embedded::FILES
        .iter()
        .map(|(n, _)| n.to_string())
        .filter(|n| n.starts_with(prefix))
        .collect();
    let dir = &prefix[..prefix.rfind('/').map_or(0, |i| i + 1)];
    let inside = Path::new(dir)
        .components()
        .all(|c| matches!(c, std::path::Component::Normal(_)));
    if let Some(root) = root.filter(|_| inside) {
        let mut disk = Vec::new();
        walk(&root.join(dir), dir, &mut disk);
        out.extend(disk.into_iter().filter(|n| n.starts_with(prefix)));
    }
    out.sort();
    out.dedup();
    out
}

/// Writes a read-only copy of runtime source, creating parent folders; unchanged files are left alone.
pub fn write_readonly(path: &Path, text: &str) -> std::io::Result<bool> {
    use std::os::unix::fs::PermissionsExt;
    if std::fs::read_to_string(path).is_ok_and(|t| t == text) {
        return Ok(false);
    }
    if let Some(d) = path.parent() {
        std::fs::create_dir_all(d)?;
    }
    let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o644));
    std::fs::write(path, text)?;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o444))?;
    Ok(true)
}

pub fn builtin_packages() -> Vec<String> {
    builtin_packages_in(runtime_root().as_deref())
}

fn builtin_packages_in(root: Option<&Path>) -> Vec<String> {
    let mut out: Vec<String> = embedded::FILES
        .iter()
        .filter_map(|(n, _)| n.strip_prefix("zwei/builtin/"))
        .filter_map(|rest| match rest.split_once('/') {
            Some((dir, "init.lua")) => Some(dir.to_string()),
            Some(_) => None,
            None => rest.strip_suffix(".lua").map(String::from),
        })
        .collect();
    if let Some(root) = root {
        for entry in std::fs::read_dir(root.join("zwei/builtin"))
            .into_iter()
            .flatten()
            .flatten()
        {
            let path = entry.path();
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            let (name, init) = if path.is_dir() {
                (name, path.join("init.lua"))
            } else if let Some(name) = name.strip_suffix(".lua") {
                (name, path)
            } else {
                continue;
            };
            if !name.is_empty()
                && !name.contains('.')
                && init.is_file()
                && std::fs::read_to_string(init).is_ok()
            {
                out.push(name.to_string());
            }
        }
    }
    out.sort();
    out.dedup();
    out
}

pub fn install(lua: &Lua, paths: &Paths) -> mlua::Result<()> {
    let package: Table = lua.globals().get("package")?;
    let searchers: Table = package.get("searchers")?;
    let searcher = lua.create_function(|lua, name: String| match module_file(&name) {
        Some((rel, m)) => {
            let f = compile(lua, &rel, m)?;
            Ok((LV::Function(f), LV::String(lua.create_string(&rel)?)))
        }
        None => Ok((
            LV::String(lua.create_string(format!("no embedded module '{name}'"))?),
            LV::Nil,
        )),
    })?;
    searchers.raw_insert(2, searcher)?;
    let mut path = String::new();
    for dir in [&paths.config, &paths.plugins] {
        let d = dir.to_string_lossy();
        path.push_str(&format!("{d}/?.lua;{d}/?/init.lua;"));
    }
    let old: String = package.get("path")?;
    package.set("path", path + &old)?;
    Ok(())
}

fn write_if_changed(path: &Path, content: &str) -> std::io::Result<()> {
    if std::fs::read_to_string(path).ok().as_deref() != Some(content) {
        crate::writer::atomic(path, content.as_bytes())?;
    }
    Ok(())
}

fn stamp_file(paths: &Paths) -> std::path::PathBuf {
    paths.types.join(".options.stamp")
}

/// Hash of everything written by `write_types`: the version, embedded types, the guide, the paths and `options`.
fn full_stamp(paths: &Paths, options: u64) -> String {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    (
        crate::VERSION,
        options,
        &paths.types,
        &paths.config,
        &paths.data,
    )
        .hash(&mut h);
    embedded::FILES
        .iter()
        .filter(|(n, _)| n.starts_with("types/"))
        .for_each(|f| f.hash(&mut h));
    guide().hash(&mut h);
    format!("{:016x}", h.finish())
}

/// Whether the types, guide and editor files on disk are current for option stamp `stamp`.
pub fn types_current(paths: &Paths, stamp: u64) -> bool {
    ["options.lua", "llms.txt", "zwei.lua"]
        .iter()
        .all(|f| paths.types.join(f).exists())
        && (guide().is_empty() || paths.config.join("AGENTS.md").exists())
        && std::fs::read_to_string(stamp_file(paths)).ok() == Some(full_stamp(paths, stamp))
}

/// Put the LuaLS type definitions on disk and point the config dir at them.
pub fn materialize(paths: &Paths, generated_options: &str) {
    write_types(paths, Some(generated_options), None);
}

/// `materialize` off the main thread; the stamp is saved once the generated options are written.
pub fn materialize_bg(paths: &Paths, generated_options: Option<String>, stamp: u64) {
    let paths = paths.clone();
    crate::writer::submit(Box::new(move || {
        write_types(&paths, generated_options.as_deref(), Some(stamp))
    }));
}

fn write_types(paths: &Paths, generated_options: Option<&str>, stamp: Option<u64>) {
    for (name, src) in embedded::FILES {
        if let Some(rel) = name.strip_prefix("types/") {
            let _ = write_if_changed(&paths.types.join(rel), src);
        }
    }
    if let Some(g) = generated_options.filter(|g| !g.is_empty()) {
        let written = write_if_changed(&paths.types.join("options.lua"), g).is_ok();
        match stamp.filter(|_| written) {
            Some(s) => {
                agents::materialize(paths);
                write_luarc(paths, &paths.config);
                _ = crate::writer::atomic(&stamp_file(paths), full_stamp(paths, s).as_bytes());
                return;
            }
            None => _ = std::fs::remove_file(stamp_file(paths)),
        }
    }
    agents::materialize(paths);
    write_luarc(paths, &paths.config);
}

/// `.luarc.json` is read by lua-language-server in every editor.
pub fn write_luarc(paths: &Paths, dir: &Path) {
    let _ = editor_luarc(paths, dir);
}

pub fn editor_luarc(paths: &Paths, dir: &Path) -> std::io::Result<std::path::PathBuf> {
    let target = dir.join(".luarc.json");
    let jsonc = dir.join(".luarc.jsonc");
    if jsonc.symlink_metadata().is_ok() && !target.exists() {
        return Ok(jsonc);
    }
    let mut rc = serde_json::json!({
        "$schema": "https://raw.githubusercontent.com/LuaLS/vscode-lua/master/setting/schema.json",
        "runtime.version": "Lua 5.4",
        "workspace.library": [paths.types.to_string_lossy()],
        "workspace.checkThirdParty": false,
        "diagnostics.globals": ["zwei"],
        "completion.callSnippet": "Replace",
        "hint.enable": true,
    });
    let legacy = serde_json::to_string_pretty(&rc).unwrap() + "\n";
    let replace = match std::fs::read_to_string(&target) {
        Ok(old) if old == legacy && !std::fs::symlink_metadata(&target)?.is_symlink() => true,
        Ok(_) => return Ok(target),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => false,
        Err(e) => return Err(e),
    };
    let types = std::path::absolute(&paths.types)?;
    let source = std::path::absolute(paths.data.join("source"))?;
    let workspace = std::path::absolute(dir)?;
    rc["workspace.library"] = if workspace == source {
        serde_json::json!([types])
    } else {
        serde_json::json!([types, source])
    };
    let text = serde_json::to_string_pretty(&rc).unwrap() + "\n";
    if replace {
        crate::writer::atomic(&target, text.as_bytes())?;
    } else {
        use std::io::Write;
        std::fs::create_dir_all(dir)?;
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&target)
        {
            Ok(mut f) => f.write_all(text.as_bytes())?,
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e),
        }
    }
    Ok(target)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn runtime_override_discovers_builtins_and_merges_source_files() {
        let root = std::env::temp_dir().join(format!("zwei-runtime-test-{}", std::process::id()));
        let builtin = root.join("zwei/builtin");
        for (name, src) in [
            ("files/init.lua", "return 'override'"),
            ("files/nested/extra.lua", "return 'extra'"),
            ("runtimeprobe/init.lua", "return 'directory'"),
            ("runtimeprobe.lua", "return 'flat'"),
            ("noentry/helper.lua", "return 'helper'"),
        ] {
            let path = builtin.join(name);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, src).unwrap();
        }

        let embedded = builtin_packages_in(None);
        let packages = builtin_packages_in(Some(&root));
        assert!(packages.windows(2).all(|pair| pair[0] < pair[1]));
        assert!(embedded.iter().all(|name| packages.contains(name)));
        assert_eq!(packages.len(), embedded.len() + 1);
        assert!(packages.iter().any(|name| name == "runtimeprobe"));
        let files = |name| {
            package_files_in(Some(&root), name)
                .into_iter()
                .collect::<BTreeMap<_, _>>()
        };
        let merged = files("files");
        assert_eq!(merged["init.lua"], "return 'override'");
        assert_eq!(merged["nested/extra.lua"], "return 'extra'");
        assert_eq!(
            merged["browse.lua"],
            source_file(None, "zwei/builtin/files/browse.lua").unwrap()
        );
        assert_eq!(files("runtimeprobe")["init.lua"], "return 'flat'");
        let listed = list_in(Some(&root), "zwei/builtin/files/");
        assert!(listed.contains(&"zwei/builtin/files/nested/extra.lua".into()));
        assert!(listed.contains(&"zwei/builtin/files/browse.lua".into()));
        assert!(files("noentry").is_empty());
        std::fs::remove_file(builtin.join("runtimeprobe.lua")).unwrap();
        assert!(builtin_packages_in(Some(&root)).contains(&"runtimeprobe".into()));
        assert_eq!(files("runtimeprobe")["init.lua"], "return 'directory'");
        std::fs::remove_dir_all(root).unwrap();
    }
}
