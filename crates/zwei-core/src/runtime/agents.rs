//! Support for coding agents: the plugin guide written into the config dir,
//! an llms.txt summary of the API, and a search over the LuaLS annotations.
use crate::paths::Paths;
use std::collections::HashMap;
use std::path::Path;

const MARK: &str = "<!-- zwei:generated ";

/// The plugin-author guide for agents.
pub fn guide() -> &'static str {
    super::EDITORS
        .iter()
        .find(|(n, _)| *n == "claude/AGENTS.md")
        .map(|(_, s)| *s)
        .unwrap_or("")
}

fn fnv(s: &str) -> u64 {
    s.bytes().fold(0xcbf29ce484222325, |h, b| {
        (h ^ b as u64).wrapping_mul(0x100000001b3)
    })
}

fn stamp(body: &str) -> String {
    format!(
        "{MARK}{:016x} Zwei keeps this file current until you edit it -->\n{body}",
        fnv(body)
    )
}

/// Whether `text` is a stamped file nobody has edited since it was written.
pub fn pristine(text: &str) -> bool {
    let Some(rest) = text.strip_prefix(MARK) else {
        return false;
    };
    let Some((head, body)) = rest.split_once('\n') else {
        return false;
    };
    head.get(..16) == Some(format!("{:016x}", fnv(body)).as_str())
}

/// Write `body` under a hash header. A missing file is created; a stamped
/// file is replaced only while it is untouched. Returns whether it wrote.
pub fn write_owned(path: &Path, body: &str) -> bool {
    let new = stamp(body);
    match std::fs::read_to_string(path) {
        Ok(old) => {
            old != new && pristine(&old) && crate::writer::atomic(path, new.as_bytes()).is_ok()
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            use std::io::Write;
            if let Some(d) = path.parent() {
                let _ = std::fs::create_dir_all(d);
            }
            std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(path)
                .and_then(|mut file| file.write_all(new.as_bytes()))
                .is_ok()
        }
        Err(_) => false,
    }
}

pub fn materialize(paths: &Paths) {
    if !guide().is_empty() {
        write_owned(&paths.config.join("AGENTS.md"), guide());
        write_owned(&paths.config.join("CLAUDE.md"), "@AGENTS.md\n");
    }
    let _ = super::write_if_changed(&paths.types.join("llms.txt"), &llms());
}

#[derive(Clone, Debug)]
pub struct Entry {
    pub name: String,
    pub sig: String,
    pub doc: Vec<String>,
    pub file: String,
    pub line: usize,
}

/// Split a LuaLS type off the front of `s`, keeping unions and `fun(): T`.
fn split_type(s: &str) -> (String, &str) {
    let s = s.trim_start();
    if let Some(rest) = s.strip_prefix("async ") {
        let (t, r) = split_type(rest);
        return (format!("async {t}"), r);
    }
    let b = s.as_bytes();
    let mut depth = 0i32;
    let mut quote = 0u8;
    let mut i = 0;
    while i < b.len() {
        let c = b[i];
        if quote != 0 {
            if c == quote {
                quote = 0;
            }
        } else if matches!(c, b'"' | b'\'' | b'`') {
            quote = c;
        } else if matches!(c, b'(' | b'[' | b'{' | b'<') {
            depth += 1;
        } else if matches!(c, b')' | b']' | b'}' | b'>') {
            depth -= 1;
        } else if c == b' ' && depth <= 0 {
            let prev = s[..i].trim_end().bytes().last().unwrap_or(b' ');
            let next = s[i..].trim_start().bytes().next().unwrap_or(b' ');
            if !matches!(prev, b':' | b'|' | b',') && next != b'|' {
                break;
            }
        }
        i += 1;
    }
    (s[..i].to_string(), &s[i..])
}

fn ident(s: &str) -> Option<(&str, &str)> {
    let s = s.trim_start();
    let end = s
        .find(|c: char| !(c.is_alphanumeric() || c == '_' || c == '.' || c == '?'))
        .unwrap_or(s.len());
    (end > 0).then(|| (&s[..end], &s[end..]))
}

fn returns(s: &str) -> String {
    let mut out = Vec::new();
    let mut rest = s;
    loop {
        let (t, r) = split_type(rest);
        if t.is_empty() {
            break;
        }
        let mut item = t;
        rest = r.trim_start();
        if let Some(r) = rest.strip_prefix(',') {
            out.push(item);
            rest = r;
            continue;
        }
        if let Some((name, r)) = ident(rest) {
            let r = r.trim_start();
            if r.is_empty() || r.starts_with(',') {
                item = format!("{item} {name}");
                out.push(item);
                match r.strip_prefix(',') {
                    Some(r) => {
                        rest = r;
                        continue;
                    }
                    None => break,
                }
            }
        }
        out.push(item);
        break;
    }
    out.join(", ")
}

struct Block<'a> {
    lines: Vec<&'a str>,
    start: usize,
}

fn tag<'a>(l: &'a str, t: &str) -> Option<&'a str> {
    l.strip_prefix("---@")?.strip_prefix(t)?.strip_prefix(' ')
}

fn function(
    code: &str,
    block: &Block,
    locals: &HashMap<String, String>,
) -> Option<(String, String)> {
    let rest = code.strip_prefix("function ")?;
    let open = rest.find('(')?;
    let close = rest[open..].find(')')? + open;
    let mut name = rest[..open].trim().to_string();
    if let Some(i) = name.find([':', '.']) {
        if let Some(cls) = locals.get(&name[..i]) {
            name = format!("{cls}{}", &name[i..]);
        }
    }
    let mut types = HashMap::new();
    let mut ret = Vec::new();
    let mut is_async = false;
    for l in &block.lines {
        if let Some(p) = tag(l, "param") {
            if let Some((n, r)) = p.split_once(' ') {
                types.insert(n.trim_end_matches('?').to_string(), split_type(r).0);
            }
        } else if let Some(r) = tag(l, "return") {
            ret.push(returns(r));
        } else if l.trim() == "---@async" {
            is_async = true;
        }
    }
    let params: Vec<String> = rest[open + 1..close]
        .split(',')
        .map(str::trim)
        .filter(|p| !p.is_empty())
        .map(|p| match types.get(p) {
            Some(t) => format!("{p}: {t}"),
            None => p.to_string(),
        })
        .collect();
    let mut sig = format!("{name}({})", params.join(", "));
    if !ret.is_empty() {
        sig.push_str(" -> ");
        sig.push_str(&ret.join(", "));
    }
    if is_async {
        sig.insert_str(0, "async ");
    }
    Some((name, sig))
}

/// Every documented function, class and alias in the given LuaLS files.
pub fn entries(files: &[(String, String)]) -> Vec<Entry> {
    let mut out = Vec::new();
    for (file, src) in files {
        let mut locals = HashMap::new();
        let mut block = Block {
            lines: Vec::new(),
            start: 0,
        };
        let push = |name: String, sig: String, block: &Block, out: &mut Vec<Entry>| {
            out.push(Entry {
                name,
                sig,
                doc: block.lines.iter().map(|s| s.to_string()).collect(),
                file: file.clone(),
                line: block.start,
            })
        };
        for (n, raw) in src.lines().enumerate() {
            let l = raw.trim();
            if l.starts_with("---") {
                if block.lines.is_empty() {
                    block.start = n + 1;
                }
                if let Some(a) = tag(l, "alias") {
                    let (name, rest) = a.split_once(' ').unwrap_or((a, ""));
                    let (t, desc) = split_type(rest);
                    let one = Block {
                        lines: vec![l],
                        start: n + 1,
                    };
                    let desc = desc.trim();
                    let sig = if desc.is_empty() {
                        format!("alias {name} = {t}")
                    } else {
                        format!("alias {name} = {t}  -- {desc}")
                    };
                    push(name.to_string(), sig, &one, &mut out);
                    continue;
                }
                if l != "---@meta" {
                    block.lines.push(l);
                }
                continue;
            }
            if block.lines.is_empty() {
                block.start = n + 1;
                if let Some((name, sig)) = function(l, &block, &locals) {
                    push(name, sig, &block, &mut out);
                }
                continue;
            }
            let class = block.lines.iter().find_map(|x| tag(x, "class"));
            if let Some(cls) = class {
                let cls = cls.split_whitespace().next().unwrap_or("").to_string();
                if let Some(var) = l
                    .strip_prefix("local ")
                    .and_then(|r| r.split_once('='))
                    .map(|(v, _)| v.trim())
                {
                    locals.insert(var.to_string(), cls.clone());
                }
                let fields: Vec<String> = block
                    .lines
                    .iter()
                    .filter_map(|x| tag(x, "field"))
                    .map(|f| {
                        let (name, rest) = f.split_once(' ').unwrap_or((f, ""));
                        format!("{name}: {}", split_type(rest).0)
                    })
                    .collect();
                let mut sig = format!("class {cls}");
                for o in block.lines.iter().filter_map(|x| tag(x, "overload")) {
                    sig.push_str(&format!(" (callable {o})"));
                }
                if !fields.is_empty() {
                    sig.push_str(&format!(" {{ {} }}", fields.join(", ")));
                }
                push(cls, sig, &block, &mut out);
            } else if let Some((name, sig)) = function(l, &block, &locals) {
                push(name, sig, &block, &mut out);
            } else if let Some(t) = block.lines.iter().find_map(|x| tag(x, "type")) {
                let name = l.split('=').next().unwrap_or("").trim().to_string();
                let sig = format!("{name}: {}", split_type(t).0);
                push(name, sig, &block, &mut out);
            } else if let Some(o) = block.lines.iter().find_map(|x| tag(x, "overload")) {
                let name = l.split('=').next().unwrap_or("").trim().to_string();
                let sig = format!("{name}: callable {o}");
                push(name, sig, &block, &mut out);
            }
            block.lines.clear();
        }
    }
    out
}

/// Names of the embedded runtime files, such as `zwei/kit/init.lua`.
pub fn runtime_files() -> Vec<&'static str> {
    super::embedded::FILES.iter().map(|(n, _)| *n).collect()
}

/// The embedded type files as (relative path, source).
pub fn type_files() -> Vec<(String, String)> {
    super::embedded::FILES
        .iter()
        .filter_map(|(n, s)| {
            n.strip_prefix("types/")
                .map(|r| (r.to_string(), s.to_string()))
        })
        .collect()
}

/// A compact llms.txt-style summary of the Lua API.
pub fn llms() -> String {
    let files = type_files();
    let mut out = String::from(
        "# Zwei Lua API\n\n\
         > Signatures generated from the LuaLS types. `T?` is optional. `async` functions yield:\n\
         > call them inside a task (command `run`, `setup`, events, timers and views already are one),\n\
         > or wrap them in `zwei.go(function() ... end)`. The guide is AGENTS.md in the config dir;\n\
         > the full annotations sit next to this file.\n",
    );
    let all = entries(&files);
    for (file, _) in &files {
        out.push_str(&format!("\n## {file}\n\n"));
        for e in all.iter().filter(|e| &e.file == file) {
            out.push_str(&format!("- {}\n", e.sig));
        }
    }
    out
}

/// Rank entries against a query; every word must appear somewhere.
pub fn search<'a>(entries: &'a [Entry], query: &str, limit: usize) -> Vec<&'a Entry> {
    let words: Vec<String> = query
        .to_lowercase()
        .split_whitespace()
        .map(String::from)
        .collect();
    let mut hits: Vec<(i64, &Entry)> = entries
        .iter()
        .filter_map(|e| {
            let name = e.name.to_lowercase();
            let sig = e.sig.to_lowercase();
            let doc = e.doc.join("\n").to_lowercase();
            let last = name.rsplit(['.', ':']).next().unwrap_or(&name).to_string();
            let mut score = 0i64;
            for w in &words {
                let s = if last == *w {
                    40
                } else if name.ends_with(w.as_str()) {
                    25
                } else if name.contains(w.as_str()) {
                    15
                } else if sig.contains(w.as_str()) {
                    5
                } else if doc.contains(w.as_str()) {
                    2
                } else {
                    return None;
                };
                score += s;
            }
            Some((score * 100 - name.len() as i64, e))
        })
        .collect();
    hits.sort_by_key(|a| std::cmp::Reverse(a.0));
    hits.into_iter().take(limit).map(|(_, e)| e).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stamps() {
        let t = stamp("hi\n");
        assert!(pristine(&t));
        assert!(!pristine(&t.replace("hi", "ho")));
        assert!(!pristine("# mine\n"));
    }

    #[test]
    fn parses_types() {
        let all = entries(&type_files());
        let find = |n: &str| all.iter().find(|e| e.name == n).map(|e| e.sig.clone());
        assert_eq!(
            find("zwei.command").unwrap(),
            "zwei.command(spec: zwei.Command) -> zwei.Item"
        );
        assert!(find("zwei.pick")
            .unwrap()
            .starts_with("async zwei.pick(items: (zwei.Item|string)[]"));
        assert!(find("zwei.fs.read")
            .unwrap()
            .ends_with("-> string? data, string? err"));
        assert!(find("zwei.App:quit").is_some());
        assert_eq!(find("zwei.hide").unwrap(), "zwei.hide()");
        assert_eq!(
            find("zwei.go").unwrap(),
            "zwei.go(fn: async fun(...), ...) -> zwei.Task"
        );
        assert!(find("zwei.Package")
            .unwrap()
            .contains("setup: (async fun(pkg: table))?"));
        assert_eq!(search(&all, "toast", 1)[0].name, "zwei.toast");
        assert!(llms().contains("- zwei.toast(text: string"));
    }
}
