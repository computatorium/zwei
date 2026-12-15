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
    entries, guide, llms, pristine, runtime_files, search, type_entries, type_files, write_owned,
    Entry,
};

fn lookup<T: Copy>(files: &[(&str, T)], rel: &str) -> Option<T> {
    let i = files.binary_search_by(|(n, _)| n.cmp(&rel)).ok()?;
    Some(files[i].1)
}

fn files(prefix: &str) -> impl Iterator<Item = (&'static str, &'static str)> + '_ {
    let start = embedded::FILES.partition_point(|(n, _)| *n < prefix);
    embedded::FILES[start..]
        .iter()
        .copied()
        .take_while(move |(n, _)| n.starts_with(prefix))
}

fn type_sources() -> impl Iterator<Item = (&'static str, &'static str)> {
    files("types/").map(|(n, s)| (&n["types/".len()..], s))
}

/// Contents of a runtime file. `ZWEI_RUNTIME=/path/to/lua` loads from disk
/// instead, for working on the runtime without rebuilding.
pub fn file(rel: &str) -> Option<Cow<'static, str>> {
    source_file(runtime_root().as_deref(), rel)
}

fn runtime_root() -> Option<PathBuf> {
    std::env::var_os("ZWEI_RUNTIME").map(PathBuf::from)
}

fn source_file(root: Option<&Path>, rel: &str) -> Option<Cow<'static, str>> {
    if let Some(root) = root.filter(|_| {
        Path::new(rel)
            .components()
            .all(|c| matches!(c, std::path::Component::Normal(_)))
    }) {
        if let Ok(s) = std::fs::read_to_string(root.join(rel)) {
            return Some(Cow::Owned(s));
        }
    }
    lookup(embedded::FILES, rel).map(Cow::Borrowed)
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
            if let Some(b) = lookup(embedded::BYTECODE, &rel) {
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
    let mut files: BTreeMap<_, _> = files(&dir)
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
    let mut out: Vec<String> = files(prefix).map(|(n, _)| n.to_string()).collect();
    let dir = &prefix[..prefix.rfind('/').map_or(0, |i| i + 1)];
    let inside = Path::new(dir)
        .components()
        .all(|c| matches!(c, std::path::Component::Normal(_)));
    if let Some(root) = root.filter(|_| inside) {
        let mut disk = Vec::new();
        walk(&root.join(dir), dir, &mut disk);
        out.extend(disk.into_iter().filter(|n| n.starts_with(prefix)));
        out.sort_unstable();
        out.dedup();
    }
    out
}

/// Writes a read-only copy of runtime source, creating parent folders; unchanged files are left alone.
pub fn write_readonly(path: &Path, text: &str) -> std::io::Result<bool> {
    use std::io::Write;
    if !path.is_symlink() && std::fs::read_to_string(path).is_ok_and(|t| t == text) {
        return Ok(false);
    }
    crate::writer::replace(path, 0o444, |f| f.write_all(text.as_bytes()))?;
    Ok(true)
}

pub fn builtin_packages() -> Vec<String> {
    builtin_packages_in(runtime_root().as_deref())
}

fn builtin_packages_in(root: Option<&Path>) -> Vec<String> {
    let mut out: Vec<String> = files("zwei/builtin/")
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

fn stamp_matches(path: &Path, stamp: &str) -> bool {
    std::fs::read_to_string(path).is_ok_and(|s| s == stamp)
}

fn static_stamp(paths: &Paths) -> String {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    (
        embedded::TYPES_STAMP,
        &paths.types,
        &paths.config,
        &paths.data,
    )
        .hash(&mut h);
    format!("{:016x}", h.finish())
}

fn static_current(paths: &Paths, stamp_path: &Path, stamp: &str) -> bool {
    stamp_matches(stamp_path, stamp)
        && paths.types.join("llms.txt").is_file()
        && type_sources().all(|(n, _)| paths.types.join(n).is_file())
        && (guide().is_empty()
            || ["AGENTS.md", "CLAUDE.md"]
                .iter()
                .all(|n| paths.config.join(n).is_file()))
        && [".luarc.json", ".luarc.jsonc"]
            .iter()
            .any(|n| paths.config.join(n).is_file())
}

/// Only the options need Lua. The writer checks static files independently.
pub fn types_current(paths: &Paths, stamp: u64) -> bool {
    runtime_root().is_none()
        && stamp_matches(
            &paths.types.join(".options.stamp"),
            &format!("{stamp:016x}"),
        )
        && paths.types.join("options.lua").is_file()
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
    let force = stamp.is_none();
    let options_stamp = paths.types.join(".options.stamp");
    if let Some(g) = generated_options.filter(|g| !g.is_empty()) {
        let out = paths.types.join("options.lua");
        if let Some(s) = stamp.filter(|_| runtime_root().is_none()) {
            let s = format!("{s:016x}");
            if !stamp_matches(&options_stamp, &s) || !out.is_file() {
                _ = std::fs::remove_file(&options_stamp);
                if write_if_changed(&out, g).is_ok() {
                    _ = write_if_changed(&options_stamp, &s);
                }
            }
        } else {
            _ = std::fs::remove_file(&options_stamp);
            _ = write_if_changed(&out, g);
        }
    }
    let path = paths.types.join(".runtime.stamp");
    let stamp = static_stamp(paths);
    if !force && static_current(paths, &path, &stamp) {
        return;
    }
    let mut ok = true;
    for (name, src) in type_sources() {
        ok &= write_if_changed(&paths.types.join(name), src).is_ok();
    }
    ok &= agents::materialize(paths).is_ok();
    ok &= editor_luarc(paths, &paths.config).is_ok();
    if ok {
        _ = write_if_changed(&path, &stamp);
    }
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
    use std::fs;
    use std::os::unix::fs::symlink;

    #[test]
    fn generated_source_never_changes_linked_files() -> std::io::Result<()> {
        let dir = crate::writer::temp_dir(&std::env::temp_dir())?;
        let target = dir.join("target");
        let link = dir.join("source");
        fs::write(&target, "original")?;
        symlink(&target, &link)?;
        for _ in 0..2 {
            assert!(write_readonly(&link, "new")?);
            assert!(fs::metadata(&link)?.permissions().readonly());
            assert!(!write_readonly(&link, "new")?);
            assert_eq!(fs::read_to_string(&target)?, "original");
            assert!(!fs::metadata(&target)?.permissions().readonly());
            fs::remove_file(&link)?;
            fs::hard_link(&target, &link)?;
        }
        fs::remove_dir_all(dir)
    }
}
