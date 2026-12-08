use super::{register_source, remove_source};
use crate::conv::{str_field, to_json};
use crate::state::{Client, State};
use mlua::{Function, Lua, RegistryKey, Table, Value as LV};
use serde_json::{json, Value as JV};

#[derive(Default)]
pub struct View {
    pub id: u64,
    pub title: String,
    pub placeholder: String,
    pub limit: Option<usize>,
    pub sources: Vec<u64>,
    pub pick: Option<RegistryKey>,
    pub close: Option<RegistryKey>,
    pub ephemeral: Option<u64>,
    pub data: JV,
    pub text: String,
    pub saved: String,
}

fn touch(st: &State) {
    st.action_snapshot.take();
    st.view_gen.set(st.view_gen.get() + 1);
    st.view_dirty.set(true);
}

pub fn push_view(lua: &Lua, st: &State, spec: Table) -> mlua::Result<u64> {
    let id = st.next_id();
    let mut view = View {
        id,
        title: str_field(&spec, "title"),
        placeholder: str_field(&spec, "placeholder"),
        text: str_field(&spec, "text"),
        limit: spec.raw_get::<Option<usize>>("limit").ok().flatten(),
        saved: st.query_text.borrow().clone(),
        data: spec
            .raw_get::<LV>("data")
            .map(|v| to_json(&v))
            .unwrap_or(JV::Null),
        ..Default::default()
    };
    let mut names: Vec<String> = match spec.raw_get::<LV>("sources")? {
        LV::Table(t) => t.sequence_values::<String>().flatten().collect(),
        _ => Vec::new(),
    };
    if let LV::String(s) = spec.raw_get::<LV>("source")? {
        names.push(s.to_string_lossy());
    }
    view.sources = st
        .sources
        .borrow()
        .iter()
        .filter(|s| names.contains(&s.name))
        .map(|s| s.uid)
        .collect();
    let items: LV = spec.raw_get("items")?;
    let query: LV = spec.raw_get("query")?;
    if matches!(items, LV::Table(_) | LV::Function(_)) || matches!(query, LV::Function(_)) {
        let s = lua.create_table()?;
        s.raw_set("name", format!("view:{id}"))?;
        s.raw_set("title", view.title.as_str())?;
        s.raw_set("items", items)?;
        s.raw_set("query", query)?;
        s.raw_set("root", false)?;
        s.raw_set("frecency", false)?;
        for k in [
            "actions",
            "run",
            "preview",
            "icon",
            "action",
            "debounce",
            "drill",
            "drill_title",
        ] {
            s.raw_set(k, spec.raw_get::<LV>(k)?)?;
        }
        let uid = register_source(lua, st, s)?;
        view.sources.push(uid);
        view.ephemeral = Some(uid);
    }
    if let LV::Function(f) = spec.raw_get::<LV>("pick")? {
        view.pick = Some(lua.create_registry_value(f)?);
    }
    if let LV::Function(f) = spec.raw_get::<LV>("close")? {
        view.close = Some(lua.create_registry_value(f)?);
    }
    st.views.borrow_mut().push(view);
    touch(st);
    Ok(id)
}

/// Pop the top view. Returns the text the parent view had when it was covered.
pub fn pop_view(lua: &Lua, st: &State) -> Option<String> {
    let pos = st.views.borrow().len().checked_sub(1)?;
    Some(remove_at(lua, st, pos))
}

impl View {
    pub fn remove(lua: &Lua, st: &State, id: u64) -> bool {
        let pos = st.views.borrow().iter().position(|v| v.id == id);
        let Some(pos) = pos else { return false };
        remove_at(lua, st, pos);
        true
    }
}

fn remove_at(lua: &Lua, st: &State, pos: usize) -> String {
    let view = {
        let mut views = st.views.borrow_mut();
        let view = views.remove(pos);
        if let Some(above) = views.get_mut(pos) {
            // The covering view now restores the removed view's parent.
            above.saved.clone_from(&view.saved);
        } else {
            if let Some(parent) = views.last_mut() {
                parent.text.clone_from(&view.saved);
            }
            st.query_text.borrow_mut().clone_from(&view.saved);
        }
        view
    };
    touch(st);
    if let Some(uid) = view.ephemeral {
        remove_source(lua, st, uid);
    }
    if let Some(k) = view.pick {
        let _ = lua.remove_registry_value(k);
    }
    if let Some(k) = view.close {
        if let Ok(f) = lua.registry_value::<Function>(&k) {
            if let Err(e) = f.call::<()>(()) {
                st.report("view", &e.to_string());
            }
        }
        let _ = lua.remove_registry_value(k);
    }
    view.saved
}

pub fn reset_views(lua: &Lua, st: &State) {
    st.action_snapshot.take();
    for _ in 0..64 {
        if pop_view(lua, st).is_none() {
            break;
        }
    }
    st.results.borrow_mut()[Client::Ui as usize].refs.clear();
}

pub fn view_info(st: &State) -> JV {
    let views = st.views.borrow();
    match views.last() {
        Some(v) => json!({
            "gen": st.view_gen.get(), "depth": views.len(), "title": v.title, "placeholder": v.placeholder,
            "text": v.text, "data": v.data,
        }),
        None => {
            json!({
                "gen": st.view_gen.get(), "depth": 0, "title": "", "placeholder": "",
                "text": &*st.query_text.borrow(), "data": null,
            })
        }
    }
}
