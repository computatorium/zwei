//! Layered options: code (`zwei.opt` in Lua) > settings (the fenced
//! `zwei.settings` block in init.lua) > theme > default.
use serde_json::{json, Map, Value as JV};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;

#[derive(Clone, Default)]
pub struct OptionDef {
    pub key: String,
    pub kind: String,
    pub default: JV,
    pub title: String,
    pub choices: Vec<String>,
    pub choice_titles: HashMap<String, String>,
    pub provider: String,
    pub min: Option<f64>,
    pub max: Option<f64>,
    pub step: Option<f64>,
    pub unit: String,
    pub group: String,
    pub page: String,
    pub tab: String,
    pub subgroup: String,
    pub order: i64,
    pub package: String,
    /// Kept so old settings still load and read, but not shown.
    pub hidden: bool,
}

impl OptionDef {
    /// The settings page: `page` when set, else the key's first segment.
    pub fn page_id(&self) -> &str {
        if self.page.is_empty() {
            self.key.split('.').next().unwrap_or("")
        } else {
            &self.page
        }
    }
}

#[derive(Clone, Default)]
pub struct Page {
    pub id: String,
    pub title: String,
    pub icon: String,
    pub group: String,
    pub order: i64,
}

#[derive(Clone)]
struct Location {
    path: String,
    line: usize,
    literal: Option<std::ops::Range<usize>>,
}

#[derive(Default)]
pub struct Options {
    pub defs: Vec<OptionDef>,
    index: HashMap<String, usize>,
    groups: HashMap<String, ()>,
    user: Map<String, JV>,
    user_loaded: bool,
    declared: Map<String, JV>,
    locations: HashMap<String, Location>,
    source: String,
    disk_block: Option<String>,
    read_error: Option<String>,
    session: Map<String, JV>,
    themes: Vec<(String, Map<String, JV>)>,
    pages: Vec<Page>,
    path: PathBuf,
    backed_up: bool,
    /// Keys in the settings block: (line in init.lua, computed by code).
    block_keys: HashMap<String, (usize, bool)>,
    block_line: usize,
}

pub const FENCE_BEGIN: &str = "-- zwei:settings begin";
pub const FENCE_END: &str = "-- zwei:settings end";

fn read_config(path: &std::path::Path) -> Result<String, String> {
    match std::fs::read_to_string(path) {
        Ok(s) => Ok(s),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(e) => Err(format!("{}: {e}", path.display())),
    }
}

fn block_range(text: &str) -> Result<Option<std::ops::Range<usize>>, String> {
    let mut start = None;
    let mut range = None;
    let note = format!("{FENCE_BEGIN} (");
    for span in crate::flow::comment_lines(text) {
        let marker = text[span.clone()].trim();
        if marker == FENCE_BEGIN || marker.starts_with(&note) {
            if start.is_some() || range.is_some() {
                return Err("Remove the duplicate settings marker in init.lua and reload.".into());
            }
            start = Some(span.start);
        } else if marker == FENCE_END {
            let begin = start
                .take()
                .ok_or("Add a matching settings begin marker in init.lua and reload.")?;
            range = Some(begin..span.end);
        }
    }
    if start.is_some() {
        return Err(format!("Add `{FENCE_END}` to init.lua and reload."));
    }
    Ok(range)
}

impl Options {
    pub fn new(path: PathBuf) -> Options {
        Options {
            path,
            ..Default::default()
        }
    }

    pub fn reset(&mut self) {
        let backed_up = self.backed_up;
        *self = Options::new(std::mem::take(&mut self.path));
        self.backed_up = backed_up;
    }

    /// Read the managed settings early and run the rest of init.lua once after package setup.
    pub fn startup(&mut self) -> (String, Option<String>) {
        let result = read_config(&self.path).and_then(|text| {
            self.source = text.clone();
            let Some(range) = block_range(&text)? else {
                return Ok((String::new(), None));
            };
            let block = text[range.clone()].to_string();
            let mut rest = String::with_capacity(text.len());
            rest.push_str(&text[..range.start]);
            rest.extend(block.bytes().filter(|&c| c == b'\n').map(|_| '\n'));
            rest.push_str(&text[range.end..]);
            self.disk_block = Some(block.clone());
            self.index_block();
            Ok((block, Some(rest)))
        });
        result.unwrap_or_else(|e| {
            self.read_error = Some(e);
            (String::new(), None)
        })
    }

    pub fn load_user(&mut self, tree: JV, managed: bool) {
        let values = tree.as_object().cloned().unwrap_or_default();
        if managed {
            self.user = values;
            self.user_loaded = true;
        } else {
            fn merge(
                index: &HashMap<String, usize>,
                prefix: &str,
                to: &mut Map<String, JV>,
                from: Map<String, JV>,
            ) {
                for (key, value) in from {
                    let full = if prefix.is_empty() {
                        key.clone()
                    } else {
                        format!("{prefix}.{key}")
                    };
                    if !index.contains_key(&full) {
                        if let JV::Object(incoming) = value {
                            if let Some(JV::Object(existing)) = to.get_mut(&key) {
                                merge(index, &full, existing, incoming);
                            } else {
                                to.insert(key, JV::Object(incoming));
                            }
                            continue;
                        }
                    }
                    to.insert(key, value);
                }
            }
            merge(&self.index, "", &mut self.declared, values);
        }
    }

    pub fn define(&mut self, def: OptionDef) {
        let mut prefix = String::new();
        let parts: Vec<&str> = def.key.split('.').collect();
        for part in &parts[..parts.len() - 1] {
            if !prefix.is_empty() {
                prefix.push('.');
            }
            prefix.push_str(part);
            self.groups.insert(prefix.clone(), ());
        }
        match self.index.get(&def.key) {
            Some(&i) => self.defs[i] = def,
            None => {
                self.index.insert(def.key.clone(), self.defs.len());
                self.defs.push(def);
            }
        }
    }

    pub fn def(&self, key: &str) -> Option<&OptionDef> {
        self.index.get(key).map(|&i| &self.defs[i])
    }

    pub fn is_group(&self, prefix: &str) -> bool {
        self.groups.contains_key(prefix)
    }

    fn value_at<'a>(mut node: &'a Map<String, JV>, key: &str) -> Option<&'a JV> {
        let mut parts = key.split('.').peekable();
        while let Some(part) = parts.next() {
            let v = node.get(part)?;
            if parts.peek().is_none() {
                return Some(v);
            }
            node = v.as_object()?;
        }
        None
    }

    fn theme_value(&self, key: &str) -> Option<&JV> {
        if key == "appearance.theme" {
            return None;
        }
        let name = self.get("appearance.theme");
        self.themes
            .iter()
            .find(|(n, _)| Some(n.as_str()) == name.as_str())?
            .1
            .get(key)
    }

    pub fn get(&self, key: &str) -> JV {
        let def = self.def(key);
        let valid = |v: &JV| match def {
            Some(d) => coerce_loaded(d, v.clone()).ok(),
            None => Some(v.clone()),
        };
        self.session
            .get(key)
            .cloned()
            .or_else(|| Self::value_at(&self.user, key).and_then(valid))
            .or_else(|| Self::value_at(&self.declared, key).and_then(valid))
            .or_else(|| self.theme_value(key).and_then(valid))
            .or_else(|| def.map(|d| d.default.clone()))
            .unwrap_or(JV::Null)
    }

    pub fn origin(&self, key: &str) -> &'static str {
        let def = self.def(key);
        let valid = |v: &JV| def.is_none_or(|d| coerce_loaded(d, v.clone()).is_ok());
        if self.session.contains_key(key) {
            "code"
        } else if Self::value_at(&self.user, key).is_some_and(valid)
            || Self::value_at(&self.declared, key).is_some_and(valid)
        {
            "settings"
        } else if self.theme_value(key).is_some() {
            "theme"
        } else {
            "default"
        }
    }

    pub fn set(&mut self, key: &str, value: JV, save: bool) -> Result<JV, String> {
        let value = match self.def(key) {
            Some(d) if save && d.kind == "credential" => {
                return Err(format!(
                    "Use {} in Zwei to save this credential.",
                    d.provider
                ))
            }
            Some(d) => coerce(d, value)?,
            None => return Err(self.unknown(key)),
        };
        if !save {
            self.session.insert(key.to_string(), value.clone());
            return Ok(value);
        }
        if self.session.contains_key(key) {
            self.write_literal(key, Some(&value))?;
            return Ok(value);
        }
        let base = Self::value_at(&self.declared, key)
            .cloned()
            .or_else(|| self.theme_value(key).cloned())
            .or_else(|| self.def(key).map(|d| d.default.clone()));
        let stored = (base.as_ref() != Some(&value)).then_some(value.clone());
        self.save(key, stored)?;
        Ok(value)
    }

    pub fn locate(&mut self, key: &str, source: Option<String>, line: usize) {
        self.locations.remove(key);
        let Some(path) = source.and_then(|s| s.strip_prefix('@').map(str::to_owned)) else {
            return;
        };
        let mut loc = Location {
            path,
            line,
            literal: None,
        };
        if std::path::Path::new(&loc.path) == self.path && line > 0 {
            let offset: usize = self
                .source
                .split_inclusive('\n')
                .take(line - 1)
                .map(str::len)
                .sum();
            if let Some(text) = self.source[offset..].lines().next() {
                let prefix = format!("zwei.opt.{key}");
                if let Some(rhs) = text
                    .trim_start()
                    .strip_prefix(&prefix)
                    .and_then(|s| s.trim_start().strip_prefix('='))
                {
                    if let Some((span, raw)) = crate::flow::literal_rhs(rhs) {
                        let valid = self.def(key).and_then(|d| coerce(d, raw).ok());
                        let tail = &self.source[offset + text.len()..];
                        if valid.as_ref() == self.session.get(key)
                            && !crate::flow::continues_rhs(tail)
                        {
                            let start = text.len() - rhs.len();
                            loc.literal = Some(start + span.start..start + span.end);
                        }
                    }
                }
            }
        }
        self.locations.insert(key.into(), loc);
    }

    fn write_literal(&mut self, key: &str, value: Option<&JV>) -> Result<(), String> {
        let Some(loc) = self.locations.get(key).cloned() else {
            return Err(format!(
                "Lua code sets `{key}`. Edit its assignment and reload."
            ));
        };
        let Some(span) = loc.literal.clone() else {
            return Err(format!(
                "Edit {}:{} to change `{key}`, then reload.",
                loc.path, loc.line
            ));
        };
        let mut raw = String::new();
        if let Some(v) = value {
            lua_value(&mut raw, v, 0);
        }
        let raw = raw.lines().map(str::trim).collect::<Vec<_>>().join(" ");
        let expected = self.source.clone();
        let offset: usize = expected
            .split_inclusive('\n')
            .take(loc.line - 1)
            .map(str::len)
            .sum();
        let start = if value.is_some() {
            offset + span.start
        } else {
            let line = &expected[offset..offset + span.start];
            offset + line.len() - line.trim_start().len()
        };
        let end = offset + span.end;
        self.write_config(|old| {
            if old != expected {
                return Err("init.lua changed on disk. Reload the config and try again.".into());
            }
            let mut new = old.to_owned();
            new.replace_range(start..end, &raw);
            Ok(new)
        })?;
        if let Some(v) = value {
            self.locations.get_mut(key).unwrap().literal = Some(span.start..span.start + raw.len());
            self.session.insert(key.into(), v.clone());
        } else {
            self.locations.remove(key);
            self.session.remove(key);
        }
        Ok(())
    }

    pub fn unset(&mut self, key: &str) -> Result<bool, String> {
        if self.def(key).is_none() {
            return Err(self.unknown(key));
        }
        if self.session.contains_key(key) {
            self.write_literal(key, None)?;
            Ok(true)
        } else {
            self.save(key, None)?;
            Ok(false)
        }
    }

    pub fn reset_option(&mut self, key: &str) -> Result<(), String> {
        if self.def(key).is_none() {
            return Err(self.unknown(key));
        }
        self.save(key, None)?;
        self.session.remove(key);
        self.locations.remove(key);
        Ok(())
    }

    fn save(&mut self, key: &str, value: Option<JV>) -> Result<(), String> {
        if let Some(e) = &self.read_error {
            return Err(e.clone());
        }
        if self.disk_block.is_some() && !self.user_loaded {
            return Err("Fix the settings block in init.lua and reload before editing it.".into());
        }
        if Self::value_at(&self.user, key) == value.as_ref() {
            return Ok(());
        }
        let mut next = self.user.clone();
        fn change(node: &mut Map<String, JV>, parts: &[&str], value: Option<JV>) {
            let key = parts[0];
            if parts.len() == 1 {
                if let Some(v) = value {
                    node.insert(key.into(), v);
                } else {
                    node.remove(key);
                }
                return;
            }
            let entry = node
                .entry(key.to_string())
                .or_insert_with(|| JV::Object(Map::new()));
            if !entry.is_object() {
                *entry = JV::Object(Map::new());
            }
            let child = entry.as_object_mut().unwrap();
            change(child, &parts[1..], value);
            if child.is_empty() {
                node.remove(key);
            }
        }
        let stored = value.as_ref().map(|v| match (self.def(key), v.as_f64()) {
            (Some(d), Some(secs)) if d.kind == "duration" => JV::String(format_duration(secs)),
            _ => v.clone(),
        });
        change(&mut next, &key.split('.').collect::<Vec<_>>(), value);
        let block = match &self.disk_block {
            Some(old) => {
                let base = self.block_line;
                edit_block(old, key, stored.as_ref(), &|at| {
                    base + old[..at].matches('\n').count()
                })?
            }
            None => self.render_values(&next, false),
        };
        if self.disk_block.as_deref() != Some(block.as_str()) {
            self.write_block(&block)?;
        }
        self.user = next;
        self.user_loaded = true;
        self.disk_block = Some(block);
        self.index_block();
        Ok(())
    }

    fn index_block(&mut self) {
        self.block_keys.clear();
        let (Some(block), Ok(Some(range))) = (&self.disk_block, block_range(&self.source)) else {
            return;
        };
        self.block_line = self.source[..range.start].matches('\n').count() + 1;
        let Some((_, root)) = Block::root(block) else {
            return;
        };
        let mut keys = Vec::new();
        walk_block(&root, "", &mut keys);
        for (k, at, v) in keys {
            let line = self.block_line + block[..at].matches('\n').count();
            self.block_keys.insert(k, (line, v.is_none()));
        }
    }

    /// The settings-block line of `key`, and whether code there computes it or a table holding it.
    fn block_key(&self, key: &str) -> Option<(usize, bool)> {
        let mut found = self.block_keys.get(key).copied();
        let mut prefix = key;
        while let Some((head, _)) = prefix.rsplit_once('.') {
            prefix = head;
            if let Some(&(line, true)) = self.block_keys.get(prefix) {
                found = Some((line, true));
            }
        }
        found
    }

    pub fn unknown(&self, key: &str) -> String {
        let best = self
            .defs
            .iter()
            .map(|d| (edit_distance(&d.key, key), &d.key))
            .min();
        match best {
            Some((d, k)) if d <= 4 => format!("unknown option `{key}` (did you mean `{k}`?)"),
            _ => format!("unknown option `{key}`"),
        }
    }

    /// Keys in the settings block that no option claims, and values that fail validation.
    pub fn problems(&self) -> Vec<String> {
        fn leaves(o: &Options, prefix: &str, node: &Map<String, JV>, out: &mut Vec<String>) {
            for (k, v) in node {
                let key = if prefix.is_empty() {
                    k.clone()
                } else {
                    format!("{prefix}.{k}")
                };
                match (o.def(&key), v) {
                    (Some(d), _) => {
                        if let Err(e) = coerce(d, v.clone()) {
                            out.push(e);
                        }
                    }
                    (None, JV::Object(child)) if o.is_group(&key) => leaves(o, &key, child, out),
                    (None, _) => out.push(o.unknown(&key)),
                }
            }
        }
        let mut out = Vec::new();
        leaves(self, "", &self.user, &mut out);
        out
    }

    fn write_block(&mut self, block: &str) -> Result<(), String> {
        let disk_block = self.disk_block.clone();
        let previous = self.source.clone();
        let mut threshold = 0;
        let mut delta = 0isize;
        self.write_config(|old| {
            let range = block_range(old)?;
            if range.as_ref().map(|r| &old[r.clone()]) != disk_block.as_deref() {
                return Err(
                    "The settings block changed on disk. Reload the config and try again.".into(),
                );
            }
            let out = if let Some(r) = range {
                threshold = old[..r.end].lines().count();
                format!("{}{}{}", &old[..r.start], block, &old[r.end..])
            } else {
                // Keep a script's BOM and interpreter directive at the beginning of the file.
                let bom = usize::from(old.starts_with('\u{feff}')) * 3;
                let start = if old[bom..].starts_with("#!") {
                    old[bom..].find('\n').map_or(old.len(), |i| bom + i + 1)
                } else {
                    bom
                };
                let sep = if start > bom && !old[..start].ends_with('\n') {
                    "\n"
                } else {
                    ""
                };
                let gap = if old[start..].is_empty() { "" } else { "\n" };
                format!("{}{sep}{block}{gap}{}", &old[..start], &old[start..])
            };
            delta = out.lines().count() as isize - old.lines().count() as isize;
            Ok(out)
        })?;
        for loc in self
            .locations
            .values_mut()
            .filter(|loc| std::path::Path::new(&loc.path) == self.path)
        {
            if loc.line > threshold {
                loc.line = loc.line.saturating_add_signed(delta);
            }
            // Other edits to init.lua may have relocated code since it ran.
            if let Some(span) = &loc.literal {
                let now = self.source.lines().nth(loc.line.saturating_sub(1));
                let old_line = if loc.line > threshold {
                    loc.line.saturating_add_signed(-delta)
                } else {
                    loc.line
                };
                if now != previous.lines().nth(old_line.saturating_sub(1))
                    || now.is_none_or(|s| span.end > s.len())
                {
                    loc.literal = None;
                }
            }
        }
        Ok(())
    }

    fn write_config(
        &mut self,
        edit: impl FnOnce(&str) -> Result<String, String>,
    ) -> Result<(), String> {
        use std::io::Write;
        use std::os::fd::AsRawFd;
        use std::os::unix::fs::OpenOptionsExt;
        let path = std::fs::canonicalize(&self.path).unwrap_or_else(|_| self.path.clone());
        let dir = path.parent().ok_or("Missing configuration directory")?;
        let directory = std::fs::File::open(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
        // Serialize cooperating headless editors across the atomic file replacement.
        if unsafe { libc::flock(directory.as_raw_fd(), libc::LOCK_EX) } != 0 {
            return Err(format!(
                "Cannot lock {}: {}",
                dir.display(),
                std::io::Error::last_os_error()
            ));
        }
        let old = read_config(&path)?;
        let out = edit(&old)?;
        let bak = path.with_extension("lua.bak");
        if !self.backed_up && !old.is_empty() {
            self.backed_up = std::fs::copy(&path, bak).is_ok();
        }
        let nonce = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let tmp = dir.join(format!(".zwei-settings-{}-{nonce}.tmp", std::process::id()));
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&tmp)
            .map_err(|e| format!("{}: {e}", tmp.display()))?;
        let res = (|| -> std::io::Result<()> {
            if let Ok(meta) = std::fs::metadata(&path) {
                file.set_permissions(meta.permissions())?;
            }
            file.write_all(out.as_bytes())?;
            file.sync_all()?;
            std::fs::rename(&tmp, &path)
        })();
        if res.is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
        res.map_err(|e| format!("{}: {e}", path.display()))?;
        self.source = out;
        Ok(())
    }

    pub fn render(&self) -> String {
        self.render_values(&self.user, true)
    }

    fn render_values(&self, values: &Map<String, JV>, redact: bool) -> String {
        fn prep(o: &Options, m: &Map<String, JV>, prefix: &str, redact: bool) -> Map<String, JV> {
            let mut out = Map::new();
            for (k, v) in m {
                let key = if prefix.is_empty() {
                    k.clone()
                } else {
                    format!("{prefix}.{k}")
                };
                let def = o.def(&key);
                if redact && def.is_some_and(|d| d.kind == "credential") {
                    continue;
                }
                let v = match (v, def) {
                    (JV::Object(child), None) => JV::Object(prep(o, child, &key, redact)),
                    (v, Some(d)) if d.kind == "duration" && v.is_number() => {
                        JV::String(format_duration(v.as_f64().unwrap_or(0.0)))
                    }
                    (v, _) => v.clone(),
                };
                out.insert(k.clone(), v);
            }
            out
        }
        let tree = JV::Object(prep(self, values, "", redact));
        format!(
            "{FENCE_BEGIN} (edited by Settings and `zwei config`)\nzwei.settings {}\n{FENCE_END}\n",
            render(&tree, "", "  ", false)
        )
    }

    /// Hash of everything the generated option types depend on.
    pub fn stamp(&self) -> u64 {
        use std::hash::{Hash, Hasher};
        let mut h = std::collections::hash_map::DefaultHasher::new();
        crate::VERSION.hash(&mut h);
        crate::runtime::file("zwei/types.lua").hash(&mut h);
        for d in &self.defs {
            (&d.key, &d.kind, &d.title, &d.choices).hash(&mut h);
        }
        for (n, _) in &self.themes {
            n.hash(&mut h);
        }
        h.finish()
    }

    pub fn define_theme(&mut self, name: &str, values: Map<String, JV>) {
        match self.themes.iter_mut().find(|(n, _)| n == name) {
            Some(t) => t.1 = values,
            None => self.themes.push((name.to_string(), values)),
        }
    }

    pub fn define_page(&mut self, p: Page) {
        match self.pages.iter_mut().find(|x| x.id == p.id) {
            Some(x) => *x = p,
            None => self.pages.push(p),
        }
    }

    pub fn schema(&self) -> JV {
        let mut ids: Vec<String> = Vec::new();
        for d in self.defs.iter().filter(|d| !d.hidden) {
            let id = d.page_id().to_string();
            if !ids.contains(&id) {
                ids.push(id);
            }
        }
        let meta = |id: &str| {
            self.pages
                .iter()
                .find(|s| s.id == id)
                .cloned()
                .unwrap_or_default()
        };
        ids.sort_by_key(|id| {
            let m = meta(id);
            (
                m.group != "Zwei",
                m.group.clone(),
                if m.order == 0 { 500 } else { m.order },
            )
        });
        let pages: Vec<JV> = ids
            .iter()
            .map(|id| {
                let m = meta(id);
                let mut defs: Vec<&OptionDef> = self
                    .defs
                    .iter()
                    .filter(|d| !d.hidden && d.page_id() == id.as_str())
                    .collect();
                let first = |f: fn(&OptionDef) -> &str| {
                    let mut seen: Vec<&str> = Vec::new();
                    for d in &defs {
                        let d: &OptionDef = d;
                        if !seen.contains(&f(d)) {
                            seen.push(f(d));
                        }
                    }
                    seen
                };
                let (tabs, groups, subs) = (
                    first(|d| &d.tab),
                    first(|d| &d.group),
                    first(|d| &d.subgroup),
                );
                let pos = |v: &Vec<&str>, s: &str| v.iter().position(|x| *x == s);
                defs.sort_by_key(|d| {
                    (
                        pos(&tabs, &d.tab),
                        pos(&groups, &d.group),
                        pos(&subs, &d.subgroup),
                        d.order,
                    )
                });
                let line = defs
                    .iter()
                    .filter_map(|d| self.block_key(&d.key).map(|b| b.0))
                    .chain(self.block_keys.get(id.as_str()).map(|b| b.0))
                    .min()
                    .unwrap_or(self.block_line);
                json!({
                    "id": id,
                    "line": line,
                    "title": if m.title.is_empty() { title_case(id) } else { m.title },
                    "icon": if m.icon.is_empty() { "shippingbox".to_string() } else { m.icon },
                    "group": if m.group.is_empty() { "Packages".to_string() } else { m.group },
                    "options": defs.iter().map(|d| self.describe(d)).collect::<Vec<_>>(),
                })
            })
            .collect();
        json!({ "pages": pages })
    }

    pub fn public_value(&self, d: &OptionDef) -> JV {
        if d.kind == "credential" {
            JV::Null
        } else {
            self.get(&d.key)
        }
    }

    pub fn describe(&self, d: &OptionDef) -> JV {
        let leaf = d.key.rsplit('.').next().unwrap_or("");
        let choices: Vec<String> = if d.key == "appearance.theme" {
            self.themes.iter().map(|(n, _)| n.clone()).collect()
        } else {
            d.choices.clone()
        };
        let swatches: Map<String, JV> = if d.key == "appearance.theme" {
            self.themes
                .iter()
                .map(|(n, t)| {
                    let pick = |k: &str| {
                        t.get(k)
                            .and_then(|v| v.as_str())
                            .filter(|s| !s.is_empty())
                            .map(String::from)
                    };
                    let material = pick("appearance.material").unwrap_or_else(|| "glass".into());
                    let bg =
                        pick("appearance.background").unwrap_or_else(|| match material.as_str() {
                            "clear" => "#ffffff40".into(),
                            "blur" => "#9aa4b8".into(),
                            _ => "#c7d2e6".into(),
                        });
                    let accent = pick("appearance.selection_color")
                        .or_else(|| pick("appearance.accent"))
                        .unwrap_or_else(|| "accent".into());
                    let text = pick("appearance.text").unwrap_or_else(|| {
                        match pick("appearance.scheme").as_deref() {
                            Some("dark") => "#f2f2f7".to_string(),
                            Some("light") => "#1c1c1e".to_string(),
                            _ => "text".to_string(),
                        }
                    });
                    (n.clone(), json!([bg, accent, text]))
                })
                .collect()
        } else {
            Map::new()
        };
        let themes: Map<String, JV> = if d.key == "appearance.theme" {
            self.themes
                .iter()
                .map(|(n, t)| (n.clone(), JV::Object(t.clone())))
                .collect()
        } else {
            Map::new()
        };
        let location = self.locations.get(&d.key);
        let block = self.block_key(&d.key).filter(|_| location.is_none());
        let computed = block.is_some_and(|b| b.1);
        let path = self.path.display().to_string();
        json!({
            "editable": !computed && (!self.session.contains_key(&d.key) || location.is_some_and(|loc| loc.literal.is_some())),
            "computed": computed,
            "source": location.map(|loc| loc.path.clone()).or(block.map(|_| path)),
            "line": location.map(|loc| loc.line).or(block.map(|b| b.0)),
            "key": d.key, "type": d.kind, "default": d.default, "value": self.public_value(d),
            "origin": self.origin(&d.key), "themes": themes,
            "title": if d.title.is_empty() { title_case(leaf) } else { d.title.clone() },
            "choices": choices, "choice_titles": d.choice_titles, "provider": d.provider,
            "min": d.min, "max": d.max, "step": d.step, "unit": d.unit,
            "group": d.group, "package": d.package, "swatches": swatches,
            "page": d.page_id(), "tab": d.tab, "subgroup": d.subgroup, "order": d.order,
        })
    }
}

pub fn title_case(s: &str) -> String {
    s.split(['_', '-', '.'])
        .filter(|w| !w.is_empty())
        .map(|w| {
            let mut c = w.chars();
            c.next()
                .map(|f| f.to_uppercase().collect::<String>() + c.as_str())
                .unwrap_or_default()
        })
        .collect::<Vec<_>>()
        .join(" ")
}

fn edit_distance(a: &str, b: &str) -> usize {
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    let mut prev: Vec<usize> = (0..=b.len()).collect();
    for i in 1..=a.len() {
        let mut cur = vec![i];
        for j in 1..=b.len() {
            let cost = usize::from(a[i - 1] != b[j - 1]);
            cur.push((prev[j] + 1).min(cur[j - 1] + 1).min(prev[j - 1] + cost));
        }
        prev = cur;
    }
    prev[b.len()]
}

pub fn parse_duration(s: &str) -> Option<f64> {
    let s = s.trim();
    if let Ok(n) = s.parse::<f64>() {
        return n.is_finite().then_some(n);
    }
    if let Some((m, sec)) = s.split_once(':') {
        return Some(m.parse::<f64>().ok()? * 60.0 + sec.parse::<f64>().ok()?);
    }
    let (mut total, mut num, mut any) = (0.0, String::new(), false);
    for c in s.chars() {
        if c.is_ascii_digit() || c == '.' {
            num.push(c);
        } else if !c.is_whitespace() {
            let mult = match c.to_ascii_lowercase() {
                's' => 1.0,
                'm' => 60.0,
                'h' => 3600.0,
                'd' => 86400.0,
                'w' => 604800.0,
                _ => return None,
            };
            total += num.parse::<f64>().ok()? * mult;
            num.clear();
            any = true;
        }
    }
    (any && num.is_empty()).then_some(total)
}

pub fn format_duration(secs: f64) -> String {
    let s = secs.max(0.0).round() as u64;
    let (h, m, sec) = (s / 3600, s % 3600 / 60, s % 60);
    let mut out = String::new();
    if h > 0 {
        out.push_str(&format!("{h}h"));
    }
    if m > 0 {
        out.push_str(&format!("{m}m"));
    }
    if sec > 0 || out.is_empty() {
        out.push_str(&format!("{sec}s"));
    }
    out
}

fn list(value: JV) -> Option<Vec<JV>> {
    match value {
        JV::Array(a) => Some(a),
        JV::Object(o) if o.is_empty() => Some(Vec::new()),
        JV::String(s) => match serde_json::from_str::<JV>(&s) {
            Ok(JV::Array(a)) => Some(a),
            _ => Some(
                s.split(',')
                    .map(str::trim)
                    .filter(|p| !p.is_empty())
                    .map(|p| JV::String(p.into()))
                    .collect(),
            ),
        },
        _ => None,
    }
}

pub fn coerce_loaded(d: &OptionDef, value: JV) -> Result<JV, String> {
    if d.kind == "multiselect" {
        if let Some(mut items) = list(value.clone()) {
            items.retain(|v| v.as_str().is_some_and(|s| d.choices.iter().any(|c| c == s)));
            return coerce(d, JV::Array(items));
        }
    }
    coerce(d, value)
}

pub fn coerce(d: &OptionDef, value: JV) -> Result<JV, String> {
    let bad = |want: &str| format!("`{}` expects {want}, got {}", d.key, value);
    let clamp = |n: f64| {
        d.max.map_or(d.min.map_or(n, |m| n.max(m)), |m| {
            d.min.map_or(n, |lo| n.max(lo)).min(m)
        })
    };
    let number = |v: &JV| {
        match v {
            JV::Number(n) => n.as_f64(),
            JV::String(s) => s.trim().parse::<f64>().ok(),
            _ => None,
        }
        .filter(|n| n.is_finite())
    };
    match d.kind.as_str() {
        "bool" => match &value {
            JV::Bool(_) => Ok(value),
            JV::String(s) => match s.to_lowercase().as_str() {
                "true" | "on" | "yes" | "1" => Ok(JV::Bool(true)),
                "false" | "off" | "no" | "0" => Ok(JV::Bool(false)),
                _ => Err(bad("true or false")),
            },
            _ => Err(bad("true or false")),
        },
        "int" => number(&value)
            .map(|n| JV::from(clamp(n.round()) as i64))
            .ok_or_else(|| bad("a whole number")),
        "number" => number(&value)
            .map(|n| json!(clamp(n)))
            .ok_or_else(|| bad("a number")),
        "duration" => match &value {
            JV::Number(_) => number(&value)
                .map(|n| json!(clamp(n)))
                .ok_or_else(|| bad("a duration")),
            JV::String(s) => parse_duration(s)
                .map(|n| json!(clamp(n)))
                .ok_or_else(|| bad("a duration such as 25m")),
            _ => Err(bad("a duration such as 25m")),
        },
        "enum" => {
            let s = value
                .as_str()
                .ok_or_else(|| bad("one of the listed choices"))?;
            if d.choices.is_empty() || d.choices.iter().any(|c| c == s) {
                Ok(value)
            } else {
                Err(format!(
                    "`{}` must be one of: {}",
                    d.key,
                    d.choices.join(", ")
                ))
            }
        }
        "list" => list(value.clone())
            .map(JV::Array)
            .ok_or_else(|| bad("a list")),
        "multiselect" => {
            let mut items = list(value.clone()).ok_or_else(|| bad("a list of choice IDs"))?;
            if items
                .iter()
                .any(|v| !v.as_str().is_some_and(|s| d.choices.iter().any(|c| c == s)))
            {
                return Err(format!(
                    "Use these choices for `{}`: {}",
                    d.key,
                    d.choices.join(", ")
                ));
            }
            let mut seen = HashSet::new();
            items.retain(|item| seen.insert(item.as_str().unwrap_or("").to_owned()));
            Ok(JV::Array(items))
        }
        "map" => match &value {
            JV::Object(_) => Ok(value),
            JV::Array(a) if a.is_empty() => Ok(json!({})),
            JV::String(s) => match serde_json::from_str::<JV>(s) {
                Ok(JV::Object(o)) => Ok(JV::Object(o)),
                _ => Err(bad("a table")),
            },
            _ => Err(bad("a table")),
        },
        "hotkey" => match &value {
            JV::String(s) => Ok(JV::String(crate::keys::normalize(s))),
            _ => Err(bad("a key chord such as alt+space")),
        },
        _ => match &value {
            JV::String(_) => Ok(value),
            JV::Number(n) => Ok(JV::String(n.to_string())),
            JV::Bool(b) => Ok(JV::String(b.to_string())),
            _ => Err(bad("text")),
        },
    }
}

const LUA_KEYWORDS: &[&str] = &[
    "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in",
    "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
];

pub fn lua_key(k: &str) -> String {
    let ident = !k.is_empty()
        && !k.starts_with(|c: char| c.is_ascii_digit())
        && k.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
        && !LUA_KEYWORDS.contains(&k);
    if ident {
        k.to_string()
    } else {
        format!("[{}]", lua_string(k))
    }
}

pub fn lua_string(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 32 => out.push_str(&format!("\\{:03}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

pub fn lua_value(out: &mut String, v: &JV, depth: usize) {
    match v {
        JV::Null => out.push_str("nil"),
        JV::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
        JV::Number(n) => out.push_str(&n.to_string()),
        JV::String(s) => out.push_str(&lua_string(s)),
        JV::Array(a) if a.iter().all(|x| !x.is_object() && !x.is_array()) => {
            out.push_str("{ ");
            for (i, x) in a.iter().enumerate() {
                if i > 0 {
                    out.push_str(", ");
                }
                lua_value(out, x, depth);
            }
            out.push_str(if a.is_empty() { "}" } else { " }" });
        }
        JV::Array(a) => {
            out.push_str("{\n");
            for x in a {
                out.push_str(&"  ".repeat(depth + 1));
                lua_value(out, x, depth + 1);
                out.push_str(",\n");
            }
            out.push_str(&"  ".repeat(depth));
            out.push('}');
        }
        JV::Object(o) => {
            if o.is_empty() {
                out.push_str("{}");
                return;
            }
            out.push_str("{\n");
            let mut keys: Vec<&String> = o.keys().collect();
            keys.sort();
            for k in keys {
                out.push_str(&"  ".repeat(depth + 1));
                out.push_str(&lua_key(k));
                out.push_str(" = ");
                lua_value(out, &o[k], depth + 1);
                out.push_str(",\n");
            }
            out.push_str(&"  ".repeat(depth));
            out.push('}');
        }
    }
}

// Settings block: parse `zwei.settings { … }` with byte spans and edit it in place,
// so comments, order and hand formatting survive and computed values are never rewritten.

type Span = std::ops::Range<usize>;

#[derive(Debug)]
enum Val {
    Lit(JV),
    Table(Tbl),
    Code,
}

#[derive(Debug)]
struct Entry {
    key: Option<String>,
    start: usize,
    vstart: usize,
    vend: usize,
    end: usize,
    sep: bool,
    val: Val,
}

#[derive(Debug)]
struct Tbl {
    open: usize,
    close: usize,
    entries: Vec<Entry>,
}

struct Block<'a> {
    src: &'a str,
    toks: Vec<crate::flow::Tok>,
    comments: Vec<Span>,
    i: usize,
}

impl<'a> Block<'a> {
    fn new(src: &'a str) -> Block<'a> {
        let (comments, toks) = crate::flow::lex(src)
            .into_iter()
            .partition::<Vec<_>, _>(|t| t.kind == crate::flow::Tk::Comment);
        Block {
            src,
            comments: comments.iter().map(|t| t.start..t.end).collect(),
            toks,
            i: 0,
        }
    }

    fn at(&self, k: usize) -> &str {
        self.toks.get(k).map_or("", |t| &self.src[t.start..t.end])
    }

    /// The last `zwei.settings { … }` or `zwei.settings({ … })` table in the block.
    fn root(src: &'a str) -> Option<(Block<'a>, Tbl)> {
        let mut b = Block::new(src);
        let k = (0..b.toks.len()).rev().find(|&k| {
            b.at(k) == "zwei"
                && b.at(k + 1) == "."
                && b.at(k + 2) == "settings"
                && (b.at(k + 3) == "{" || (b.at(k + 3) == "(" && b.at(k + 4) == "{"))
        })?;
        b.i = k + if b.at(k + 3) == "(" { 4 } else { 3 };
        let t = b.table()?;
        Some((b, t))
    }

    fn table(&mut self) -> Option<Tbl> {
        let open = self.toks.get(self.i)?.start;
        self.i += 1;
        let mut entries = Vec::new();
        loop {
            let start = self.toks.get(self.i)?.start;
            if self.at(self.i) == "}" {
                self.i += 1;
                return Some(Tbl {
                    open,
                    close: start,
                    entries,
                });
            }
            let mut key = None;
            let mut code = false;
            if self.toks[self.i].kind == crate::flow::Tk::Name && self.at(self.i + 1) == "=" {
                key = Some(self.at(self.i).to_string());
                self.i += 2;
            } else if self.at(self.i) == "[" {
                let k = self.i + 1;
                match self.toks.get(k) {
                    Some(t)
                        if t.kind == crate::flow::Tk::Str
                            && self.at(k + 1) == "]"
                            && self.at(k + 2) == "=" =>
                    {
                        key = crate::flow::decode_string(self.at(k));
                        code = key.is_none();
                        self.i = k + 3;
                    }
                    _ => code = true,
                }
            }
            let vstart = self.toks.get(self.i)?.start;
            let first = self.i;
            let mut val = Val::Code;
            if !code && self.at(self.i) == "{" {
                if let Some(t) = self
                    .table()
                    .filter(|_| matches!(self.at(self.i), "," | ";" | "}"))
                {
                    val = Val::Table(t);
                } else {
                    self.i = first;
                }
            }
            if matches!(val, Val::Code) {
                self.skip();
                if !code {
                    if let Some(v) = self.literal(first, self.i) {
                        val = Val::Lit(v);
                    }
                }
            }
            if self.i == first {
                return None;
            }
            let vend = self.toks[self.i - 1].end;
            let sep = matches!(self.at(self.i), "," | ";");
            if sep {
                self.i += 1;
            } else if self.at(self.i) != "}" {
                return None;
            }
            entries.push(Entry {
                key,
                start,
                vstart,
                vend,
                end: self.toks[self.i - 1].end,
                sep,
                val,
            });
        }
    }

    fn skip(&mut self) {
        let mut depth = 0i32;
        while let Some(t) = self.toks.get(self.i) {
            let s = &self.src[t.start..t.end];
            let name = t.kind == crate::flow::Tk::Name;
            if depth == 0 && t.kind == crate::flow::Tk::Sym && matches!(s, "," | ";" | "}") {
                return;
            }
            match s {
                "(" | "{" | "[" if !name => depth += 1,
                ")" | "}" | "]" if !name => depth -= 1,
                "function" | "if" | "do" | "repeat" if name => depth += 1,
                "end" | "until" if name => depth -= 1,
                _ => {}
            }
            self.i += 1;
        }
    }

    fn literal(&self, a: usize, b: usize) -> Option<JV> {
        use crate::flow::Tk;
        let num = |s: &str| {
            let hex = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X"));
            match hex {
                Some(h) => i64::from_str_radix(h, 16).ok().map(JV::from),
                None => s.parse::<i64>().map(JV::from).ok().or_else(|| {
                    s.parse::<f64>()
                        .ok()
                        .filter(|f| f.is_finite())
                        .map(|f| json!(f))
                }),
            }
        };
        match (b - a, self.toks.get(a).map(|t| t.kind)) {
            (1, Some(Tk::Str)) => crate::flow::decode_string(self.at(a)).map(JV::String),
            (1, Some(Tk::Num)) => num(self.at(a)),
            (1, Some(Tk::Name)) => match self.at(a) {
                "true" => Some(JV::Bool(true)),
                "false" => Some(JV::Bool(false)),
                _ => None,
            },
            (2, _) if self.at(a) == "-" && self.toks[a + 1].kind == Tk::Num => {
                match num(self.at(a + 1))? {
                    JV::Number(n) if n.is_i64() => Some(JV::from(-n.as_i64()?)),
                    JV::Number(n) => Some(json!(-n.as_f64()?)),
                    _ => None,
                }
            }
            _ => None,
        }
    }

    fn line_start(&self, at: usize) -> usize {
        self.src[..at].rfind('\n').map_or(0, |i| i + 1)
    }

    fn indent(&self, at: usize) -> &str {
        let s = &self.src[self.line_start(at)..];
        &s[..s.len() - s.trim_start_matches([' ', '\t']).len()]
    }

    fn owns_line(&self, at: usize) -> bool {
        self.src[self.line_start(at)..at].trim().is_empty()
    }

    /// End of the line after `at` when only blanks and a line comment follow, else `None`.
    fn rest_of_line(&self, at: usize) -> Option<usize> {
        let tail = &self.src[at..];
        let blank = tail.len() - tail.trim_start_matches([' ', '\t', '\r']).len();
        let mut j = at + blank;
        if let Some(c) = self.comments.iter().find(|c| c.start == j) {
            if self.src[c.clone()].contains('\n') {
                return None;
            }
            j = c.end;
            j += self.src[j..].len() - self.src[j..].trim_start_matches([' ', '\t', '\r']).len();
        }
        match self.src.as_bytes().get(j) {
            Some(b'\n') => Some(j + 1),
            None => Some(j),
            _ => None,
        }
    }

    fn removal(&self, t: &Tbl, idx: usize) -> Span {
        let e = &t.entries[idx];
        if self.owns_line(e.start) {
            if let Some(end) = self.rest_of_line(e.end) {
                return self.line_start(e.start)..end;
            }
        }
        if e.sep {
            let tail = &self.src[e.end..t.close];
            return e.start..e.end + tail.len() - tail.trim_start_matches([' ', '\t']).len();
        }
        match idx.checked_sub(1).map(|p| &t.entries[p]) {
            Some(prev) => prev.vend..e.end,
            None => e.start..e.end,
        }
    }

    fn commented(&self, t: &Tbl, except: &Span) -> bool {
        self.comments
            .iter()
            .any(|c| c.start > t.open && c.start < t.close && !except.contains(&c.start))
    }

    /// Start of the comment lines directly above the line at `at`.
    fn lead(&self, t: &Tbl, at: usize) -> usize {
        let mut start = self.line_start(at);
        while start > t.open + 1 {
            let prev = self.line_start(start - 1);
            if prev <= t.open || !self.src[prev..start].trim_start().starts_with("--") {
                break;
            }
            start = prev;
        }
        start
    }
}

enum Change {
    Same,
    Edit(Vec<(Span, String)>),
    Empty,
}

fn short(s: &str) -> bool {
    !s.contains('\n') && s.len() <= 72
}

/// Lua for a setting value: sorted keys, short lists on one line, nested tables one entry per line.
fn render(v: &JV, indent: &str, unit: &str, inline: bool) -> String {
    let inner = format!("{indent}{unit}");
    match v {
        JV::Array(a) if a.is_empty() => "{}".into(),
        JV::Object(o) if o.is_empty() => "{}".into(),
        JV::Array(a) => {
            let items: Vec<String> = a.iter().map(|x| render(x, &inner, unit, inline)).collect();
            let one = format!("{{ {} }}", items.join(", "));
            if inline || (short(&one) && a.iter().all(|x| !x.is_object() && !x.is_array())) {
                return one;
            }
            let mut out = String::from("{\n");
            for x in items {
                out.push_str(&format!("{inner}{x},\n"));
            }
            out + indent + "}"
        }
        JV::Object(o) => {
            let mut keys: Vec<&String> = o.keys().collect();
            keys.sort();
            let items: Vec<String> = keys
                .iter()
                .map(|k| format!("{} = {}", lua_key(k), render(&o[*k], &inner, unit, inline)))
                .collect();
            if inline {
                return format!("{{ {} }}", items.join(", "));
            }
            let mut out = String::from("{\n");
            for x in items {
                out.push_str(&format!("{inner}{x},\n"));
            }
            out + indent + "}"
        }
        v => {
            let mut out = String::new();
            lua_value(&mut out, v, 0);
            out
        }
    }
}

fn nest(rest: &[&str], v: JV) -> JV {
    rest.iter().rev().fold(v, |v, k| {
        let mut m = Map::new();
        m.insert((*k).to_string(), v);
        JV::Object(m)
    })
}

impl Block<'_> {
    fn unit(&self, t: &Tbl) -> String {
        let outer = self.indent(t.open);
        t.entries
            .iter()
            .find(|e| self.owns_line(e.start))
            .map(|e| self.indent(e.start))
            .and_then(|i| i.strip_prefix(outer).filter(|u| !u.is_empty()))
            .unwrap_or("  ")
            .to_string()
    }

    fn insert(&self, t: &Tbl, key: &str, v: &JV, unit: &str) -> Vec<(Span, String)> {
        let outer = self.indent(t.open).to_string();
        let multi = self.src[t.open..t.close].contains('\n');
        let field = |indent: &str, inline: bool| {
            format!("{} = {}", lua_key(key), render(v, indent, unit, inline))
        };
        if !multi && !self.commented(t, &(0..0)) {
            if t.entries.is_empty() {
                let inner = format!("{outer}{unit}");
                return vec![(
                    t.open..t.close + 1,
                    format!("{{\n{inner}{},\n{outer}}}", field(&inner, false)),
                )];
            }
            let text = field("", true);
            if let Some(e) = t
                .entries
                .iter()
                .find(|e| e.key.as_deref().is_some_and(|k| k > key))
            {
                return vec![(e.start..e.start, format!("{text}, "))];
            }
            let last = t.entries.last().unwrap();
            return vec![if last.sep {
                (last.end..last.end, format!(" {text},"))
            } else {
                (last.vend..last.vend, format!(", {text}"))
            }];
        }
        let indent = t
            .entries
            .iter()
            .find(|e| self.owns_line(e.start))
            .map_or(format!("{outer}{unit}"), |e| {
                self.indent(e.start).to_string()
            });
        let line = format!("{indent}{},\n", field(&indent, false));
        let after = t
            .entries
            .iter()
            .find(|e| self.owns_line(e.start) && e.key.as_deref().is_some_and(|k| k > key));
        if let Some(e) = after {
            let at = self.lead(t, e.start);
            return vec![(at..at, line)];
        }
        let (p, comma) = match t.entries.last() {
            Some(l) => (l.end, if l.sep { "" } else { "," }),
            None => (t.open + 1, ""),
        };
        match self.rest_of_line(p).filter(|&at| at <= t.close) {
            Some(at) if comma.is_empty() => vec![(at..at, line)],
            Some(at) => vec![(p..p, comma.into()), (at..at, line)],
            None => vec![(p..p, format!("{comma}\n{}", line.trim_end_matches('\n')))],
        }
    }

    fn set(
        &self,
        t: &Tbl,
        segs: &[&str],
        v: Option<&JV>,
        line: &dyn Fn(usize) -> usize,
    ) -> Result<Change, String> {
        let seg = segs[0];
        let unit = self.unit(t);
        let Some(idx) = t
            .entries
            .iter()
            .rposition(|e| e.key.as_deref() == Some(seg))
        else {
            return Ok(match v {
                None => Change::Same,
                Some(v) => Change::Edit(self.insert(t, seg, &nest(&segs[1..], v.clone()), &unit)),
            });
        };
        let e = &t.entries[idx];
        let remove = |t: &Tbl| {
            let span = self.removal(t, idx);
            if t.entries.len() == 1 && !self.commented(t, &span) {
                Change::Empty
            } else {
                Change::Edit(vec![(span, String::new())])
            }
        };
        let computed = || {
            Err(format!(
                "init.lua line {} computes this setting. Edit it there.",
                line(e.start)
            ))
        };
        match (&e.val, segs.len(), v) {
            (Val::Code, _, _) => computed(),
            (_, 1, None) => Ok(remove(t)),
            (Val::Table(sub), n, _) if n > 1 => match self.set(sub, &segs[1..], v, line)? {
                Change::Empty => Ok(remove(t)),
                c => Ok(c),
            },
            (_, n, Some(v)) => {
                let v = nest(&segs[1..n], v.clone());
                let text = render(
                    &v,
                    self.indent(e.start),
                    &unit,
                    !self.src[t.open..t.close].contains('\n'),
                );
                Ok(if self.src[e.vstart..e.vend] == text {
                    Change::Same
                } else {
                    Change::Edit(vec![(e.vstart..e.vend, text)])
                })
            }
            (_, _, None) => Ok(Change::Same),
        }
    }
}

/// Literal values of a parsed table, keyed by dotted path, plus each path's line offset and whether code computes it.
fn walk_block(t: &Tbl, prefix: &str, out: &mut Vec<(String, usize, Option<JV>)>) {
    for e in &t.entries {
        let Some(k) = &e.key else { continue };
        let key = if prefix.is_empty() {
            k.clone()
        } else {
            format!("{prefix}.{k}")
        };
        match &e.val {
            Val::Lit(v) => out.push((key, e.start, Some(v.clone()))),
            Val::Code => out.push((key, e.start, None)),
            Val::Table(sub) => {
                out.push((key.clone(), e.start, Some(table_json(sub))));
                walk_block(sub, &key, out);
            }
        }
    }
}

fn table_json(t: &Tbl) -> JV {
    let mut arr = Vec::new();
    let mut map = Map::new();
    for e in &t.entries {
        let v = match &e.val {
            Val::Lit(v) => v.clone(),
            Val::Table(sub) => table_json(sub),
            Val::Code => JV::Null,
        };
        match &e.key {
            Some(k) => {
                map.insert(k.clone(), v);
            }
            None => arr.push(v),
        }
    }
    if map.is_empty() {
        JV::Array(arr)
    } else {
        JV::Object(map)
    }
}

/// Apply one change to a settings block, or explain why it can't be done safely.
fn edit_block(
    block: &str,
    key: &str,
    value: Option<&JV>,
    line: &dyn Fn(usize) -> usize,
) -> Result<String, String> {
    let broken = || {
        "Zwei can't find `zwei.settings { … }` in the settings block. Fix init.lua and reload."
            .to_string()
    };
    let (b, root) = Block::root(block).ok_or_else(broken)?;
    let segs: Vec<&str> = key.split('.').collect();
    let mut edits = match b.set(&root, &segs, value, line)? {
        Change::Same => return Ok(block.to_string()),
        Change::Edit(e) => e,
        Change::Empty => vec![(root.open..root.close + 1, "{}".to_string())],
    };
    edits.sort_by_key(|(r, _)| std::cmp::Reverse(r.start));
    let mut out = block.to_string();
    for (r, s) in edits {
        out.replace_range(r, &s);
    }
    let check = mlua::Lua::new();
    if let Err(e) = check
        .load(out.as_str())
        .set_name("=settings")
        .into_function()
    {
        return Err(format!(
            "Zwei stopped a settings write that would break init.lua ({e}). Edit it by hand."
        ));
    }
    let tree = |s: &str| -> Option<Vec<(String, Option<JV>)>> {
        let (_, t) = Block::root(s)?;
        let mut v = Vec::new();
        walk_block(&t, "", &mut v);
        Some(v.into_iter().map(|(k, _, v)| (k, v)).collect())
    };
    let (before, after) = (
        tree(block).ok_or_else(broken)?,
        tree(&out).ok_or_else(broken)?,
    );
    let other = |v: &[(String, Option<JV>)]| -> Vec<(String, Option<JV>)> {
        let mut v: Vec<_> = v
            .iter()
            .filter(|(k, _)| {
                k != key && !k.starts_with(&format!("{key}.")) && !key.starts_with(&format!("{k}."))
            })
            .cloned()
            .collect();
        v.sort_by(|a, b| a.0.cmp(&b.0));
        v.dedup_by(|a, b| a.0 == b.0);
        v.into_iter()
            .map(|(k, v)| (k, v.map(|v| norm(&v))))
            .collect()
    };
    let got = after
        .iter()
        .rev()
        .find(|(k, _)| k == key)
        .map(|(_, v)| v.clone());
    let ok = other(&before) == other(&after)
        && match value {
            Some(v) => got.flatten().map(|g| norm(&g)) == Some(norm(v)),
            None => got.is_none(),
        };
    if !ok {
        return Err(
            "Zwei couldn't update the settings block safely. Edit init.lua by hand.".into(),
        );
    }
    Ok(out)
}

/// Empty tables compare equal whether they came from a list or a map.
fn norm(v: &JV) -> JV {
    match v {
        JV::Object(o) if o.is_empty() => JV::Array(Vec::new()),
        JV::Object(o) => JV::Object(o.iter().map(|(k, v)| (k.clone(), norm(v))).collect()),
        JV::Array(a) => JV::Array(a.iter().map(norm).collect()),
        JV::Number(n) => n.as_f64().map_or(v.clone(), |f| json!(f)),
        v => v.clone(),
    }
}

#[cfg(test)]
mod edit_tests {
    use super::*;

    #[test]
    fn credential_settings_stay_private() {
        let dir = std::env::temp_dir().join(format!("zwei-credential-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut opts = Options::new(dir.join("init.lua"));
        let key = "fixture.token";
        opts.define(OptionDef {
            key: key.into(),
            kind: "credential".into(),
            provider: "Set API Token".into(),
            default: json!(""),
            ..Default::default()
        });
        opts.load_user(json!({"fixture": {"token": "legacy-marker"}}), true);
        assert_eq!(opts.get(key), "legacy-marker");
        assert!(!opts.schema().to_string().contains("legacy-marker"));
        assert!(!opts.render().contains("legacy-marker"));
        let err = opts.set(key, json!("new-marker"), true).unwrap_err();
        assert!(!err.contains("new-marker"));
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
        std::fs::remove_dir(dir).unwrap();
    }

    #[test]
    fn saves_code_and_preserves_unmanaged_lua() {
        let dir = std::env::temp_dir().join(format!("zwei-option-edit-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("init.lua");
        let source = "local sample = [=[\n-- zwei:settings begin\n-- zwei:settings end\n]=]\r\nzwei.opt.look.theme = 'glass'  -- keep\r\n";
        std::fs::write(&path, source).unwrap();
        let mut opts = Options::new(path.clone());
        opts.define(OptionDef {
            key: "look.theme".into(),
            kind: "string".into(),
            default: json!("glass"),
            ..Default::default()
        });
        opts.define(OptionDef {
            key: "other.on".into(),
            kind: "bool".into(),
            default: json!(true),
            ..Default::default()
        });
        assert_eq!(opts.startup(), (String::new(), None));
        opts.load_user(json!({"other":{"on":false}}), false);
        opts.set("look.theme", json!("glass"), false).unwrap();
        opts.locate("look.theme", Some(format!("@{}", path.display())), 5);
        opts.set("other.on", json!(true), true).unwrap();
        opts.set("look.theme", json!("nørd"), true).unwrap();
        let saved = std::fs::read_to_string(&path).unwrap();
        assert!(saved.ends_with(&source.replace("'glass'", "\"nørd\"")));
        assert_eq!(opts.get("other.on"), json!(true));
        assert!(opts.unset("look.theme").unwrap());
        assert!(std::fs::read_to_string(&path)
            .unwrap()
            .ends_with("  -- keep\r\n"));
        let external = std::fs::read_to_string(&path)
            .unwrap()
            .replace("on = true", "on = false");
        std::fs::write(&path, &external).unwrap();
        assert!(opts.set("other.on", json!(false), true).is_err());
        assert_eq!(opts.get("other.on"), json!(true));
        assert_eq!(std::fs::read_to_string(&path).unwrap(), external);
        std::fs::remove_dir_all(dir).unwrap();
    }
}

#[cfg(test)]
mod block_tests {
    use super::*;

    fn eval(block: &str) -> JV {
        let lua = mlua::Lua::new();
        lua.load("zwei = { settings = function(t) S = t end }")
            .exec()
            .unwrap();
        lua.load(block).exec().unwrap();
        crate::conv::to_json(&lua.globals().get::<mlua::Value>("S").unwrap())
    }

    fn open(path: &std::path::Path) -> Options {
        let mut o = Options::new(path.to_path_buf());
        for (key, kind, default) in [
            ("appearance.width", "int", json!(640)),
            ("appearance.theme", "string", json!("glass")),
            ("appearance.font", "string", json!("")),
            ("appearance.opacity", "number", json!(0)),
            ("launcher.max_results", "int", json!(50)),
            ("launcher.aliases", "map", json!({})),
            ("launcher.remember_for", "duration", json!(600)),
            ("search.order", "list", json!([])),
            ("search.learn", "bool", json!(true)),
        ] {
            o.define(OptionDef {
                key: key.into(),
                kind: kind.into(),
                default,
                ..Default::default()
            });
        }
        let (block, _) = o.startup();
        if !block.is_empty() {
            o.load_user(eval(&block), true);
        }
        o
    }

    const B: &str = "-- zwei:settings begin (edited by Settings and `zwei config`)\n";
    const E: &str = "-- zwei:settings end\n";

    #[test]
    fn writer_cases() {
        let long: Vec<String> = (0..12).map(|i| format!("source{i}")).collect();
        type Case<'a> = (
            &'a str,
            String,
            Vec<(&'a str, Option<JV>)>,
            Result<String, &'a str>,
        );
        let cases: Vec<Case> = vec![
            ("creates block after shebang", "#!/usr/bin/env zwei\nprint(1)\n".into(),
             vec![("appearance.width", Some(json!(700)))],
             Ok(format!("#!/usr/bin/env zwei\n{B}zwei.settings {{\n  appearance = {{\n    width = 700,\n  }},\n}}\n{E}\nprint(1)\n"))),
            ("changes value, keeps comments", format!("{B}-- my look\nzwei.settings {{\n  appearance = {{\n    width = 800, -- wide\n  }},\n}}\n{E}"),
             vec![("appearance.width", Some(json!(900)))],
             Ok(format!("{B}-- my look\nzwei.settings {{\n  appearance = {{\n    width = 900, -- wide\n  }},\n}}\n{E}"))),
            ("inserts in order, keeps hand indent", format!("{B}zwei.settings {{\n    appearance = {{\n        -- serif\n        font = \"Georgia\",\n        width = 800\n    }},\n}}\n{E}"),
             vec![("appearance.theme", Some(json!("nord"))), ("appearance.opacity", Some(json!(0.5)))],
             Ok(format!("{B}zwei.settings {{\n    appearance = {{\n        -- serif\n        font = \"Georgia\",\n        opacity = 0.5,\n        theme = \"nord\",\n        width = 800\n    }},\n}}\n{E}"))),
            ("appends with comma", format!("{B}zwei.settings {{\n  appearance = {{\n    font = \"Menlo\" -- mono\n  }},\n}}\n{E}"),
             vec![("appearance.width", Some(json!(700)))],
             Ok(format!("{B}zwei.settings {{\n  appearance = {{\n    font = \"Menlo\", -- mono\n    width = 700,\n  }},\n}}\n{E}"))),
            ("removes back to default and drops empty table", format!("{B}zwei.settings {{\n  appearance = {{\n    width = 700,\n  }},\n  search = {{ learn = false }},\n}}\n{E}"),
             vec![("appearance.width", Some(json!(640)))],
             Ok(format!("{B}zwei.settings {{\n  search = {{ learn = false }},\n}}\n{E}"))),
            ("keeps a commented table when emptied", format!("{B}zwei.settings {{\n  appearance = {{\n    -- try nord later\n    width = 700,\n  }},\n}}\n{E}"),
             vec![("appearance.width", None)],
             Ok(format!("{B}zwei.settings {{\n  appearance = {{\n    -- try nord later\n  }},\n}}\n{E}"))),
            ("inline table", format!("{B}zwei.settings {{ launcher = {{ max_results = 10 }} }}\n{E}"),
             vec![("launcher.aliases", Some(json!({"g": "google"}))), ("appearance.width", Some(json!(700)))],
             Ok(format!("{B}zwei.settings {{ appearance = {{ width = 700 }}, launcher = {{ aliases = {{ g = \"google\" }}, max_results = 10 }} }}\n{E}"))),
            ("empty root", format!("{B}zwei.settings {{}}\n{E}"),
             vec![("search.learn", Some(json!(false)))],
             Ok(format!("{B}zwei.settings {{\n  search = {{\n    learn = false,\n  }},\n}}\n{E}"))),
            ("lists, maps and escapes", String::new(),
             vec![("search.order", Some(json!(["apps", "files"]))),
                  ("launcher.aliases", Some(json!({"g": "go \"now\"\\\n", "my key": "x", "end": "y"})))],
             Ok(format!("{B}zwei.settings {{\n  launcher = {{\n    aliases = {{\n      [\"end\"] = \"y\",\n      g = \"go \\\"now\\\"\\\\\\n\",\n      [\"my key\"] = \"x\",\n    }},\n  }},\n  search = {{\n    order = {{ \"apps\", \"files\" }},\n  }},\n}}\n{E}"))),
            ("long list wraps", String::new(), vec![("search.order", Some(json!(long)))],
             Ok(format!("{B}zwei.settings {{\n  search = {{\n    order = {{\n{}    }},\n  }},\n}}\n{E}", long.iter().map(|s| format!("      \"{s}\",\n")).collect::<String>()))),
            ("duration as text", String::new(), vec![("launcher.remember_for", Some(json!("25m")))],
             Ok(format!("{B}zwei.settings {{\n  launcher = {{\n    remember_for = \"25m\",\n  }},\n}}\n{E}"))),
            ("last entry without comma removed", format!("{B}zwei.settings {{\n  search = {{ order = {{ \"a\" }}, learn = false }}\n}}\n{E}"),
             vec![("search.learn", None)],
             Ok(format!("{B}zwei.settings {{\n  search = {{ order = {{ \"a\" }} }}\n}}\n{E}"))),
            ("computed value is never clobbered", format!("{B}local w = 600\nzwei.settings {{\n  appearance = {{\n    width = w + 40,\n  }},\n}}\n{E}"),
             vec![("appearance.width", Some(json!(900)))], Err("line 5 computes")),
            ("computed table is never clobbered", format!("{B}local look = {{ width = 700 }}\nzwei.settings {{\n  appearance = look,\n}}\n{E}"),
             vec![("appearance.font", Some(json!("Menlo")))], Err("line 4 computes")),
            ("other computed entries survive", format!("{B}zwei.settings {{\n  appearance = {{ width = 600 + 40 }},\n  search = {{ learn = os.getenv(\"X\") == nil }},\n}}\n{E}"),
             vec![("appearance.font", Some(json!("Menlo")))],
             Ok(format!("{B}zwei.settings {{\n  appearance = {{ font = \"Menlo\", width = 600 + 40 }},\n  search = {{ learn = os.getenv(\"X\") == nil }},\n}}\n{E}"))),
        ];
        let dir = std::env::temp_dir().join(format!("zwei-block-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        for (i, (name, before, ops, want)) in cases.into_iter().enumerate() {
            let path = dir.join(format!("init{i}.lua"));
            std::fs::write(&path, &before).unwrap();
            let mut o = open(&path);
            let mut err = None;
            for (k, v) in &ops {
                let r = match v {
                    Some(v) => o.set(k, v.clone(), true).map(|_| ()),
                    None => o.unset(k).map(|_| ()),
                };
                if let Err(e) = r {
                    err = Some(e);
                    break;
                }
            }
            let after = std::fs::read_to_string(&path).unwrap();
            match want {
                Ok(want) => {
                    assert_eq!(err, None, "{name}");
                    assert_eq!(after, want, "{name}");
                    let mut again = open(&path);
                    for d in &o.defs {
                        assert_eq!(
                            norm(&again.get(&d.key)),
                            norm(&o.get(&d.key)),
                            "{name}: reload {}",
                            d.key
                        );
                    }
                    for (k, v) in &ops {
                        assert_eq!(
                            again.get(k),
                            v.clone()
                                .map(|v| coerce(again.def(k).unwrap(), v).unwrap())
                                .unwrap_or_else(|| again.def(k).unwrap().default.clone()),
                            "{name}: {k}"
                        );
                        let _ = match v {
                            Some(v) => again.set(k, v.clone(), true).map(|_| ()),
                            None => again.unset(k).map(|_| ()),
                        };
                    }
                    assert_eq!(
                        std::fs::read_to_string(&path).unwrap(),
                        want,
                        "{name}: fixed point"
                    );
                }
                Err(msg) => {
                    assert!(
                        err.as_deref().is_some_and(|e| e.contains(msg)),
                        "{name}: {err:?}"
                    );
                    assert_eq!(after, before, "{name}: untouched");
                    let k = ops[0].0;
                    let d = o.describe(o.def(k).unwrap());
                    assert_eq!(
                        (d["computed"].clone(), d["editable"].clone()),
                        (json!(true), json!(false)),
                        "{name}"
                    );
                }
            }
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}
