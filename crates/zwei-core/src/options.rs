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
    pub fn label(&self) -> std::borrow::Cow<'_, str> {
        if self.title.is_empty() {
            title_case(self.key.rsplit('.').next().unwrap_or("")).into()
        } else {
            self.title.as_str().into()
        }
    }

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

#[derive(Clone, Default)]
pub struct Options {
    pub defs: Vec<OptionDef>,
    index: HashMap<String, usize>,
    groups: HashMap<String, ()>,
    /// The settings block and unfenced `zwei.settings` trees as written, and their nested forms.
    user_raw: Map<String, JV>,
    declared_raw: Vec<Map<String, JV>>,
    dotted: bool,
    user: Map<String, JV>,
    user_loaded: bool,
    declared: Map<String, JV>,
    twice: Vec<String>,
    locations: HashMap<String, Location>,
    source: String,
    disk_block: Option<String>,
    read_error: Option<String>,
    session: Map<String, JV>,
    themes: Vec<(String, Map<String, JV>)>,
    pages: Vec<Page>,
    path: PathBuf,
    backed_up: bool,
    staging: bool,
    /// A computed entry blocks edits to its descendants. A protected table blocks replacement only.
    protected: HashMap<String, usize>,
    block_keys: HashMap<String, (usize, bool)>,
    block_line: usize,
    /// Effective values read since the last change.
    cache: std::cell::RefCell<HashMap<String, JV>>,
}

pub const FENCE_BEGIN: &str = "-- zwei:settings begin";
pub const FENCE_END: &str = "-- zwei:settings end";

fn resolved_config(path: &std::path::Path) -> Result<PathBuf, String> {
    match path.canonicalize() {
        Ok(real) => Ok(real),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound && !path.is_symlink() => {
            let parent = path.parent().ok_or("Missing configuration directory")?;
            Ok(parent
                .canonicalize()
                .map_err(|e| e.to_string())?
                .join(path.file_name().ok_or("Missing configuration file")?))
        }
        Err(e) => Err(format!("{}: {e}", path.display())),
    }
}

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
        self.dotted |= has_dots(&values);
        if managed {
            self.user_raw = values;
            self.user_loaded = true;
        } else {
            self.declared_raw.push(values);
        }
        self.normalize();
    }

    /// Expand dotted keys in the stored trees, now that more options may be defined.
    fn normalize(&mut self) {
        let mut twice = Vec::new();
        self.user = self.expand(&self.user_raw, &mut twice);
        self.twice = twice;
        fn merge(
            index: &HashMap<String, usize>,
            prefix: &str,
            to: &mut Map<String, JV>,
            from: Map<String, JV>,
        ) {
            for (key, value) in from {
                let full = join(prefix, &key);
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
        let mut declared = Map::new();
        for raw in &self.declared_raw {
            let tree = self.expand(raw, &mut Vec::new());
            merge(&self.index, "", &mut declared, tree);
        }
        self.declared = declared;
        self.cache.get_mut().clear();
    }

    /// A settings tree with dotted keys (`["launcher.hotkey"] = …`) nested like `launcher = { hotkey = … }`,
    /// at any depth. A defined option's value stays whole. When both forms set a key, the more dotted one wins.
    fn expand(&self, raw: &Map<String, JV>, twice: &mut Vec<String>) -> Map<String, JV> {
        let mut out = Map::new();
        self.put_all(&mut out, "", raw, twice);
        out
    }

    fn put_all(
        &self,
        out: &mut Map<String, JV>,
        prefix: &str,
        from: &Map<String, JV>,
        twice: &mut Vec<String>,
    ) {
        let mut keys: Vec<&String> = from.keys().collect();
        keys.sort_by_key(|k| (k.matches('.').count(), k.as_str()));
        for k in keys {
            self.put(out, prefix, k, from[k].clone(), twice);
        }
    }

    fn put(
        &self,
        out: &mut Map<String, JV>,
        prefix: &str,
        key: &str,
        value: JV,
        twice: &mut Vec<String>,
    ) {
        let full = join(prefix, key);
        if let Some((head, tail)) = key.split_once('.') {
            let at = join(prefix, head);
            let child = out
                .entry(head.to_string())
                .or_insert_with(|| JV::Object(Map::new()));
            if !child.is_object() {
                twice.push(at.clone());
                *child = JV::Object(Map::new());
            }
            let child = child.as_object_mut().unwrap();
            if self.index.contains_key(&at) {
                // The rest names an entry of a table option, such as `["search.reserve.files.root"]`.
                if child.insert(tail.to_string(), value).is_some() {
                    twice.push(full);
                }
            } else {
                self.put(child, &at, tail, value, twice);
            }
            return;
        }
        match value {
            JV::Object(m) if !self.index.contains_key(&full) => {
                let child = out
                    .entry(key.to_string())
                    .or_insert_with(|| JV::Object(Map::new()));
                if !child.is_object() {
                    twice.push(full.clone());
                    *child = JV::Object(Map::new());
                }
                self.put_all(child.as_object_mut().unwrap(), &full, &m, twice);
            }
            v => {
                if out.insert(key.to_string(), v).is_some() {
                    twice.push(full);
                }
            }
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
        let renormalize = self.dotted
            && (Self::value_at(&self.user, &def.key).is_some_and(JV::is_object)
                || Self::value_at(&self.declared, &def.key).is_some_and(JV::is_object));
        match self.index.get(&def.key) {
            Some(&i) => self.defs[i] = def,
            None => {
                self.index.insert(def.key.clone(), self.defs.len());
                self.defs.push(def);
            }
        }
        if renormalize {
            self.normalize();
        }
        self.cache.get_mut().clear();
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
        self.with(key, JV::clone)
    }

    /// Reads `key`'s effective value without copying it.
    pub fn with<R>(&self, key: &str, f: impl FnOnce(&JV) -> R) -> R {
        if let Some(v) = self.cache.borrow().get(key) {
            return f(v);
        }
        let v = self.resolve(key, None);
        let r = f(&v);
        self.cache.borrow_mut().insert(key.to_string(), v);
        r
    }

    fn resolve(&self, key: &str, preset: Option<&Map<String, JV>>) -> JV {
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
            .or_else(|| match preset {
                Some(values) => values.get(key).and_then(valid),
                None => self.theme_value(key).and_then(valid),
            })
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
            self.cache.get_mut().clear();
            return Ok(value);
        }
        self.validate(key, &value)?;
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

    /// Rename an item and its hotkeys, aliases and favorites in one file replacement.
    pub fn set_many(&mut self, values: &Map<String, JV>) -> Result<(), String> {
        if values.len() < 2 {
            if let Some((key, value)) = values.iter().next() {
                self.set(key, value.clone(), true)?;
            }
            return Ok(());
        }
        let mut next = self.clone();
        next.staging = true;
        for (key, value) in values {
            next.set(key, value.clone(), true)?;
        }
        next.staging = false;
        if next.source != self.source {
            let expected = self.source.clone();
            self.write_config(|old| {
                if old != expected {
                    return Err("init.lua changed on disk. Reload the config and try again.".into());
                }
                Ok(next.source.clone())
            })?;
            next.backed_up = self.backed_up;
        }
        *self = next;
        Ok(())
    }

    fn validate(&self, key: &str, value: &JV) -> Result<(), String> {
        if key == "appearance.theme"
            && !self
                .themes
                .iter()
                .any(|(name, _)| Some(name.as_str()) == value.as_str())
        {
            return Err(format!("Unknown theme {value}. Choose a registered theme."));
        }
        if self.def(key).is_some_and(|d| d.kind == "hotkey") {
            if let Some(chord) = value.as_str().filter(|s| !supported_chord(s)) {
                return Err(format!(
                    "Unsupported shortcut ‘{chord}’ for `{key}`. Record a shortcut in Settings."
                ));
            }
        }
        Ok(())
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
        self.cache.get_mut().clear();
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
            if Self::value_at(&self.user, key).is_none()
                && Self::value_at(&self.declared, key).is_some()
            {
                return Err(format!(
                    "`{key}` is inherited. Edit its zwei.settings declaration and reload."
                ));
            }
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
        self.cache.get_mut().clear();
        Ok(())
    }

    fn save(&mut self, key: &str, value: Option<JV>) -> Result<(), String> {
        if let Some(e) = &self.read_error {
            return Err(e.clone());
        }
        if self.disk_block.is_some() && !self.user_loaded {
            return Err("Fix the settings block in init.lua and reload before editing it.".into());
        }
        self.check_edit(key)?;
        if Self::value_at(&self.user, key) == value.as_ref() {
            return Ok(());
        }
        let mut raw = self.user_raw.clone();
        let stored = value.as_ref().map(|v| match (self.def(key), v.as_f64()) {
            (Some(d), Some(secs)) if d.kind == "duration" => JV::String(format_duration(secs)),
            _ => v.clone(),
        });
        remove_key(&mut raw, key);
        if let Some(value) = value {
            let mut node = &mut raw;
            let mut parts = key.split('.').peekable();
            while let Some(part) = parts.next() {
                if parts.peek().is_none() {
                    node.insert(part.into(), value);
                    break;
                }
                let child = node.entry(part).or_insert_with(|| json!({}));
                if child.as_array().is_some_and(Vec::is_empty) {
                    *child = json!({});
                }
                node = child
                    .as_object_mut()
                    .ok_or("Edit the conflicting settings in init.lua and reload.")?;
            }
        }
        let next = self.expand(&raw, &mut Vec::new());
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
        self.apply_block(raw, next, block);
        Ok(())
    }

    fn apply_block(&mut self, raw: Map<String, JV>, next: Map<String, JV>, block: String) {
        self.dotted |= has_dots(&raw);
        self.user_raw = raw;
        self.user = next;
        self.user_loaded = true;
        self.cache.get_mut().clear();
        self.disk_block = Some(block);
        self.index_block();
    }

    fn check_edit(&self, key: &str) -> Result<(), String> {
        if let Some((line, true)) = self.block_key(key) {
            return Err(format!("Edit `{key}` in init.lua at line {line} to preserve code, comments or dotted entries."));
        }
        Ok(())
    }

    pub fn reset_managed(&mut self, keys: &[String]) -> Result<(), String> {
        let Some(block) = &self.disk_block else {
            return Err("Reload your settings and try again.".into());
        };
        let mut raw = self.user_raw.clone();
        let mut selected = HashSet::new();
        for key in keys {
            if self.def(key).is_none()
                || self.session.contains_key(key)
                || !self.user_loaded
                || self.block_key(key).is_none()
                || Self::value_at(&self.user, key).is_none()
                || !selected.insert(key.as_str())
            {
                return Err(format!(
                    "Cannot reset `{key}`. Reload your settings and try again."
                ));
            }
            self.check_edit(key)?;
            remove_key(&mut raw, key);
        }
        let block = remove_entries(block, &selected)?;
        self.write_block(&block)?;
        let next = self.expand(&raw, &mut Vec::new());
        self.apply_block(raw, next, block);
        Ok(())
    }

    fn index_block(&mut self) {
        self.block_keys.clear();
        self.protected.clear();
        let (Some(block), Ok(Some(range))) = (&self.disk_block, block_range(&self.source)) else {
            return;
        };
        self.block_line = self.source[..range.start].matches('\n').count() + 1;
        let Some((b, root)) = Block::root(block) else {
            self.block_keys
                .insert(String::new(), (self.block_line, true));
            return;
        };
        let mut start = 0;
        let mut line = self.block_line;
        b.index(
            &root,
            "",
            &mut self.block_keys,
            &mut self.protected,
            &mut |at| {
                line += block[start..at].matches('\n').count();
                start = at;
                line
            },
        );
    }

    /// The settings-block line of `key`, and whether code there computes it or a table holding it.
    fn block_key(&self, key: &str) -> Option<(usize, bool)> {
        let mut found = self
            .protected
            .get(key)
            .map(|line| (*line, true))
            .or_else(|| self.block_keys.get(key).copied());
        let mut prefix = key;
        while let Some((head, _)) = prefix.rsplit_once('.') {
            prefix = head;
            if let Some(&(line, true)) = self.block_keys.get(prefix) {
                found = Some((line, true));
            }
        }
        self.block_keys.get("").copied().or(found)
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
                        if let Err(e) = coerce(d, v.clone()).and_then(|v| o.validate(&key, &v)) {
                            out.push(e);
                        }
                    }
                    (None, JV::Object(child)) if o.is_group(&key) || child.len() == 1 => {
                        leaves(o, &key, child, out)
                    }
                    (None, _) => out.push(o.unknown(&key)),
                }
            }
        }
        let mut out: Vec<String> = self
            .twice
            .iter()
            .map(|k| format!("`{k}` is set twice in the settings block. Keep one."))
            .collect();
        leaves(self, "", &self.user, &mut out);
        out.dedup();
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
            let old_line = loc.line;
            if old_line > threshold {
                loc.line = loc.line.saturating_add_signed(delta);
            }
            // Other edits to init.lua may have relocated code since it ran.
            if let Some(span) = &loc.literal {
                let now = self.source.lines().nth(loc.line.saturating_sub(1));
                if now != previous.lines().nth(old_line.saturating_sub(1))
                    || now.is_none_or(|s| span.end > s.len())
                {
                    loc.literal = None;
                }
            }
        }
        Ok(())
    }

    pub fn save_source(
        &mut self,
        target: &str,
        expected: Option<&str>,
        text: &str,
    ) -> Result<(), String> {
        let path = self.path.clone();
        self.write_config(|old| {
            let resolved = resolved_config(&path)?;
            if resolved != std::path::Path::new(target)
                || expected != resolved.exists().then_some(old)
            {
                return Err("init.lua changed on disk. Copy your edits, choose Revert, then paste them back.".into());
            }
            block_range(text)?;
            let mut code = text.trim_start_matches('\u{feff}');
            if code.starts_with("#!") {
                code = code.find('\n').map_or("", |i| &code[i..]);
            }
            mlua::Lua::new().load(code).set_name("@init.lua")
                .into_function().map_err(|e| e.to_string())?;
            Ok(text.into())
        })
    }

    fn write_config(
        &mut self,
        edit: impl FnOnce(&str) -> Result<String, String>,
    ) -> Result<(), String> {
        use std::os::fd::AsRawFd;
        if self.staging {
            self.source = edit(&self.source)?;
            return Ok(());
        }
        let path = resolved_config(&self.path)?;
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
        if resolved_config(&self.path)? != path {
            return Err("The init.lua link changed. Reload your settings.".into());
        }
        let old = read_config(&path)?;
        let out = edit(&old)?;
        if !self.backed_up && path.exists() {
            use std::io::Write;
            let bak = path.with_extension("lua.bak");
            let error = |e| format!("Cannot back up {}: {e}", path.display());
            let (tmp, mut file) = crate::writer::temp(dir, 0o600).map_err(error)?;
            if let Err(e) = file
                .write_all(old.as_bytes())
                .and_then(|_| file.sync_all())
                .and_then(|_| std::fs::rename(&tmp, &bak))
            {
                let _ = std::fs::remove_file(tmp);
                return Err(error(e));
            }
            self.backed_up = true;
        }
        crate::writer::atomic_mode(&path, out.as_bytes(), 0o600)
            .map_err(|e| format!("{}: {e}", path.display()))?;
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
        include_str!("../../../lua/zwei/types.lua").hash(&mut h);
        for d in self.defs.iter().filter(|d| !d.hidden) {
            (&d.key, &d.kind, &d.title, &d.choices).hash(&mut h);
            match &d.default {
                JV::Bool(_) | JV::Number(_) | JV::String(_) => d.default.hash(&mut h),
                _ => 0_u8.hash(&mut h),
            }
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
        self.cache.get_mut().clear();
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

    /// Project a theme without changing the live option cache or notifying watchers.
    pub fn projection(
        &self,
        theme: Option<&str>,
    ) -> Result<impl Fn(&OptionDef) -> JV + '_, String> {
        let preset = theme
            .map(|name| {
                self.themes
                    .iter()
                    .find(|(n, _)| n == name)
                    .ok_or_else(|| format!("Unknown theme {name}"))
            })
            .transpose()?;
        Ok(move |d: &OptionDef| match preset {
            Some((name, _)) if d.key == "appearance.theme" => JV::String(name.clone()),
            Some((_, values)) if d.kind != "credential" => self.resolve(&d.key, Some(values)),
            _ => self.public_value(d),
        })
    }

    pub fn choices<'a>(&'a self, d: &'a OptionDef) -> Vec<&'a str> {
        if d.key == "appearance.theme" {
            self.themes.iter().map(|(n, _)| n.as_str()).collect()
        } else {
            d.choices.iter().map(String::as_str).collect()
        }
    }

    pub fn describe(&self, d: &OptionDef) -> JV {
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
        let managed = block.is_some() && Self::value_at(&self.user, &d.key).is_some();
        let editable = !computed
            && (!self.session.contains_key(&d.key)
                || location.is_some_and(|loc| loc.literal.is_some()));
        let path = self.path.display().to_string();
        json!({
            "editable": editable, "managed": managed,
            "resettable": editable && (managed || self.session.contains_key(&d.key)),
            "computed": computed,
            "source": location.map(|loc| loc.path.clone()).or(block.map(|_| path)),
            "line": location.map(|loc| loc.line).or(block.map(|b| b.0)),
            "key": d.key, "type": d.kind, "default": d.default, "value": self.public_value(d),
            "origin": self.origin(&d.key), "themes": themes,
            "title": d.label(),
            "choices": self.choices(d), "choice_titles": d.choice_titles, "provider": d.provider,
            "min": d.min, "max": d.max, "step": d.step, "unit": d.unit,
            "group": d.group, "package": d.package, "swatches": swatches,
            "page": d.page_id(), "tab": d.tab, "subgroup": d.subgroup, "order": d.order,
        })
    }
}

fn join(prefix: &str, key: &str) -> String {
    if prefix.is_empty() {
        key.to_string()
    } else {
        format!("{prefix}.{key}")
    }
}

fn remove_key(node: &mut Map<String, JV>, key: &str) {
    node.retain(|k, v| {
        if k == key {
            return false;
        }
        if let (Some(rest), JV::Object(child)) =
            (key.strip_prefix(k).and_then(|s| s.strip_prefix('.')), v)
        {
            remove_key(child, rest);
            return !child.is_empty();
        }
        true
    });
}

fn has_dots(m: &Map<String, JV>) -> bool {
    m.iter()
        .any(|(k, v)| k.contains('.') || v.as_object().is_some_and(has_dots))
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
        let total = m.parse::<f64>().ok()? * 60.0 + sec.parse::<f64>().ok()?;
        return total.is_finite().then_some(total);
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
    (any && num.is_empty() && total.is_finite()).then_some(total)
}

pub fn format_duration(secs: f64) -> String {
    if secs < 0.0 || secs.fract() != 0.0 || secs >= u64::MAX as f64 {
        return secs.to_string();
    }
    let s = secs as u64;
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
    if parse_duration(&out) == Some(secs) {
        out
    } else {
        secs.to_string()
    }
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

fn supported_chord(chord: &str) -> bool {
    if chord.is_empty() || chord == "+" || chord.ends_with("++") {
        return true;
    }
    let key = chord.rsplit('+').next().unwrap_or_default();
    (key.len() == 1 && key.as_bytes()[0].is_ascii_graphic())
        || matches!(
            key,
            "space"
                | "enter"
                | "tab"
                | "escape"
                | "delete"
                | "forwarddelete"
                | "up"
                | "down"
                | "left"
                | "right"
                | "home"
                | "end"
                | "pageup"
                | "pagedown"
        )
        || key
            .strip_prefix('f')
            .and_then(|n| n.parse::<u8>().ok())
            .is_some_and(|n| (1..=12).contains(&n))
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
            JV::Bool(false) => Ok(JV::String(String::new())),
            _ => Err(bad("a key chord such as alt+space, or \"\" for none")),
        },
        _ => match &value {
            JV::String(_) => Ok(value),
            JV::Number(n) => Ok(JV::String(n.to_string())),
            JV::Bool(b) => Ok(JV::String(b.to_string())),
            _ => Err(bad("text")),
        },
    }
}

pub fn lua_key(k: &str) -> String {
    if crate::flow::ident(k) {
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
        let toks: Vec<&crate::flow::Tok> = self.toks[a..b].iter().collect();
        crate::flow::scalar(self.src, &toks, true)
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
        e.start..e.end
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
    fn index(
        &self,
        table: &Tbl,
        prefix: &str,
        keys: &mut HashMap<String, (usize, bool)>,
        protected: &mut HashMap<String, usize>,
        line: &mut impl FnMut(usize) -> usize,
    ) -> bool {
        let mut locked = false;
        for entry in &table.entries {
            let at = line(entry.start);
            let Some(name) = &entry.key else {
                if self.src[entry.start..].starts_with('[') {
                    keys.insert(prefix.into(), (at, true));
                    locked = true;
                }
                if let Val::Table(t) = &entry.val {
                    locked |= !literal_table(t);
                }
                locked |= matches!(entry.val, Val::Code);
                continue;
            };
            for (i, _) in name.match_indices('.') {
                protected.insert(join(prefix, &name[..i]), at);
            }
            let key = join(prefix, name);
            let code = matches!(entry.val, Val::Code);
            if keys.insert(key.clone(), (at, code)).is_some() {
                keys.insert(key.clone(), (at, true));
                locked = true;
            }
            let comment = self.comments.partition_point(|c| c.start < entry.start);
            let inside = self
                .comments
                .get(comment)
                .is_some_and(|c| c.start < entry.vend);
            let nested = match &entry.val {
                Val::Table(t) => self.index(t, &key, keys, protected, line),
                _ => false,
            };
            if inside || nested {
                protected.insert(key, at);
            }
            locked |= code || inside || nested;
        }
        locked
    }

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
        let unit = self.unit(t);
        // The entry that holds the key, as `expand` resolves it: the most dotted match, then the last one.
        let found = t
            .entries
            .iter()
            .enumerate()
            .filter_map(|(i, e)| {
                let k = e.key.as_deref()?;
                let n = k.split('.').count();
                (n <= segs.len() && segs[..n].join(".") == k).then_some((n, i))
            })
            .max();
        let Some((n, idx)) = found else {
            let Some(v) = v else {
                return Ok(Change::Same);
            };
            // Follow the block's form: dotted when a sibling already spells this table that way.
            let head = format!("{}.", segs[0]);
            let dotted = t
                .entries
                .iter()
                .any(|e| e.key.as_deref().is_some_and(|k| k.starts_with(&head)));
            let (key, rest) = if dotted {
                (segs.join("."), &segs[segs.len()..])
            } else {
                (segs[0].to_string(), &segs[1..])
            };
            return Ok(Change::Edit(self.insert(
                t,
                &key,
                &nest(rest, v.clone()),
                &unit,
            )));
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
        let whole = n == segs.len();
        match (&e.val, whole, v) {
            (Val::Code, _, _) => computed(),
            (_, true, None) => Ok(remove(t)),
            (Val::Table(sub), false, _) => match self.set(sub, &segs[n..], v, line)? {
                Change::Empty => Ok(remove(t)),
                c => Ok(c),
            },
            (_, _, Some(v)) => {
                let v = nest(&segs[n..], v.clone());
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

fn literal_table(t: &Tbl) -> bool {
    t.entries.iter().all(|entry| match &entry.val {
        Val::Code => false,
        Val::Table(t) => literal_table(t),
        Val::Lit(_) => true,
    })
}

fn remove_entries(block: &str, keys: &HashSet<&str>) -> Result<String, String> {
    fn collect(b: &Block<'_>, t: &Tbl, prefix: &str, keys: &HashSet<&str>, spans: &mut Vec<Span>) {
        for (i, entry) in t.entries.iter().enumerate() {
            let Some(name) = &entry.key else { continue };
            let key = join(prefix, name);
            if keys.contains(key.as_str()) {
                spans.push(b.removal(t, i));
            } else if let Val::Table(sub) = &entry.val {
                collect(b, sub, &key, keys, spans);
            }
        }
    }
    let (b, root) = Block::root(block).ok_or("Fix the settings block in init.lua and reload.")?;
    let mut spans = Vec::new();
    collect(&b, &root, "", keys, &mut spans);
    if spans.len() != keys.len() {
        return Err("Check for duplicate settings in init.lua and reload.".into());
    }
    let mut out = block.to_owned();
    for span in spans.into_iter().rev() {
        out.replace_range(span, "");
    }
    check_block(&out)?;
    Ok(out)
}

fn check_block(out: &str) -> Result<(), String> {
    mlua::Lua::new()
        .load(out)
        .set_name("=settings")
        .into_function()
        .map(|_| ())
        .map_err(|e| {
            format!(
                "Zwei stopped a settings write that would break init.lua ({e}). Edit it by hand."
            )
        })
}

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
    check_block(&out)?;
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
    let mut got = after.iter().filter(|(k, _)| k == key).map(|(_, v)| v);
    let ok = other(&before) == other(&after)
        && match value {
            Some(v) => got.any(|g| g.as_ref().map(norm) == Some(norm(v))),
            None => got.next().is_none(),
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
mod tests {
    use super::*;

    #[test]
    fn generated_types_stamp_tracks_defaults_and_visibility() {
        let mut options = Options::default();
        options.defs.push(OptionDef {
            key: "custom.enabled".into(),
            kind: "bool".into(),
            default: json!(false),
            ..Default::default()
        });
        let original = options.stamp();
        options.defs[0].default = json!(true);
        assert_ne!(original, options.stamp());
        options.defs[0].hidden = true;
        let hidden = options.stamp();
        assert_ne!(original, hidden);
        options.defs[0].default = json!(false);
        assert_eq!(hidden, options.stamp());
    }

    #[test]
    fn duration_round_trips_through_settings_text() {
        for seconds in [0.0, 0.125, 1.5, 65.75, 3599.9, 3600.0, 3661.0, -0.25, 1e20] {
            let text = format_duration(seconds);
            assert_eq!(parse_duration(&text), Some(seconds), "{text}");
        }
        assert_eq!(format_duration(3661.0), "1h1m1s");
        assert_eq!(parse_duration("0:NaN"), None);
        assert_eq!(parse_duration("0:inf"), None);
    }

    fn fixture(block: &str, user: JV) -> (PathBuf, Options) {
        let dir = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
        let path = dir.join("init.lua");
        std::fs::write(
            &path,
            format!("{FENCE_BEGIN}\nzwei.settings {block}\n{FENCE_END}\n"),
        )
        .unwrap();
        let mut o = Options::new(path);
        o.startup();
        o.load_user(user, true);
        for (key, kind, default) in [
            ("appearance.width", "int", json!(700)),
            ("appearance.icons", "bool", json!(true)),
            ("appearance.opacity", "number", json!(0.5)),
            ("launcher.aliases", "map", json!({})),
            ("search.reserve", "map", json!({})),
            ("appearance.theme", "enum", json!("glass")),
            ("launcher.hotkey", "hotkey", json!("cmd+space")),
        ] {
            o.define(OptionDef {
                key: key.into(),
                kind: kind.into(),
                default,
                ..Default::default()
            });
        }
        (dir, o)
    }

    #[test]
    fn backup_replaces_link_and_never_writes_its_target() {
        let (dir, mut o) = fixture("{}", json!({}));
        let victim = dir.join("sample");
        std::fs::write(&victim, "unchanged").unwrap();
        let backup = dir.join("init.lua.bak");
        std::os::unix::fs::symlink(&victim, &backup).unwrap();
        let original = o.source.clone();
        o.set("appearance.icons", json!(false), true).unwrap();
        assert_eq!(read_config(&victim).unwrap(), "unchanged");
        assert_eq!(read_config(&backup).unwrap(), original);
        assert!(!backup.is_symlink());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_linked_backup_and_an_empty_group_are_safe() {
        let (dir, mut o) = fixture("{ appearance = {} }", json!({"appearance":[]}));
        let victim = dir.join("sample");
        std::fs::write(&victim, "keep").unwrap();
        let backup = dir.join("init.lua.bak");
        std::fs::hard_link(&victim, &backup).unwrap();
        let original = o.source.clone();
        o.set("appearance.width", json!(740), true).unwrap();
        assert_eq!(read_config(&victim).unwrap(), "keep");
        assert_eq!(read_config(&backup).unwrap(), original);
        o.reset_managed(&["appearance.width".into()]).unwrap();
        o.set("appearance.icons", json!(false), true).unwrap();
        assert_eq!(read_config(&backup).unwrap(), original);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn editor_checks_source_target_syntax_and_backup_before_saving() {
        let (dir, mut o) = fixture("{}", json!({}));
        let target = o.path.canonicalize().unwrap();
        let link = dir.join("linked");
        std::os::unix::fs::symlink(&target, &link).unwrap();
        o.path = link;
        let path = target.to_str().unwrap();
        let original = o.source.clone();
        let expected = Some(original.as_str());
        let text = "\u{feff}return true";
        assert!(o.save_source(path, Some("stale"), text).is_err());
        assert!(o.save_source("other", expected, text).is_err());
        assert!(o.save_source(path, expected, "oops =").is_err());
        let backup = dir.join("init.lua.bak");
        std::fs::create_dir(&backup).unwrap();
        assert!(o.save_source(path, expected, text).is_err());
        assert_eq!(read_config(&target).unwrap(), original);
        std::fs::remove_dir(&backup).unwrap();
        o.save_source(path, expected, text).unwrap();
        assert_eq!(read_config(&target).unwrap(), text);
        assert!(o.path.is_symlink());
        assert_eq!(read_config(&backup).unwrap(), original);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn nested_code_comments_and_dotted_descendants_are_protected() {
        for aliases in [
            r#"{ home = "Open" .. " Home" }"#,
            r#"{ [name] = "Home" }"#,
            r#"{ home = { make() } }"#,
            "{ home = 'Home', -- keep\n }",
        ] {
            let (dir, mut o) = fixture(&format!("{{ launcher = {{ aliases = {aliases} }}, [\"search.reserve.files.root\"] = 2 }}"),
                json!({"launcher":{"aliases":{"home":"Home"}}, "search.reserve.files.root":2}));
            let old = o.source.clone();
            for key in ["launcher.aliases", "search.reserve"] {
                let meta = o.describe(o.def(key).unwrap());
                assert_eq!(meta["editable"], false);
                assert_eq!(meta["resettable"], false);
                assert!(o.set(key, json!({"new":"value"}), true).is_err());
                assert!(o.unset(key).is_err());
            }
            assert_eq!(o.get("search.reserve"), json!({"files.root":2}));
            assert_eq!(read_config(&o.path).unwrap(), old);
            std::fs::remove_dir_all(dir).unwrap();
        }
    }

    #[test]
    fn linked_settings_change_together_or_stay_untouched() {
        let (dir, mut o) = fixture(
            "{ launcher = { aliases = { home = 'Open' .. ' Home' } } }",
            json!({"launcher":{"aliases":{"home":"Open Home"}}}),
        );
        let old = o.source.clone();
        let bad = json!({"appearance.icons":false,"launcher.aliases":{"home":"New"}});
        assert!(o.set_many(bad.as_object().unwrap()).is_err());
        assert_eq!(o.get("appearance.icons"), true);
        assert_eq!(o.source, old);
        assert_eq!(read_config(&o.path).unwrap(), old);
        assert!(!dir.join("init.lua.bak").exists());
        let good = json!({"appearance.icons":false,"appearance.width":780});
        let other = format!("{old}-- changed elsewhere\n");
        std::fs::write(&o.path, &other).unwrap();
        assert!(o.set_many(good.as_object().unwrap()).is_err());
        assert_eq!(read_config(&o.path).unwrap(), other);
        assert_eq!(o.get("appearance.width"), 700);
        std::fs::write(&o.path, &old).unwrap();
        o.set_many(good.as_object().unwrap()).unwrap();
        assert_eq!(read_config(&dir.join("init.lua.bak")).unwrap(), old);
        assert_eq!(read_config(&o.path).unwrap(), o.source);
        assert!(o.source.contains("'Open' .. ' Home'"));
        assert_eq!(o.get("appearance.width"), 780);
        assert_eq!(o.get("appearance.icons"), false);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn batch_shrinking_a_block_keeps_following_code_editable() {
        let (dir, mut o) = fixture(
            "{ appearance = {\n  icons = false\n }\n}",
            json!({"appearance":{"icons":false}}),
        );
        o.source
            .push_str("zwei.opt.appearance.width = 720 -- keep\n");
        std::fs::write(&o.path, &o.source).unwrap();
        o.set("appearance.width", json!(720), false).unwrap();
        o.locate(
            "appearance.width",
            Some(format!("@{}", o.path.display())),
            o.source.lines().count(),
        );
        let changes = json!({"appearance.icons":true,"appearance.width":810});
        o.set_many(changes.as_object().unwrap()).unwrap();
        assert!(o.source.contains("zwei.opt.appearance.width = 810 -- keep"));
        assert_eq!(o.get("appearance.icons"), true);
        o.set("appearance.width", json!(860), true).unwrap();
        assert!(o.source.contains("zwei.opt.appearance.width = 860 -- keep"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn managed_reset_is_atomic_and_preserves_neighbors() {
        let (dir, mut o) = fixture(
            "{ appearance = { opacity = 1/2, -- keep\n width = 720, icons = false } }",
            json!({"appearance":{"width":720,"icons":false,"opacity":0.5}}),
        );
        o.load_user(json!({"appearance":{"width":777,"icons":false}}), false);
        let old = o.source.clone();
        assert!(o
            .reset_managed(&["appearance.width".into(), "appearance.opacity".into()])
            .is_err());
        assert_eq!(read_config(&o.path).unwrap(), old);
        let keys = ["appearance.width".into(), "appearance.icons".into()];
        std::fs::write(&o.path, old.replace("720", "900")).unwrap();
        assert!(o.reset_managed(&keys).is_err());
        assert_eq!(o.get("appearance.width"), 720);
        std::fs::write(&o.path, &old).unwrap();
        o.reset_managed(&keys).unwrap();
        assert_eq!(o.get("appearance.width"), 777);
        assert!(o.unset("appearance.width").is_err());
        assert_eq!(o.get("appearance.icons"), false);
        assert!(!o.source.contains("720"));
        assert!(o.source.contains("opacity = 1/2, -- keep"));
        assert_eq!(
            o.describe(o.def("appearance.width").unwrap())["resettable"],
            false
        );
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn single_unset_keeps_previous_comment_and_map_keys_stay_literal() {
        let (dir, mut o) = fixture("{ search = { reserve = { ['files.root'] = 2 } }, appearance = { width = 720, -- keep width\n icons = false } }",
            json!({"search":{"reserve":{"files.root":2}},"appearance":{"width":720,"icons":false}}));
        assert_eq!(o.get("search.reserve"), json!({"files.root":2}));
        o.unset("appearance.icons").unwrap();
        assert!(o.source.contains("-- keep width"));
        o.set("search.reserve", json!({"apps":3}), true).unwrap();
        assert!(!o.source.contains("files.root"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn validate_registered_themes_and_hotkeys_only_on_save() {
        let (dir, mut o) = fixture("{}", json!({}));
        assert!(o.set("appearance.theme", json!("mine"), true).is_err());
        o.define_theme("mine", Map::new());
        o.set("appearance.theme", json!("mine"), true).unwrap();
        assert!(o
            .set("launcher.hotkey", json!("ctrl+badkey"), true)
            .is_err());
        for value in [json!(false), json!("cmd++"), json!("ctrl+f12")] {
            o.set("launcher.hotkey", value, true).unwrap();
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}
