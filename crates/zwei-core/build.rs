//! Embed the Lua runtime (library, builtin packages, type definitions) so the
//! app and the CLI are each a single self-contained binary.
use std::fmt::Write as _;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::path::Path;

fn walk(dir: &Path, root: &Path, out: &mut Vec<(String, String)>) {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
    for p in rd.flatten().map(|e| e.path()) {
        let Ok(kind) = p.symlink_metadata().map(|meta| meta.file_type()) else {
            continue;
        };
        if kind.is_dir() {
            walk(&p, root, out);
        } else if kind.is_file()
            && matches!(
                p.extension().and_then(|e| e.to_str()),
                Some("lua" | "json" | "md" | "js")
            )
        {
            let rel = p
                .strip_prefix(root)
                .unwrap()
                .to_string_lossy()
                .replace('\\', "/");
            out.push((
                rel,
                p.canonicalize().unwrap().to_string_lossy().into_owned(),
            ));
        }
    }
}

/// Precompile runtime modules so boot loads bytecode instead of parsing.
fn compile(files: &[(String, String)], out: &Path, code: &mut String) {
    let lua = mlua::Lua::new();
    let dir = out.join("bytecode");
    writeln!(code, "pub static BYTECODE: &[(&str, &[u8])] = &[").unwrap();
    for (rel, abs) in files {
        if !rel.starts_with("zwei/") || !rel.ends_with(".lua") || rel == "zwei/template.lua" {
            continue;
        }
        let src = std::fs::read_to_string(abs).unwrap_or_else(|e| panic!("{rel}: {e}"));
        let f = lua
            .load(&src)
            .set_name(format!("@{rel}"))
            .into_function()
            .unwrap_or_else(|e| panic!("{rel} does not compile: {e}"));
        let path = dir.join(rel);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, f.dump(false)).unwrap();
        writeln!(
            code,
            "    ({rel:?}, include_bytes!({:?})),",
            path.display().to_string()
        )
        .unwrap();
    }
    writeln!(code, "];").unwrap();
}

fn main() {
    let manifest = std::env::var("CARGO_MANIFEST_DIR").unwrap();
    let out = Path::new(&std::env::var("OUT_DIR").unwrap()).to_path_buf();
    let mut code = String::new();
    let mut stamp = DefaultHasher::new();
    for path in ["src/runtime.rs", "src/runtime/agents.rs"] {
        println!("cargo:rerun-if-changed={path}");
        std::fs::read(path).unwrap().hash(&mut stamp);
    }
    for (name, sub) in [("FILES", "lua"), ("EDITORS", "editors")] {
        let root = Path::new(&manifest).join("../..").join(sub);
        println!("cargo:rerun-if-changed={}", root.display());
        let mut files = Vec::new();
        walk(&root, &root, &mut files);
        files.sort_unstable_by(|a, b| a.0.cmp(&b.0));
        writeln!(code, "pub static {name}: &[(&str, &str)] = &[").unwrap();
        for (rel, abs) in &files {
            writeln!(code, "    ({rel:?}, include_str!({abs:?})),").unwrap();
            if (name == "FILES" && rel.starts_with("types/"))
                || (name == "EDITORS" && rel == "claude/AGENTS.md")
            {
                rel.hash(&mut stamp);
                std::fs::read(abs).unwrap().hash(&mut stamp);
            }
        }
        writeln!(code, "];").unwrap();
        if name == "FILES" {
            compile(&files, &out, &mut code);
        }
    }
    writeln!(code, "pub const TYPES_STAMP: u64 = {};", stamp.finish()).unwrap();
    std::fs::write(out.join("embedded.rs"), code).unwrap();
}
