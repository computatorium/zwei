//! Sources, the item index, views and the query pipeline.
mod act;
mod query;
pub mod rank;
mod view;

pub(crate) use act::ActionSnapshot;
pub use act::{activate, activate_action, close_actions, detail, open_actions};
pub use query::{alias_conflicts, query};
pub use view::{pop_view, push_view, reset_views, view_info, View};

use crate::conv::{bool_field, num_field, str_field};
use crate::state::{Client, State, Timer};
use mlua::{Function, Lua, RegistryKey, Table, Value as LV};
use nucleo_matcher::Utf32String;
use std::collections::BTreeMap;
use std::time::Instant;

#[derive(Default)]
pub struct Item {
    pub title: Utf32String,
    pub display: Option<Box<str>>,
    pub extra: Option<Utf32String>,
    pub id: Box<str>,
    pub key: Option<Box<str>>,
    pub aliases: Box<[Box<str>]>,
    pub boost: f32,
    pub disabled: bool,
}

pub(crate) fn alias_key(text: &str) -> String {
    let mut key = String::with_capacity(text.len());
    for word in text.split_whitespace() {
        if !key.is_empty() {
            key.push(' ');
        }
        for c in word.chars() {
            key.extend(c.to_lowercase());
        }
    }
    key
}

type AliasIndex = BTreeMap<Box<str>, Vec<usize>>;

fn alias_index(items: &[Item]) -> AliasIndex {
    let mut aliases = AliasIndex::new();
    for (index, item) in items.iter().enumerate().filter(|(_, item)| !item.disabled) {
        for alias in &item.aliases {
            aliases.entry(alias.clone()).or_default().push(index);
        }
    }
    aliases
}

#[derive(Default)]
pub struct Dynamic {
    aliases: AliasIndex,
    request: u64,
    pub revision: u64,
    pub text: String,
    pub items: Vec<Item>,
    pub table: Option<RegistryKey>,
}

#[derive(Default)]
pub(crate) struct QueryActivity {
    pub active: usize,
    pub pending: bool,
}

pub(crate) fn query_activity(st: &State, client: Client) -> QueryActivity {
    let mut activity = QueryActivity::default();
    for s in st.sources.borrow().iter() {
        let query = &s.dynamic[client as usize];
        if query.request != 0 {
            activity.active += 1;
            activity.pending |= query.revision == 0;
        }
    }
    activity
}

pub struct Source {
    aliases: AliasIndex,
    owner: String,
    pub uid: u64,
    pub name: String,
    pub title: String,
    pub icon: String,
    pub prefix: String,
    pub root: bool,
    pub frecency: bool,
    pub fallback: bool,
    pub weight: f32,
    pub ttl: f64,
    pub min_query: usize,
    pub debounce: f64,
    pub has_items: bool,
    pub has_query: bool,
    pub spec: RegistryKey,
    pub table: Option<RegistryKey>,
    pub items: Vec<Item>,
    pub loaded: Option<Instant>,
    pub dirty: bool,
    pub loading: bool,
    pub dynamic: [Dynamic; 2],
}

struct Owner<'a>(&'a State, String);

impl Drop for Owner<'_> {
    fn drop(&mut self) {
        self.0.owner.replace(std::mem::take(&mut self.1));
    }
}

fn source_owner(st: &State, uid: u64) -> Option<Owner<'_>> {
    let sources = st.sources.borrow();
    let source = sources.iter().find(|s| s.uid == uid)?;
    if source.owner == *st.owner.borrow() {
        return None;
    }
    Some(Owner(st, st.owner.replace(source.owner.clone())))
}

#[derive(Clone)]
pub struct ResultRef {
    pub source: u64,
    pub idx: usize,
    pub dynamic: Option<u64>,
    pub id: Box<str>,
    pub key: Option<Box<str>>,
    pub rooted: bool,
    pub input: Option<Box<str>>,
}

fn extract(source: &str, v: &LV) -> Item {
    let (title, t) = match v {
        LV::String(s) => (s.to_string_lossy(), None),
        LV::Table(t) => {
            let mut title = str_field(t, "title");
            if title.is_empty() {
                if let Ok(LV::String(s)) = t.raw_get::<LV>(1) {
                    title = s.to_string_lossy();
                }
            }
            (title, Some(t))
        }
        _ => return Item::default(),
    };
    let mut item = Item {
        title: Utf32String::from(title.as_str()),
        ..Default::default()
    };
    let mut key = String::new();
    if let Some(t) = t {
        item.extra = match t.raw_get::<LV>("keywords") {
            Ok(LV::String(s)) => Some(s.to_string_lossy()),
            Ok(LV::Table(k)) => {
                let words: Vec<String> = k.sequence_values::<String>().flatten().collect();
                (!words.is_empty()).then(|| words.join(" "))
            }
            _ => None,
        }
        .map(Utf32String::from);
        item.boost = num_field(t, "score").unwrap_or(0.0) as f32;
        item.aliases = match t.raw_get::<LV>("alias") {
            Ok(LV::String(s)) => vec![s.to_string_lossy()],
            Ok(LV::Table(a)) => a.sequence_values::<String>().flatten().collect(),
            _ => Vec::new(),
        }
        .into_iter()
        .filter_map(|alias| {
            let alias = alias.trim();
            (!alias.is_empty()).then(|| alias_key(alias).into_boxed_str())
        })
        .collect();
        if item.aliases.len() > 1 {
            let mut aliases = Vec::from(item.aliases);
            aliases.sort_unstable();
            aliases.dedup();
            item.aliases = aliases.into_boxed_slice();
        }
        item.disabled = !matches!(
            t.raw_get::<LV>("disabled"),
            Ok(LV::Nil | LV::Boolean(false))
        );
        key = str_field(t, "id");
        if key.is_empty() {
            for k in ["file", "url"] {
                let v = str_field(t, k);
                if !v.is_empty() {
                    item.key = Some(v.into());
                    break;
                }
            }
        } else {
            item.key = Some(key.clone().into());
        }
    }
    item.id = format!(
        "{source}\u{1f}{}",
        if key.is_empty() { &title } else { &key }
    )
    .into();
    if !title.is_ascii() {
        item.display = Some(title.into());
    }
    item
}

fn extract_all(source: &str, t: &Table) -> Vec<Item> {
    (1..=t.raw_len())
        .map(|i| extract(source, &t.raw_get(i).unwrap_or(LV::Nil)))
        .collect()
}

pub fn register_source(lua: &Lua, st: &State, spec: Table) -> mlua::Result<u64> {
    let name = str_field(&spec, "name");
    if name.is_empty() {
        return Err(mlua::Error::runtime("a source needs a name"));
    }
    let title = Some(str_field(&spec, "title"))
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| name.clone());
    let src = Source {
        aliases: AliasIndex::new(),
        owner: st.owner.borrow().clone(),
        uid: st.next_id(),
        title,
        icon: str_field(&spec, "icon"),
        prefix: str_field(&spec, "prefix"),
        root: bool_field(&spec, "root").unwrap_or(true),
        frecency: bool_field(&spec, "frecency").unwrap_or(true),
        fallback: bool_field(&spec, "fallback").unwrap_or(false),
        weight: num_field(&spec, "weight")
            .and_then(rank::weight)
            .unwrap_or(1.0),
        ttl: num_field(&spec, "ttl").unwrap_or(0.0),
        min_query: num_field(&spec, "min_query").unwrap_or(0.0) as usize,
        debounce: num_field(&spec, "debounce").unwrap_or(0.0),
        has_items: matches!(spec.raw_get::<LV>("items")?, LV::Function(_) | LV::Table(_)),
        has_query: matches!(spec.raw_get::<LV>("query")?, LV::Function(_)),
        spec: lua.create_registry_value(spec)?,
        table: None,
        items: Vec::new(),
        loaded: None,
        dirty: true,
        loading: false,
        dynamic: Default::default(),
        name,
    };
    let uid = src.uid;
    let mut sources = st.sources.borrow_mut();
    if let Some(pos) = sources.iter().position(|s| s.name == src.name) {
        let old = std::mem::replace(&mut sources[pos], src);
        drop(sources);
        cancel_dynamic(st, old.uid, None);
    } else {
        sources.push(src);
    }
    st.ui_dirty.set(true);
    Ok(uid)
}

pub fn remove_source(lua: &Lua, st: &State, uid: u64) {
    st.sources.borrow_mut().retain(|s| s.uid != uid);
    st.empty_rank.take();
    st.ui_dirty.set(true);
    cancel_dynamic(st, uid, None);
    lua.expire_registry_values();
}

pub fn mark_dirty(st: &State, name: Option<&str>) {
    invalidate(st, name, true);
}

pub fn option_changed(st: &State, key: &str) {
    invalidate(st, None, false);
    st.host_call("config.changed", &serde_json::json!({ "key": key }));
}

fn invalidate(st: &State, name: Option<&str>, refresh_items: bool) {
    let changed: Vec<u64> = st
        .sources
        .borrow_mut()
        .iter_mut()
        .filter(|s| name.is_none_or(|n| n == s.name))
        .filter_map(|s| {
            s.dirty |= refresh_items;
            if s.dynamic.iter().all(|d| d.request == 0) {
                return None;
            }
            s.dynamic = Default::default();
            Some(s.uid)
        })
        .collect();
    for uid in changed {
        cancel_dynamic(st, uid, None);
    }
    st.ui_dirty.set(true);
}

fn store(lua: &Lua, st: &State, uid: u64, table: Table) {
    let Some(name) = st
        .sources
        .borrow()
        .iter()
        .find(|s| s.uid == uid)
        .map(|s| s.name.clone())
    else {
        return;
    };
    let items = extract_all(&name, &table);
    let key = lua.create_registry_value(table).ok();
    let mut sources = st.sources.borrow_mut();
    if let Some(s) = sources.iter_mut().find(|s| s.uid == uid) {
        s.table = key;
        s.aliases = alias_index(&items);
        s.items = items;
        s.loaded = Some(Instant::now());
        s.loading = false;
        st.ui_dirty.set(true);
    }
}

/// Load a source's static items. A first load runs inline; a stale reload is
/// served from the old items and refreshed off the keystroke.
pub fn ensure_loaded(lua: &Lua, st: &State, uid: u64, inline: bool) {
    let spec = {
        let mut sources = st.sources.borrow_mut();
        let Some(s) = sources.iter_mut().find(|s| s.uid == uid) else {
            return;
        };
        let expired = s.ttl > 0.0 && s.loaded.is_some_and(|t| t.elapsed().as_secs_f64() > s.ttl);
        if !s.has_items || s.loading || !(s.dirty || s.loaded.is_none() || expired) {
            return;
        }
        if s.loaded.is_some() && !inline {
            s.loading = true;
            let (sp, epoch) = (st.spawner.clone(), st.epoch.get());
            sp.post(Box::new(move |core| {
                if core.st.epoch.get() == epoch {
                    if let Some(s) = core
                        .st
                        .sources
                        .borrow_mut()
                        .iter_mut()
                        .find(|s| s.uid == uid)
                    {
                        s.loading = false;
                    }
                    ensure_loaded(&core.lua(), &core.st, uid, true);
                }
            }));
            return;
        }
        s.dirty = false;
        s.loading = true;
        match lua.registry_value::<Table>(&s.spec) {
            Ok(t) => t,
            Err(_) => return,
        }
    };
    match spec.raw_get::<LV>("items") {
        Ok(LV::Table(t)) => store(lua, st, uid, t),
        Ok(LV::Function(f)) => {
            let _owner = source_owner(st, uid);
            let stc = st.rc();
            let set = lua.create_function(move |lua, t: Table| {
                store(lua, &stc, uid, t);
                Ok(())
            });
            let tramp = st.tramp.borrow().as_ref().map(|t| t.items.clone());
            let res = set.and_then(|set| match tramp {
                Some(t) => t.call::<()>((f, set)),
                None => Ok(()),
            });
            if let Err(e) = res {
                st.report("source", &e.to_string());
            }
            if let Some(s) = st.sources.borrow_mut().iter_mut().find(|s| s.uid == uid) {
                if s.loaded.is_none() {
                    s.loaded = Some(Instant::now());
                }
            }
        }
        _ => {}
    }
}

fn set_dynamic(
    lua: &Lua,
    st: &State,
    uid: u64,
    client: Client,
    request: u64,
    table: Option<Table>,
) -> bool {
    let slot = client as usize;
    let Some(name) = st
        .sources
        .borrow()
        .iter()
        .find(|s| s.uid == uid && s.dynamic[slot].request == request)
        .map(|s| s.name.clone())
    else {
        return false;
    };
    let items = table
        .as_ref()
        .map(|t| extract_all(&name, t))
        .unwrap_or_default();
    let key = table.and_then(|t| lua.create_registry_value(t).ok());
    let mut sources = st.sources.borrow_mut();
    let Some(s) = sources.iter_mut().find(|s| s.uid == uid) else {
        return false;
    };
    let dynamic = &mut s.dynamic[slot];
    dynamic.aliases = alias_index(&items);
    dynamic.items = items;
    dynamic.table = key;
    dynamic.revision = st.next_id();
    true
}

pub fn call_dynamic(lua: &Lua, st: &State, uid: u64, client: Client, request: u64) {
    let slot = client as usize;
    let found = {
        let sources = st.sources.borrow();
        sources
            .iter()
            .find(|s| s.uid == uid && s.dynamic[slot].request == request)
            .and_then(|s| {
                Some((
                    lua.registry_value::<Table>(&s.spec).ok()?,
                    s.name.clone(),
                    s.dynamic[slot].text.clone(),
                ))
            })
    };
    let Some((spec, name, text)) = found else {
        return;
    };
    let Ok(LV::Function(f)) = spec.raw_get::<LV>("query") else {
        return;
    };
    let _owner = source_owner(st, uid);
    let res: mlua::Result<()> = (|| {
        let ctx = lua.create_table()?;
        ctx.raw_set("query", text.as_str())?;
        ctx.raw_set("source", name)?;
        ctx.raw_set("_client", slot)?;
        ctx.raw_set("_source_uid", uid)?;
        let stc = st.rc();
        ctx.raw_set(
            "set",
            lua.create_function(move |lua, items: Option<Table>| {
                if set_dynamic(lua, &stc, uid, client, request, items) && client == Client::Ui {
                    stc.ui_dirty.set(true);
                }
                Ok(())
            })?,
        )?;
        let tramp = st.tramp.borrow().as_ref().map(|t| t.query.clone());
        match tramp {
            Some(t) => t.call::<()>((f, text, ctx)),
            None => Ok(()),
        }
    })();
    if let Err(e) = res {
        st.report("source", &e.to_string());
    }
}

pub fn run_dynamic(lua: &Lua, st: &State, uid: u64, client: Client, text: &str) {
    let request = st.next_id();
    let (debounce, replacing) = {
        let mut sources = st.sources.borrow_mut();
        let Some(s) = sources.iter_mut().find(|s| s.uid == uid) else {
            return;
        };
        let dynamic = &mut s.dynamic[client as usize];
        if dynamic.request != 0 && dynamic.text == text {
            return;
        }
        let replacing = dynamic.request != 0;
        *dynamic = Dynamic {
            request,
            text: text.to_owned(),
            ..Default::default()
        };
        (s.debounce, replacing)
    };
    if replacing {
        cancel_dynamic(st, uid, Some(client));
    }
    if debounce > 0.0 {
        st.after(
            Timer::Debounce {
                source: uid,
                client,
                request,
            },
            debounce,
        );
    } else {
        call_dynamic(lua, st, uid, client, request);
    }
}

fn cancel_dynamic(st: &State, uid: u64, client: Option<Client>) {
    let cancel = st.tramp.borrow().as_ref().map(|t| t.cancel_query.clone());
    if let Some(cancel) = cancel {
        if let Err(e) = cancel.call::<()>((uid, client.map(|c| c as usize))) {
            st.report("source", &e.to_string());
        }
    }
}

pub fn prewarm(lua: &Lua, st: &State) {
    let uids: Vec<u64> = st
        .sources
        .borrow()
        .iter()
        .filter(|s| s.root && s.prefix.is_empty() && s.has_items)
        .map(|s| s.uid)
        .collect();
    for uid in uids {
        ensure_loaded(lua, st, uid, true);
    }
}

pub fn source_spec(lua: &Lua, st: &State, uid: u64) -> Option<Table> {
    let sources = st.sources.borrow();
    lua.registry_value::<Table>(&sources.iter().find(|s| s.uid == uid)?.spec)
        .ok()
}

pub fn lua_item(lua: &Lua, st: &State, client: Client, r: &ResultRef) -> Option<LV> {
    let (table, name) = {
        let sources = st.sources.borrow();
        let s = sources.iter().find(|s| s.uid == r.source)?;
        let key = if let Some(revision) = r.dynamic {
            let dynamic = &s.dynamic[client as usize];
            if dynamic.revision != revision {
                return None;
            }
            dynamic.table.as_ref()?
        } else {
            s.table.as_ref()?
        };
        (lua.registry_value::<Table>(key).ok()?, s.name.clone())
    };
    let at = table.raw_get::<LV>(r.idx + 1).ok().filter(|v| !v.is_nil());
    let matches = |v: &LV| {
        let item = extract(&name, v);
        item.id == r.id && item.key == r.key
    };
    if at.as_ref().is_some_and(matches) {
        return at;
    }
    (1..=table.raw_len())
        .filter_map(|i| table.raw_get::<LV>(i).ok())
        .find(matches)
}

pub fn function(v: mlua::Result<LV>) -> Option<Function> {
    match v {
        Ok(LV::Function(f)) => Some(f),
        _ => None,
    }
}
