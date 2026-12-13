use super::{function, lua_item, source_spec, ResultRef};
use crate::conv::{bool_field, from_json, str_field, to_json};
use crate::keys::normalize;
use crate::state::{Client, State};
use mlua::{Function, Lua, Table, Value as LV};
use serde_json::{json, Map, Value as JV};

fn resolve(st: &State, client: Client, index: usize, gen: u64) -> Result<ResultRef, String> {
    let results = st.results.borrow();
    let set = &results[client as usize];
    if (client == Client::Ui && set.view != st.view_gen.get()) || (gen != 0 && gen != set.gen) {
        return Err("results changed".into());
    }
    set.refs
        .get(index)
        .cloned()
        .ok_or_else(|| "no such result".to_string())
}

fn children(st: &State, v: Option<&Table>, key: &str) -> Vec<LV> {
    match v.map(|t| t.raw_get::<LV>(key)) {
        Some(Ok(LV::Table(a))) => a.sequence_values::<LV>().flatten().collect(),
        Some(Ok(LV::Function(f))) => match f.call::<LV>(()) {
            Ok(LV::Table(a)) => {
                if let Some(t) = v {
                    let _ = t.raw_set(key, a.clone());
                }
                a.sequence_values::<LV>().flatten().collect()
            }
            Err(e) => {
                st.report(key, &e.to_string());
                Vec::new()
            }
            _ => Vec::new(),
        },
        _ => Vec::new(),
    }
}

fn payload(item: &LV) -> Map<String, JV> {
    let LV::Table(t) = item else {
        return Map::new();
    };
    let mut drag = match t.raw_get::<LV>("drag").map(|d| to_json(&d)) {
        Ok(JV::Object(drag)) => drag,
        _ => Map::new(),
    };
    for k in ["file", "url", "text", "image"] {
        let v = str_field(t, k);
        if !v.is_empty() && !drag.contains_key(k) {
            drag.insert(k.into(), JV::String(v));
        }
    }
    drag
}

fn universal(lua: &Lua, payload: &Map<String, JV>) -> Option<LV> {
    if payload.is_empty() {
        return None;
    }
    let zwei: Table = lua.globals().get("zwei").ok()?;
    let drag: Table = zwei.get("drag").ok()?;
    let action: Function = drag.get("_result_action").ok()?;
    let data = from_json(lua, &JV::Object(payload.clone())).ok()?;
    let item: LV = action.call(data).ok()?;
    (!item.is_nil()).then_some(item)
}

fn drill_target<'a>(
    item: Option<&'a Table>,
    source: Option<&'a Table>,
) -> Option<(Function, &'a Table)> {
    [item, source]
        .into_iter()
        .flatten()
        .find_map(|t| function(t.raw_get::<LV>("drill")).map(|run| (run, t)))
}

fn drill(lua: &Lua, item: Option<&Table>, source: Option<&Table>) -> Option<LV> {
    let (run, owner) = drill_target(item, source)?;
    let action = lua.create_table().ok()?;
    let title = str_field(owner, "drill_title");
    action
        .raw_set(
            "title",
            if title.is_empty() {
                "Options…"
            } else {
                &title
            },
        )
        .ok()?;
    action.raw_set("icon", "symbol:chevron.right").ok()?;
    action.raw_set("key", "right").ok()?;
    action.raw_set("keep_open", true).ok()?;
    action.raw_set("run", run).ok()?;
    Some(LV::Table(action))
}

fn actions(
    lua: &Lua,
    st: &State,
    item: &LV,
    spec: Option<&Table>,
    payload: &Map<String, JV>,
) -> (Vec<LV>, Option<usize>) {
    let t = if let LV::Table(t) = item {
        Some(t)
    } else {
        None
    };
    let mut out = children(st, t, "actions");
    out.extend(children(st, spec, "actions"));
    let drill_index = drill(lua, t, spec).map(|action| {
        let index = out.len();
        out.push(action);
        index
    });
    if let Some(action) = universal(lua, payload) {
        if !out.is_empty() {
            out.push(LV::Boolean(false));
        }
        out.push(action);
    }
    (out, drill_index)
}

fn primary(
    lua: &Lua,
    st: &State,
    client: Client,
    item: &LV,
    spec: Option<&Table>,
) -> Option<Function> {
    if let LV::Table(t) = item {
        if let Some(f) = function(t.raw_get::<LV>("run")) {
            return Some(f);
        }
    }
    if let Some(f) = spec.and_then(|s| function(s.raw_get::<LV>("run"))) {
        return Some(f);
    }
    if client != Client::Ui {
        return None;
    }
    let views = st.views.borrow();
    lua.registry_value::<Function>(views.last()?.pick.as_ref()?)
        .ok()
}

fn name(t: &Table) -> String {
    for k in ["name", "title"] {
        let s = str_field(t, k);
        if !s.is_empty() {
            return s;
        }
    }
    match t.raw_get::<LV>(1) {
        Ok(LV::String(s)) => s.to_string_lossy(),
        _ => String::new(),
    }
}

struct MenuAction {
    info: JV,
    run: Option<Function>,
    keep_open: bool,
    children: Vec<Self>,
}

impl MenuAction {
    fn label(info: JV) -> Self {
        Self {
            info,
            run: None,
            keep_open: false,
            children: Vec::new(),
        }
    }

    fn describe(&self) -> JV {
        let mut info = self.info.clone();
        if !self.children.is_empty() {
            info["children"] = JV::Array(self.children.iter().map(Self::describe).collect());
        }
        info
    }
}

fn menu_actions(
    st: &State,
    list: &[LV],
    depth: usize,
    drill_index: Option<usize>,
) -> Vec<MenuAction> {
    if depth >= 32 {
        return Vec::new();
    }
    list.iter().enumerate()
        .map(|(index, a)| match a {
            LV::Table(t) => {
                let header = str_field(t, "header");
                if !header.is_empty() {
                    return MenuAction::label(json!({ "header": header }));
                }
                let mut info = json!({ "name": name(t), "key": normalize(&str_field(t, "key")), "icon": str_field(t, "icon") });
                if bool_field(t, "checked") == Some(true) {
                    info["checked"] = json!(true);
                }
                if drill_index == Some(index) {
                    info["drill"] = json!(true);
                }
                if let Some(why) = reason(a) {
                    info["disabled"] = json!(why);
                }
                MenuAction {
                    info,
                    run: function(t.raw_get::<LV>("run")),
                    keep_open: bool_field(t, "keep_open") == Some(true),
                    children: menu_actions(st, &children(st, Some(t), "items"), depth + 1, None),
                }
            }
            _ => MenuAction::label(json!({ "separator": true })),
        })
        .collect()
}

fn menu(
    lua: &Lua,
    st: &State,
    client: Client,
    item: &LV,
    spec: Option<&Table>,
    payload: &Map<String, JV>,
) -> Vec<MenuAction> {
    let t = if let LV::Table(t) = item {
        Some(t)
    } else {
        None
    };
    let label = |t: Option<&Table>| t.map(|t| str_field(t, "action")).filter(|s| !s.is_empty());
    let mut list = Vec::new();
    if reason(item).is_some() {
        if let Some(run) = t.and_then(|t| function(t.raw_get::<LV>("fix"))) {
            let mut act = MenuAction::label(
                json!({ "name": label(t).unwrap_or_else(|| "Fix".into()), "key": "enter" }),
            );
            act.run = Some(run);
            act.keep_open = true;
            list.push(act);
        }
        return list;
    }
    if let Some(run) = primary(lua, st, client, item, spec) {
        let name = label(t)
            .or_else(|| label(spec))
            .unwrap_or_else(|| "Open".into());
        let mut act = MenuAction::label(json!({ "name": name, "key": "enter" }));
        act.run = Some(run);
        act.keep_open = t.is_some_and(|t| bool_field(t, "keep_open") == Some(true));
        list.push(act);
    }
    let (actions, drill_index) = actions(lua, st, item, spec, payload);
    list.extend(menu_actions(st, &actions, 0, drill_index));
    list
}

pub(crate) struct ActionSnapshot {
    id: u64,
    view: u64,
    item: LV,
    result: ResultRef,
    query: String,
    actions: Vec<MenuAction>,
}

pub fn open_actions(
    lua: &Lua,
    st: &State,
    client: Client,
    index: usize,
    gen: u64,
) -> Result<JV, String> {
    if client != Client::Ui {
        return Err("actions are available in the launcher".into());
    }
    let mut result = resolve(st, client, index, gen)?;
    let _owner = super::source_owner(st, result.source);
    let item = lua_item(lua, st, client, &result).ok_or("that item is gone")?;
    let spec = source_spec(lua, st, result.source);
    let actions = menu(lua, st, client, &item, spec.as_ref(), &payload(&item));
    if actions.is_empty() {
        st.action_snapshot.take();
        return Ok(json!({ "actions": [] }));
    }
    if reason(&item).is_some() {
        result.rooted = false;
    }
    let id = st.next_id();
    let out = json!({ "id": id, "actions": actions.iter().map(MenuAction::describe).collect::<Vec<_>>() });
    st.action_snapshot.replace(Some(ActionSnapshot {
        id,
        view: st.view_gen.get(),
        item,
        result,
        query: st.query_text.borrow().clone(),
        actions,
    }));
    Ok(out)
}

pub fn close_actions(st: &State, client: Client, id: u64) {
    let mut snapshot = st.action_snapshot.borrow_mut();
    if client == Client::Ui && snapshot.as_ref().is_some_and(|menu| menu.id == id) {
        *snapshot = None;
    }
}

pub fn activate_action(st: &State, client: Client, id: u64, path: &[usize]) -> Result<JV, String> {
    let (item, result, query, run, keep_open, source) = {
        let snapshot = st.action_snapshot.borrow();
        let menu = snapshot
            .as_ref()
            .filter(|menu| client == Client::Ui && menu.id == id && menu.view == st.view_gen.get())
            .ok_or("actions changed")?;
        let mut list = &menu.actions;
        let mut selected = None;
        for &i in path {
            let action = list.get(i).ok_or("no such action")?;
            if let Some(why) = action.info["disabled"].as_str() {
                return Ok(json!({ "hide": false, "toast": why }));
            }
            selected = Some(action);
            list = &action.children;
        }
        let action = selected.ok_or("no such action")?;
        let run = action.run.clone().ok_or("no such action")?;
        (
            menu.item.clone(),
            (action.info["drill"] != true).then(|| menu.result.clone()),
            menu.query.clone(),
            run,
            action.keep_open,
            menu.result.source,
        )
    };
    let _owner = super::source_owner(st, source);
    execute(st, client, result.as_ref(), &item, run, keep_open, &query)
}

fn reason(item: &LV) -> Option<String> {
    let LV::Table(t) = item else { return None };
    disabled(t)
}

fn disabled(t: &Table) -> Option<String> {
    match t.raw_get::<LV>("disabled") {
        Ok(LV::String(s)) => Some(s.to_string_lossy()),
        Ok(LV::Boolean(true)) => Some("Not available on this Mac".into()),
        _ => None,
    }
}

pub fn detail(lua: &Lua, st: &State, client: Client, index: usize, gen: u64) -> JV {
    let empty = json!({ "actions": [] });
    let Ok(r) = resolve(st, client, index, gen) else {
        return empty;
    };
    let _owner = super::source_owner(st, r.source);
    let Some(item) = lua_item(lua, st, client, &r) else {
        return empty;
    };
    let spec = source_spec(lua, st, r.source);
    let t = if let LV::Table(t) = &item {
        Some(t)
    } else {
        None
    };
    let drag = payload(&item);
    let list = menu(lua, st, client, &item, spec.as_ref(), &drag)
        .iter()
        .map(MenuAction::describe)
        .collect::<Vec<_>>();
    if reason(&item).is_some() {
        return json!({ "actions": list });
    }
    let preview = t
        .and_then(|t| t.raw_get::<LV>("preview").ok())
        .filter(|v| !v.is_nil())
        .or_else(|| spec.as_ref().and_then(|s| s.raw_get::<LV>("preview").ok()));
    let preview = match preview {
        Some(LV::Function(f)) => match f.call::<LV>(item.clone()) {
            Ok(v) => to_json(&v),
            Err(e) => JV::String(e.to_string()),
        },
        Some(v) => to_json(&v),
        None => JV::Null,
    };
    json!({ "actions": list, "preview": preview, "drag": drag })
}

fn find_key(st: &State, list: &[LV], key: &str, depth: usize) -> Option<Table> {
    if depth >= 32 {
        return None;
    }
    for a in list {
        let LV::Table(t) = a else { continue };
        if normalize(&str_field(t, "key")) == key && function(t.raw_get::<LV>("run")).is_some() {
            return Some(t.clone());
        }
        if disabled(t).is_none() {
            if let Some(hit) = find_key(st, &children(st, Some(t), "items"), key, depth + 1) {
                return Some(hit);
            }
        }
    }
    None
}

pub fn activate(
    lua: &Lua,
    st: &State,
    client: Client,
    index: usize,
    gen: u64,
    path: &[usize],
    key: &str,
) -> Result<JV, String> {
    let r = resolve(st, client, index, gen)?;
    let _owner = super::source_owner(st, r.source);
    let item = lua_item(lua, st, client, &r).ok_or("that item is gone")?;
    let key = normalize(key);
    if let Some(why) = reason(&item) {
        if key == "drill" {
            return Ok(json!({ "hide": false, "toast": why }));
        }
        let fix = if let LV::Table(t) = &item {
            function(t.raw_get::<LV>("fix"))
        } else {
            None
        };
        return match fix {
            Some(f) => match run_action(st, &item, f, None) {
                Ok(_) => Ok(json!({ "hide": false })),
                Err(e) => failed(client, e),
            },
            None => Ok(json!({ "hide": false, "toast": why })),
        };
    }
    let spec = source_spec(lua, st, r.source);
    let query = st.query_text.borrow().clone();
    if key == "drill" {
        let t = if let LV::Table(t) = &item {
            Some(t)
        } else {
            None
        };
        let (run, _) = drill_target(t, spec.as_ref()).ok_or("no drill action")?;
        return execute(st, client, None, &item, run, true, &query);
    }
    let (list, _) = actions(lua, st, &item, spec.as_ref(), &payload(&item));
    let main = primary(lua, st, client, &item, spec.as_ref());
    let mut keep_open = matches!(&item, LV::Table(t) if bool_field(t, "keep_open") == Some(true));
    let chosen: Option<Table> = if !key.is_empty() && key != "enter" {
        Some(find_key(st, &list, &key, 0).ok_or_else(|| format!("nothing bound to {key}"))?)
    } else if path.is_empty() || (path == [0] && main.is_some()) {
        None
    } else {
        let first = path[0]
            .checked_sub(usize::from(main.is_some()))
            .ok_or("no such action")?;
        let mut cur = match list.get(first) {
            Some(LV::Table(t)) => t.clone(),
            _ => return Err("no such action".into()),
        };
        for &i in &path[1..] {
            if let Some(why) = disabled(&cur) {
                return Ok(json!({ "hide": false, "toast": why }));
            }
            cur = match children(st, Some(&cur), "items").get(i) {
                Some(LV::Table(t)) => t.clone(),
                _ => return Err("no such action".into()),
            };
        }
        Some(cur)
    };
    let func = match &chosen {
        Some(a) => {
            if let Some(why) = disabled(a) {
                return Ok(json!({ "hide": false, "toast": why }));
            }
            keep_open = bool_field(a, "keep_open") == Some(true);
            function(a.raw_get::<LV>("run"))
        }
        None => main,
    };
    let Some(func) = func else {
        return Ok(json!({ "hide": false }));
    };
    execute(st, client, Some(&r), &item, func, keep_open, &query)
}

fn run_action(st: &State, item: &LV, run: Function, input: Option<&str>) -> Result<LV, String> {
    let tramp = st
        .tramp
        .borrow()
        .as_ref()
        .map(|t| t.run.clone())
        .ok_or("not ready")?;
    let reply = match input {
        Some(text) => tramp.call::<(bool, LV, Option<String>)>((run, item.clone(), text)),
        None => tramp.call::<(bool, LV, Option<String>)>((run, item.clone())),
    };
    match reply {
        Ok((_, _, Some(err))) => Err(err),
        Ok((_, ret, None)) => Ok(ret),
        Err(e) => {
            st.report("action", &e.to_string());
            Err(e.to_string())
        }
    }
}

/// In the launcher an action's error is a toast; other clients get it as the reply's error.
fn failed(client: Client, err: String) -> Result<JV, String> {
    if client == Client::Ui {
        Ok(json!({ "hide": false, "toast": err }))
    } else {
        Err(err)
    }
}

fn execute(
    st: &State,
    client: Client,
    result: Option<&ResultRef>,
    item: &LV,
    run: Function,
    keep_open: bool,
    query: &str,
) -> Result<JV, String> {
    let before = st.view_gen.get();
    let input = result.and_then(|r| r.input.as_deref());
    let ret = match run_action(st, item, run, input) {
        Ok(ret) => ret,
        Err(e) => return failed(client, e),
    };
    if let Some(r) = result.filter(|r| r.rooted && r.dynamic.is_none() && client == Client::Ui) {
        let tracked = st
            .sources
            .borrow()
            .iter()
            .find(|s| s.uid == r.source)
            .is_some_and(|s| s.frecency);
        if tracked {
            let query = if input.is_none() && st.opt_bool("search.learn", true) {
                query
            } else {
                ""
            };
            st.frecency.borrow_mut().record(&r.id, query);
            st.schedule_flush();
        }
    }
    let moved = st.view_gen.get() != before;
    let stay = matches!(ret, LV::Boolean(false)) || keep_open || moved;
    if client == Client::Ui {
        st.view_dirty.set(false);
    }
    Ok(json!({ "hide": !stay, "view": moved }))
}
