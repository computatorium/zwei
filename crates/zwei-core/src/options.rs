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
        change(&mut next, &key.split('.').collect::<Vec<_>>(), value);
        let block = self.render_values(&next, false);
        self.write_block(&block)?;
        self.user = next;
        self.user_loaded = true;
        self.disk_block = Some(block);
        Ok(())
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
                format!("{}{sep}{block}\n{}", &old[..start], &old[start..])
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
        if !self.backed_up && !old.is_empty() {
            self.backed_up = std::fs::copy(&path, path.with_extension("lua.bak")).is_ok();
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
        let mut out =
            format!("{FENCE_BEGIN} (edited by Settings and `zwei config`)\nzwei.settings ");
        self.table(&mut out, values, "", 0, redact);
        out.push_str(&format!("\n{FENCE_END}\n"));
        out
    }

    fn table(
        &self,
        out: &mut String,
        o: &Map<String, JV>,
        prefix: &str,
        depth: usize,
        redact: bool,
    ) {
        if o.is_empty() {
            out.push_str("{}");
            return;
        }
        out.push_str("{\n");
        let mut keys: Vec<&String> = o.keys().collect();
        keys.sort();
        for k in keys {
            let key = if prefix.is_empty() {
                k.clone()
            } else {
                format!("{prefix}.{k}")
            };
            if redact && self.def(&key).is_some_and(|d| d.kind == "credential") {
                continue;
            }
            out.push_str(&"  ".repeat(depth + 1));
            out.push_str(&lua_key(k));
            out.push_str(" = ");
            match (&o[k], self.def(&key)) {
                (JV::Object(child), None) => self.table(out, child, &key, depth + 1, redact),
                (v, Some(d)) if d.kind == "duration" => match v.as_f64() {
                    Some(secs) => out.push_str(&lua_string(&format_duration(secs))),
                    None => lua_value(out, v, depth + 1),
                },
                (v, _) => lua_value(out, v, depth + 1),
            }
            out.push_str(",\n");
        }
        out.push_str(&"  ".repeat(depth));
        out.push('}');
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
        for d in &self.defs {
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
                    .filter(|d| d.page_id() == id.as_str())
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
                json!({
                    "id": id,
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
        json!({
            "editable": !self.session.contains_key(&d.key) || location.is_some_and(|loc| loc.literal.is_some()),
            "source": location.map(|loc| &loc.path), "line": location.map(|loc| loc.line),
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
