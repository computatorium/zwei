use std::{fs, path::PathBuf, process::Command};
use zwei_core::Core;

struct Scratch(PathBuf);
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// The Spotlight path (used before the index is ready) scopes folders the way the index does: ignoring case.
#[test]
fn cold_search_scopes_ignore_case() {
    let temp = Command::new("/usr/bin/mktemp").arg("-d").output().unwrap();
    let root = Scratch(
        PathBuf::from(std::str::from_utf8(&temp.stdout).unwrap().trim())
            .canonicalize()
            .unwrap(),
    );
    fs::create_dir_all(root.0.join("config")).unwrap();
    std::env::set_var("ZWEI_CONFIG_DIR", root.0.join("config"));
    std::env::set_var("ZWEI_DATA_DIR", root.0.join("data"));
    std::env::set_var("HOME", &root.0);
    let docs = root.0.join("Files/Work");
    fs::create_dir_all(&docs).unwrap();
    fs::write(docs.join("Report.txt"), "x").unwrap();
    let core = Core::new(None);
    core.boot();
    let lua = core.lua();
    let base = root.0.join("Files").to_string_lossy().into_owned();
    lua.globals().set("base", base.as_str()).unwrap();
    for within in [
        format!("{base}/WORK"),
        format!("{}/WORK", base.to_uppercase()),
        format!("{base}/work/"),
    ] {
        lua.globals().set("within", within.as_str()).unwrap();
        let (dirs, hits): (String, String) = lua
            .load(
                r#"
                local scan = require "zwei.builtin.files.scan"
                local a = { roots = { base }, within = scan.absolute(within), skip = {}, hidden = false, depth = 8 }
                local where = scan.work(a)
                a.paths, a.text, a.limit = { base .. "/Work/Report.txt" }, "report", 10
                local found = {}
                for _, e in ipairs(scan.work(a)) do found[#found + 1] = e.path end
                return table.concat(where.dirs, ","), table.concat(found, ",")
                "#,
            )
            .eval()
            .unwrap();
        assert_eq!(
            dirs,
            format!("{base}/Work"),
            "{within}: mdfind must search the folder as spelled on disk"
        );
        assert_eq!(hits, format!("{base}/Work/Report.txt"), "{within}");
    }
}
