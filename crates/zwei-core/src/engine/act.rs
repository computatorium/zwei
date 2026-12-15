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
            Ok(LV::Table(a)) => a.sequence_values::<LV>().flatten().collect(),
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

fn personal(lua: &Lua, st: &State, item: &LV, r: &ResultRef) -> Option<Table> {
    let key = r.key.as_deref()?;
    let source = r.id.split_once('\u{1f}')?.0;
    let zwei: Table = lua.globals().get("zwei").ok()?;
    let actions: Function = zwei.raw_get("_launcher_actions").ok()?;
    let stable = r.rooted && r.dynamic.is_none();
    match actions.call((item.clone(), source, key, r.id.as_ref(), stable)) {
        Ok(items) => items,
        Err(e) => {
            st.report("launcher actions", &e.to_string());
            None
        }
    }
}

fn actions(
    lua: &Lua,
    st: &State,
    item: &LV,
    spec: Option<&Table>,
    payload: &Map<String, JV>,
    result: Option<&ResultRef>,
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
    if let Some(extra) = result.and_then(|r| personal(lua, st, item, r)) {
        if !out.is_empty() {
            out.push(LV::Boolean(false));
        }
        out.extend(extra.sequence_values::<LV>().flatten());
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

#[derive(Clone)]
struct Binding {
    run: Function,
    keep: bool,
    track: bool,
    advance: bool,
}

impl Binding {
    fn call(
        &self,
        st: &State,
        client: Client,
        result: &ResultRef,
        item: &LV,
        query: &str,
    ) -> Result<JV, String> {
        let mut reply = execute(
            st,
            client,
            self.track.then_some(result),
            item,
            self.run.clone(),
            self.keep,
            query,
        )?;
        if self.advance && reply["toast"].is_null() {
            reply["advance"] = JV::Bool(true);
        }
        Ok(reply)
    }
}

struct MenuAction {
    info: JV,
    binding: Option<Binding>,
    children: Vec<Self>,
}

impl MenuAction {
    fn label(info: JV) -> Self {
        Self {
            info,
            binding: None,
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

    fn at<'a>(mut list: &'a [Self], path: &[usize]) -> Result<&'a Self, String> {
        let mut selected = None;
        for &i in path {
            let action = list.get(i).ok_or("no such action")?;
            if action.info["disabled"].is_string() {
                return Ok(action);
            }
            selected = Some(action);
            list = &action.children;
        }
        selected.ok_or_else(|| "no such action".into())
    }

    fn by_key<'a>(list: &'a [Self], key: &str) -> Option<&'a Self> {
        for action in list {
            if action.info["disabled"].is_string() {
                continue;
            }
            if action.info["key"] == key && action.binding.is_some() {
                return Some(action);
            }
            if let Some(hit) = Self::by_key(&action.children, key) {
                return Some(hit);
            }
        }
        None
    }
}

fn menu_actions(
    st: &State,
    list: &[LV],
    parents: &mut Vec<Table>,
    remaining: &mut usize,
    drill_index: Option<usize>,
    shortcuts_only: bool,
) -> Vec<MenuAction> {
    if parents.len() >= 32 || *remaining == 0 {
        return Vec::new();
    }
    let count = list.len().min(*remaining);
    *remaining -= count;
    list[..count].iter().enumerate()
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
                let binding = function(t.raw_get::<LV>("run")).map(|run| Binding {
                    run,
                    keep: bool_field(t, "keep_open") == Some(true),
                    track: drill_index != Some(index) && bool_field(t, "_manage") != Some(true),
                    advance: bool_field(t, "_advance") == Some(true),
                });
                let mut children_out = Vec::new();
                let deferred = shortcuts_only && bool_field(t, "_menu_only") == Some(true);
                if !deferred && !parents.contains(t) && *remaining > 0 {
                    let nested = children(st, Some(t), "items");
                    if !nested.is_empty() {
                        parents.push(t.clone());
                        children_out = menu_actions(st, &nested, parents, remaining, None, shortcuts_only);
                        parents.pop();
                    }
                }
                MenuAction { info, binding, children: children_out }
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
    result: &ResultRef,
    shortcuts_only: bool,
) -> (Vec<MenuAction>, Map<String, JV>) {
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
            act.binding = Some(Binding {
                run,
                keep: true,
                track: false,
                advance: false,
            });
            list.push(act);
        }
        return (list, Map::new());
    }
    if let Some(run) = primary(lua, st, client, item, spec) {
        let name = label(t)
            .or_else(|| label(spec))
            .unwrap_or_else(|| "Open".into());
        let mut act = MenuAction::label(json!({ "name": name, "key": "enter" }));
        let keep = t.is_some_and(|t| bool_field(t, "keep_open") == Some(true));
        act.binding = Some(Binding {
            run,
            keep,
            track: true,
            advance: false,
        });
        list.push(act);
    }
    let drag = payload(item);
    let (actions, drill_index) = actions(
        lua,
        st,
        item,
        spec,
        &drag,
        (client == Client::Ui).then_some(result),
    );
    let mut remaining = 8192;
    list.extend(menu_actions(
        st,
        &actions,
        &mut Vec::new(),
        &mut remaining,
        drill_index,
        shortcuts_only,
    ));
    (list, drag)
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
    let (actions, _) = menu(lua, st, client, &item, spec.as_ref(), &result, false);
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
    let (item, result, query, binding) = {
        let snapshot = st.action_snapshot.borrow();
        let menu = snapshot
            .as_ref()
            .filter(|menu| client == Client::Ui && menu.id == id && menu.view == st.view_gen.get())
            .ok_or("actions changed")?;
        let action = MenuAction::at(&menu.actions, path)?;
        if let Some(why) = action.info["disabled"].as_str() {
            return Ok(json!({ "hide": false, "toast": why }));
        }
        let binding = action.binding.clone().ok_or("no such action")?;
        (
            menu.item.clone(),
            menu.result.clone(),
            menu.query.clone(),
            binding,
        )
    };
    let _owner = super::source_owner(st, result.source);
    binding.call(st, client, &result, &item, &query)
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

fn preview_value(item: &LV, spec: Option<&Table>) -> Option<LV> {
    [item.as_table(), spec]
        .into_iter()
        .flatten()
        .find_map(|t| t.raw_get::<LV>("preview").ok().filter(|v| !v.is_nil()))
}

fn render_preview(value: Option<LV>, item: &LV) -> JV {
    match value {
        Some(LV::Function(f)) => match f.call::<LV>(item.clone()) {
            Ok(v) => to_json(&v),
            Err(e) => JV::String(e.to_string()),
        },
        Some(v) => to_json(&v),
        None => JV::Null,
    }
}

pub fn preview(lua: &Lua, st: &State, client: Client, index: usize, gen: u64) -> JV {
    let Ok(r) = resolve(st, client, index, gen) else {
        return JV::Null;
    };
    let _owner = super::source_owner(st, r.source);
    let Some(item) = lua_item(lua, st, client, &r) else {
        return JV::Null;
    };
    if reason(&item).is_some() {
        return JV::Null;
    }
    let spec = source_spec(lua, st, r.source);
    let value = preview_value(&item, spec.as_ref());
    json!({ "preview": render_preview(value, &item) })
}

pub fn detail(
    lua: &Lua,
    st: &State,
    client: Client,
    index: usize,
    gen: u64,
    with_preview: bool,
) -> JV {
    let empty = json!({ "actions": [] });
    let Ok(r) = resolve(st, client, index, gen) else {
        return empty;
    };
    let _owner = super::source_owner(st, r.source);
    let Some(item) = lua_item(lua, st, client, &r) else {
        return empty;
    };
    let spec = source_spec(lua, st, r.source);
    let shortcuts_only = client == Client::Ui && !with_preview;
    let (menu, drag) = menu(lua, st, client, &item, spec.as_ref(), &r, shortcuts_only);
    let list = menu.iter().map(MenuAction::describe).collect::<Vec<_>>();
    if reason(&item).is_some() {
        return json!({ "actions": list });
    }
    let value = preview_value(&item, spec.as_ref());
    let mut reply = json!({ "actions": list, "has_preview": value.is_some(), "drag": drag });
    if with_preview {
        reply["preview"] = render_preview(value, &item);
    }
    reply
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
    let by_key = !key.is_empty() && key != "enter";
    if !by_key && path.is_empty() {
        let Some(run) = primary(lua, st, client, &item, spec.as_ref()) else {
            return Ok(json!({ "hide": false }));
        };
        let keep = item
            .as_table()
            .is_some_and(|t| bool_field(t, "keep_open") == Some(true));
        return execute(st, client, Some(&r), &item, run, keep, &query);
    }
    let (list, _) = menu(lua, st, client, &item, spec.as_ref(), &r, by_key);
    let chosen = if by_key {
        MenuAction::by_key(&list, &key).ok_or_else(|| format!("nothing bound to {key}"))?
    } else {
        MenuAction::at(&list, path)?
    };
    if let Some(why) = chosen.info["disabled"].as_str() {
        return Ok(json!({ "hide": false, "toast": why }));
    }
    let Some(binding) = &chosen.binding else {
        return Ok(json!({ "hide": false }));
    };
    binding.call(st, client, &r, &item, &query)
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
    let mut reply = json!({ "hide": !stay, "view": moved });
    if client == Client::Ui && result.is_some() {
        reply["remember"] = JV::Bool(true);
    }
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::engine::{query, register_source, test_state};
    use crate::state::Trampolines;

    fn actions_fixture(lua: &Lua, st: &State) -> mlua::Result<u64> {
        let run: Function = lua
            .load("return function(f, ...) return true, f(...) end")
            .eval()?;
        st.tramp.replace(Some(Trampolines {
            run: run.clone(),
            items: run.clone(),
            query: run.clone(),
            cancel_query: run,
        }));
        let spec = lua
            .load(
                r#"
            menus, previews, count, lookups = 0, 0, 0, 0
            local function add() count = count + 1 end
            group = { "Group", items = {
                { header = "Actions" }, "-",
                { "Add", run = add, key = "cmd+b", keep_open = true, _advance = true },
            } }
            local no = { "Locked", disabled = "Unavailable", items = {
                { "Hidden", key = "cmd+n", run = function() count = 999 end }
            } }
            local cycle = { "Repeat" }
            cycle.items = { cycle, cycle }
            local slow = { "Open With", _menu_only = true, items = function()
                lookups = lookups + 1
                return { { "App", run = add } }
            end }
            zwei = { _launcher_actions = function()
                return { { "Configure", run = add, key = "cmd+a", _manage = true } }
            end }
            return { name = "fixture", frecency = false, items = {
                { title = "Choice", id = "abc", run = add,
                  preview = function(item) previews = previews + 1 return item.title end,
                  actions = function() menus = menus + 1 return { group, no, slow, cycle } end }
            }}
        "#,
            )
            .eval::<Table>()?;
        register_source(lua, st, spec)?;
        let reply: JV =
            serde_json::from_str(&query(lua, st, Client::Ui, "choice", Some(1), 0)).unwrap();
        Ok(reply["gen"].as_u64().unwrap())
    }

    #[test]
    fn primary_and_drag_skip_previews() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = test_state();
        let gen = actions_fixture(&lua, &st)?;
        let reply = activate(&lua, &st, Client::Ui, 0, gen, &[], "").unwrap();
        assert_eq!(reply["remember"], true);
        assert_eq!(lua.globals().get::<i32>("menus")?, 0);
        let info = detail(&lua, &st, Client::Ui, 0, gen, false);
        assert_eq!(info["has_preview"], true);
        assert!(info.get("preview").is_none());
        assert!(preview(&lua, &st, Client::Ui, 0, gen + 1).is_null());
        assert_eq!(lua.globals().get::<i32>("previews")?, 0);
        assert_eq!(preview(&lua, &st, Client::Ui, 0, gen)["preview"], "Choice");
        assert_eq!(lua.globals().get::<i32>("previews")?, 1);
        assert_eq!(lua.globals().get::<i32>("menus")?, 1);
        assert_eq!(info["actions"][1]["children"][2]["key"], "cmd+b");
        activate(&lua, &st, Client::Ui, 0, gen, &[], "cmd+b").unwrap();
        assert_eq!(lua.globals().get::<i32>("lookups")?, 0);
        let snapshot = open_actions(&lua, &st, Client::Ui, 0, gen).unwrap();
        assert_eq!(snapshot["actions"][3]["children"][0]["name"], "App");
        assert_eq!(lua.globals().get::<i32>("lookups")?, 1);
        Ok(())
    }

    #[test]
    fn nested_actions_keep_snapshot_paths_and_respect_disabled_parents() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = test_state();
        let gen = actions_fixture(&lua, &st)?;
        let snapshot = open_actions(&lua, &st, Client::Ui, 0, gen).unwrap();
        let id = snapshot["id"].as_u64().unwrap();
        assert_eq!(snapshot["actions"][1]["children"][2]["name"], "Add");
        lua.load("group.items[3].run = function() count = 99 end")
            .exec()?;
        let reply = activate_action(&st, Client::Ui, id, &[1, 2]).unwrap();
        assert_eq!(reply["advance"], true);
        assert_eq!(reply["hide"], false);
        let disabled = activate_action(&st, Client::Ui, id, &[2, 0]).unwrap();
        assert_eq!(disabled["toast"], "Unavailable");
        assert_eq!(lua.globals().get::<i32>("count")?, 1);
        assert!(activate(&lua, &st, Client::Ui, 0, gen, &[], "cmd+n").is_err());
        let edit = activate(&lua, &st, Client::Ui, 0, gen, &[], "cmd+a").unwrap();
        assert!(edit.get("remember").is_none());
        assert_eq!(lua.globals().get::<i32>("count")?, 2);
        close_actions(&st, Client::Ui, id);
        assert!(activate_action(&st, Client::Ui, id, &[1, 2]).is_err());
        Ok(())
    }
}
