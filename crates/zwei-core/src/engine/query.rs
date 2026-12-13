use super::rank::{rank, EmptyKey, Pattern, Scope, Section, Tuning};
use super::{cancel_dynamic, ensure_loaded, run_dynamic, view_info, ResultRef};
use crate::conv::{json_str, str_field};
use crate::state::{Client, State};
use mlua::{Lua, Table, Value as LV};
use std::fmt::Write;
use std::time::Instant;

struct Row {
    id: String,
    title: String,
    source_title: String,
    source_icon: String,
    section: Section,
    hl: Vec<u32>,
    matched_alias: String,
    alias_match: &'static str,
    item: Option<LV>,
}

fn expand(st: &State, text: &str) -> Option<String> {
    let (word, rest) = text.split_once(' ')?;
    let to = st.options.borrow().with("launcher.keywords", |m| {
        m.get(word.to_lowercase())?.as_str().map(String::from)
    })?;
    let rest = rest.trim_start();
    let tight = to.chars().count() == 1 && !to.chars().all(char::is_alphanumeric);
    Some(if tight {
        format!("{to}{rest}")
    } else {
        format!("{} {rest}", to.trim_end())
    })
}

/// Whether a `search.*` list names this source, by name or title.
fn named(name: &str, s: &super::Source, sources: &[super::Source]) -> bool {
    if sources.iter().any(|candidate| candidate.name == name) {
        return s.name == name;
    }
    name.eq_ignore_ascii_case(&s.name) || name.eq_ignore_ascii_case(&s.title)
}

fn names(st: &State, key: &str) -> Vec<String> {
    st.options.borrow().with(key, |v| {
        v.as_array()
            .into_iter()
            .flatten()
            .filter_map(|v| v.as_str().map(String::from))
            .collect()
    })
}

fn lookup(map: &serde_json::Value, s: &super::Source, sources: &[super::Source]) -> Option<f64> {
    let v = map.get(&s.name).or_else(|| {
        let (_, v) = map
            .as_object()?
            .iter()
            .find(|(k, _)| named(k, s, sources))?;
        Some(v)
    })?;
    v.as_f64()
        .or_else(|| v.as_str()?.trim().parse().ok())
        .filter(|n| n.is_finite())
}

fn exact_root_alias(
    lua: &Lua,
    st: &State,
    raw: &str,
    disabled: &[String],
    hidden: &[String],
) -> bool {
    let alias = super::alias_key(raw);
    let available = |s: &super::Source, sources: &[super::Source]| {
        s.root
            && s.prefix.is_empty()
            && !disabled
                .iter()
                .chain(hidden)
                .any(|name| named(name, s, sources))
    };
    let configured = st.opt("launcher.aliases");
    let target = configured
        .as_object()
        .and_then(|map| {
            map.iter()
                .find(|(key, _)| super::alias_key(key) == alias)
                .and_then(|(_, target)| target.as_str())
        })
        .map(str::to_lowercase);
    let hints = lua
        .globals()
        .raw_get::<Table>("zwei")
        .and_then(|z| z.raw_get::<mlua::Function>("_alias_sources"))
        .and_then(|f| f.call::<Table>((alias.as_str(), target)));
    let pending: Vec<_> = {
        let sources = st.sources.borrow();
        sources
            .iter()
            .filter(|s| {
                s.has_items
                    && (s.loaded.is_none() || s.dirty)
                    && available(s, &sources)
                    && (s.aliases.contains_key(alias.as_str())
                        || hints
                            .as_ref()
                            .ok()
                            .and_then(|h| h.raw_get::<bool>(s.name.as_str()).ok())
                            == Some(true))
            })
            .map(|s| s.uid)
            .collect()
    };
    for uid in pending {
        ensure_loaded(lua, st, uid, true);
    }
    let sources = st.sources.borrow();
    sources
        .iter()
        .any(|s| available(s, &sources) && s.aliases.contains_key(alias.as_str()))
}

fn exact_command(
    lua: &Lua,
    st: &State,
    text: &str,
    disabled: &[String],
    hidden: &[String],
) -> bool {
    let candidate = lua
        .globals()
        .raw_get::<Table>("zwei")
        .and_then(|z| z.raw_get::<Table>("_command_titles"))
        .and_then(|t| t.raw_get::<String>(text.trim().to_lowercase()));
    let Ok(name) = candidate else { return false };
    let uid = {
        let sources = st.sources.borrow();
        let Some(s) = sources.iter().find(|s| s.name == name) else {
            return false;
        };
        if disabled.iter().chain(hidden).any(|n| named(n, s, &sources)) {
            return false;
        }
        s.uid
    };
    ensure_loaded(lua, st, uid, false);
    st.sources
        .borrow()
        .iter()
        .find(|s| s.uid == uid)
        .is_some_and(|s| {
            s.items.iter().any(|it| match &it.title {
                nucleo_matcher::Utf32String::Ascii(t) => t.eq_ignore_ascii_case(text.trim()),
                _ => it
                    .display
                    .as_ref()
                    .is_some_and(|t| t.to_lowercase() == text.trim().to_lowercase()),
            })
        })
}

/// Whether the whole text names a root item outright, such as "find my" for Find My. A keyword then
/// stays a word: the normal results show, with its expansion as a row of its own.
fn direct(lua: &Lua, st: &State, text: &str, disabled: &[String], hidden: &[String]) -> bool {
    let Some(p) = Pattern::tuned(text.trim(), &tuning(st)) else {
        return false;
    };
    let uids: Vec<u64> = {
        let sources = st.sources.borrow();
        sources
            .iter()
            .filter(|s| {
                s.root
                    && s.prefix.is_empty()
                    && s.has_items
                    && !disabled.iter().chain(hidden).any(|n| named(n, s, &sources))
            })
            .map(|s| s.uid)
            .collect()
    };
    for uid in uids {
        ensure_loaded(lua, st, uid, true);
        if st
            .sources
            .borrow()
            .iter()
            .find(|s| s.uid == uid)
            .is_some_and(|s| s.items.iter().any(|it| p.strong(it)))
        {
            return true;
        }
    }
    false
}

fn workflow_command(
    lua: &Lua,
    st: &State,
    raw: &str,
    disabled: &[String],
    hidden: &[String],
) -> (Vec<String>, Option<String>) {
    let matches = lua
        .globals()
        .raw_get::<Table>("zwei")
        .and_then(|z| z.raw_get::<mlua::Function>("_workflow_commands"))
        .and_then(|f| f.call::<(Vec<String>, Option<String>)>(raw));
    let Ok((mut commands, input)) = matches else {
        return Default::default();
    };
    {
        let sources = st.sources.borrow();
        commands.retain(|id| {
            sources.iter().any(|s| {
                &s.name == id && !disabled.iter().chain(hidden).any(|n| named(n, s, &sources))
            })
        });
    }
    if commands.is_empty() {
        return Default::default();
    }
    if input.is_some()
        && (exact_command(lua, st, raw, disabled, hidden)
            || exact_root_alias(lua, st, raw, disabled, hidden))
    {
        return (commands, None);
    }
    (commands, input)
}

pub fn alias_conflicts(lua: &Lua, st: &State, load: bool) -> serde_json::Value {
    use std::collections::BTreeMap;
    let hidden = names(st, "search.hidden");
    let disabled = names(st, "search.disabled");
    let visible = |s: &super::Source, all: &[super::Source]| {
        s.root
            && !hidden
                .iter()
                .chain(&disabled)
                .any(|name| named(name, s, all))
    };
    if load {
        let ids: Vec<_> = {
            let sources = st.sources.borrow();
            sources
                .iter()
                .filter(|s| s.has_items && visible(s, &sources))
                .map(|s| s.uid)
                .collect()
        };
        for uid in ids {
            ensure_loaded(lua, st, uid, true);
        }
    }
    let sources = st.sources.borrow();
    let mut owners = BTreeMap::<&str, BTreeMap<&str, String>>::new();
    for s in sources.iter().filter(|s| visible(s, &sources)) {
        let d = &s.dynamic[Client::Ui as usize];
        for (index, items) in [(&s.aliases, &s.items), (&d.aliases, &d.items)] {
            for (alias, rows) in index {
                for &i in rows {
                    let item = &items[i];
                    let title = item
                        .display
                        .as_deref()
                        .map(String::from)
                        .unwrap_or_else(|| item.title.to_string());
                    let owner = format!(
                        "{} · {} ({})",
                        title,
                        s.title,
                        item.key.as_deref().unwrap_or(&title)
                    );
                    owners.entry(alias).or_default().insert(&item.id, owner);
                }
            }
        }
    }
    let conflicts: Vec<_> = owners.into_iter().filter(|(_, v)| v.len() > 1)
        .map(|(alias, v)| serde_json::json!({"alias": alias, "owners": v.into_values().collect::<Vec<_>>() })).collect();
    conflicts.into()
}

fn tuning(st: &State) -> Tuning {
    let d = Tuning::default();
    let n = |k: &str, v: f32| st.opt_num(k, v as f64) as f32;
    Tuning {
        substring: st.opt_is("search.match", "substring"),
        case: st.options.borrow().with("search.case", |v| {
            v.as_str().unwrap_or("ignore").to_string()
        }),
        strictness: n("search.strictness", d.strictness),
        frecency: n("search.rank.frecency", d.frecency),
        prefix: n("search.rank.prefix", d.prefix),
        exact: n("search.rank.exact", d.exact),
        alias: n("search.rank.alias", d.alias),
        keywords: n("search.rank.keywords", d.keywords),
        fallbacks: st.opt_num("search.max_fallbacks", d.fallbacks as f64) as usize,
    }
}

pub fn query(
    lua: &Lua,
    st: &State,
    client: Client,
    raw: &str,
    limit: Option<usize>,
    seen_view: u64,
) -> String {
    let t0 = Instant::now();
    if client == Client::Ui {
        *st.query_text.borrow_mut() = raw.to_string();
    }
    st.frecency.borrow_mut().tick();
    let view_limit = if client == Client::Ui {
        st.views.borrow().last().and_then(|view| view.limit)
    } else {
        None
    };
    let limit = view_limit
        .or(limit)
        .unwrap_or_else(|| st.opt_num("launcher.max_results", 50.0) as usize)
        .clamp(1, 500);

    let view_gen = st.view_gen.get();
    let view_sources: Option<Vec<u64>> = if client == Client::Ui {
        st.views.borrow().last().map(|v| v.sources.clone())
    } else {
        None
    };
    let mut rooted = view_sources.is_none();
    let (disabled, hidden, order) = (
        names(st, "search.disabled"),
        names(st, "search.hidden"),
        names(st, "search.order"),
    );
    let (commands, input) = if rooted && raw.contains(char::is_whitespace) {
        workflow_command(lua, st, raw, &disabled, &hidden)
    } else {
        Default::default()
    };
    let expanded = if rooted && commands.is_empty() {
        expand(st, raw.trim_start()).filter(|_| {
            !exact_command(lua, st, raw, &disabled, &hidden)
                && !exact_root_alias(lua, st, raw, &disabled, &hidden)
                && !direct(lua, st, raw, &disabled, &hidden)
        })
    } else {
        None
    };
    let mut text = expanded.as_deref().unwrap_or(raw.trim_start());
    let min_query = st.opt("search.min_query");
    let plan: Vec<(u64, Option<usize>, Option<usize>)> = {
        let sources = st.sources.borrow();
        let disabled = |s| disabled.iter().any(|name| named(name, s, &sources));
        let hidden = |s| hidden.iter().any(|name| named(name, s, &sources));
        let tight = |p: &str| p.chars().count() == 1 && !p.chars().all(char::is_alphanumeric);
        let prefixed = sources
            .iter()
            .filter(|s| {
                rooted
                    && commands.is_empty()
                    && !disabled(s)
                    && !s.prefix.is_empty()
                    && text.starts_with(s.prefix.as_str())
                    && (tight(&s.prefix) || text[s.prefix.len()..].starts_with(char::is_whitespace))
            })
            .min_by_key(|s| std::cmp::Reverse(s.prefix.len()));
        let pick = |s: &super::Source| {
            let min = lookup(&min_query, s, &sources).map(|n| n.max(0.0) as usize);
            (
                s.uid,
                s.has_items.then(|| min.unwrap_or_default()),
                s.has_query.then(|| min.unwrap_or(s.min_query)),
            )
        };
        if input.is_some() {
            text = "";
            rooted = false;
            sources
                .iter()
                .filter(|s| commands.contains(&s.name))
                .map(pick)
                .collect()
        } else if let Some(s) = prefixed {
            text = text[s.prefix.len()..].trim_start();
            rooted = false;
            vec![pick(s)]
        } else if let Some(uids) = &view_sources {
            uids.iter()
                .filter_map(|u| sources.iter().find(|s| s.uid == *u))
                .filter(|s| !disabled(s))
                .map(pick)
                .collect()
        } else {
            let mut root: Vec<&super::Source> = sources
                .iter()
                .filter(|s| s.root && s.prefix.is_empty() && !disabled(s) && !hidden(s))
                .collect();
            if !order.is_empty() {
                root.sort_by_key(|s| {
                    order
                        .iter()
                        .position(|n| named(n, s, &sources))
                        .unwrap_or(usize::MAX)
                });
            }
            root.into_iter().map(pick).collect()
        }
    };
    let text = text.trim_end();
    let chars = text.chars().count();
    let slot = client as usize;
    let inactive: Vec<u64> = st
        .sources
        .borrow_mut()
        .iter_mut()
        .filter(|s| s.dynamic[slot].request != 0)
        .filter(|s| {
            !plan
                .iter()
                .any(|p| p.0 == s.uid && p.2.is_some_and(|min| chars >= min))
        })
        .map(|s| {
            s.dynamic[slot] = Default::default();
            s.uid
        })
        .collect();
    for uid in inactive {
        cancel_dynamic(st, uid, Some(client));
    }
    for (uid, items, dynamic) in &plan {
        if items.is_some_and(|min| chars >= min) {
            ensure_loaded(lua, st, *uid, false);
        }
        if dynamic.is_some_and(|min| chars >= min) {
            run_dynamic(lua, st, *uid, client, text);
        }
    }

    let tune = tuning(st);
    let weight_map = st.opt("search.weights");
    let reserve_map = st.opt("search.reserve");
    let pattern = Pattern::tuned(text, &tune);
    let mut refs = Vec::new();
    let mut rows = Vec::new();
    let (total, scanned);
    {
        let sources = st.sources.borrow();
        let frec = st.frecency.borrow();
        let mut matcher = st.matcher.borrow_mut();
        let active: Vec<usize> = plan
            .iter()
            .filter(|p| p.1.is_some_and(|min| chars >= min) || p.2.is_some_and(|min| chars >= min))
            .filter_map(|p| sources.iter().position(|s| s.uid == p.0))
            .collect();
        let alias_query = pattern.as_ref().map_or("", |p| p.lower.as_str());
        let mut first_owner: Option<&str> = None;
        let mut conflict = false;
        if !alias_query.is_empty() {
            'owners: for &i in &active {
                let source = &sources[i];
                let dyn_rows = &source.dynamic[slot];
                for (index, items) in [
                    (&source.aliases, &source.items),
                    (&dyn_rows.aliases, &dyn_rows.items),
                ] {
                    if let Some(rows) = index.get(alias_query) {
                        for &row in rows {
                            let id = items[row].id.as_ref();
                            if first_owner.is_some_and(|first| first != id) {
                                conflict = true;
                                break 'owners;
                            }
                            first_owner = Some(id);
                        }
                    }
                }
            }
        }
        let learned = if rooted && pattern.is_some() && st.opt_bool("search.learn", true) {
            frec.learned_for(text)
        } else {
            Vec::new()
        };
        let weights: Vec<Option<f32>> =
            if pattern.is_some() && weight_map.as_object().is_some_and(|m| !m.is_empty()) {
                sources
                    .iter()
                    .map(|s| lookup(&weight_map, s, &sources).and_then(super::rank::weight))
                    .collect()
            } else {
                Vec::new()
            };
        let priorities: Vec<usize> = if rooted && pattern.is_some() && !order.is_empty() {
            sources
                .iter()
                .map(|s| {
                    order
                        .iter()
                        .position(|n| named(n, s, &sources))
                        .unwrap_or(usize::MAX)
                })
                .collect()
        } else {
            Vec::new()
        };
        let reserves: Vec<usize> = if rooted && pattern.is_some() && order.is_empty() {
            sources
                .iter()
                .map(|s| lookup(&reserve_map, s, &sources).unwrap_or(0.0) as usize)
                .collect()
        } else {
            Vec::new()
        };
        let scope = Scope {
            pattern: pattern.as_ref(),
            rooted,
            learned: &learned,
            suggestions: st.opt_num("launcher.suggestions", 6.0) as usize,
            browse: st.opt_is("launcher.empty", "all"),
            limit,
            tune: &tune,
            weights: &weights,
            priorities: &priorities,
            reserves: &reserves,
            client,
        };
        let (hits, n, seen) = {
            let (h, n) = if rooted && pattern.is_none() {
                let key = EmptyKey {
                    client: slot,
                    limit,
                    suggestions: scope.suggestions,
                    browse: scope.browse,
                    frecency: (frec.gen, frec.minute()),
                    sources: active
                        .iter()
                        .map(|&i| {
                            let s = &sources[i];
                            (i, s.uid, s.loaded, s.dynamic[slot].revision)
                        })
                        .collect(),
                };
                let mut cache = st.empty_rank.borrow_mut();
                match &*cache {
                    Some((k, h, n)) if *k == key => (h.clone(), *n),
                    _ => {
                        let (h, n) = rank(&sources, &active, &scope, &frec, &mut matcher);
                        *cache = Some((key, h.clone(), n));
                        (h, n)
                    }
                }
            } else {
                rank(&sources, &active, &scope, &frec, &mut matcher)
            };
            (
                h,
                n,
                active
                    .iter()
                    .map(|&i| sources[i].items.len())
                    .sum::<usize>(),
            )
        };
        total = n;
        scanned = seen;
        let highlight = st.opt_bool("appearance.highlight_matches", true);
        let tables: Vec<(Option<Table>, Option<Table>)> = active
            .iter()
            .map(|&i| {
                let s = &sources[i];
                let get = |k: &Option<mlua::RegistryKey>| {
                    k.as_ref().and_then(|k| lua.registry_value(k).ok())
                };
                (get(&s.table), get(&s.dynamic[slot].table))
            })
            .collect();
        for h in &hits {
            let s = &sources[h.src as usize];
            let it = if h.dynamic {
                &s.dynamic[slot].items[h.idx as usize]
            } else {
                &s.items[h.idx as usize]
            };
            let table = if h.dynamic {
                &tables[h.order as usize].1
            } else {
                &tables[h.order as usize].0
            };
            let mut hl = Vec::new();
            if let (Some(p), true, false) = (&pattern, highlight, h.dynamic) {
                p.indices(it, &mut matcher, &mut hl);
            }
            let matched = if alias_query.is_empty() || it.disabled {
                None
            } else {
                it.aliases
                    .iter()
                    .find(|a| a.as_ref() == alias_query)
                    .or_else(|| it.aliases.iter().find(|a| a.starts_with(alias_query)))
            };
            rows.push(Row {
                matched_alias: matched.map(|a| a.to_string()).unwrap_or_default(),
                alias_match: match matched {
                    None => "",
                    Some(a) if a.as_ref() != alias_query => "prefix",
                    Some(_) if conflict => "ambiguous",
                    Some(_) => "exact",
                },
                id: match &it.key {
                    Some(key) => format!("{}\u{1e}{key}", s.name),
                    None => it.id.to_string(),
                },
                title: it
                    .display
                    .as_deref()
                    .map_or_else(|| it.title.to_string(), String::from),
                source_title: s.title.clone(),
                source_icon: s.icon.clone(),
                section: h.section,
                hl,
                item: table
                    .as_ref()
                    .and_then(|t| t.raw_get::<LV>(h.idx as usize + 1).ok()),
            });
            refs.push(ResultRef {
                source: s.uid,
                idx: h.idx as usize,
                dynamic: h.dynamic.then(|| s.dynamic[slot].revision),
                id: it.id.clone(),
                key: it.key.clone(),
                rooted: rooted || input.is_some(),
                input: input.as_deref().map(Box::from),
            });
        }
    }

    let badges = rooted && pattern.is_some() && st.opt_bool("appearance.badges", true);
    let mut out = String::with_capacity(256 + rows.len() * 160);
    let gen = {
        let mut results = st.results.borrow_mut();
        let slot = &mut results[client as usize];
        slot.gen += 1;
        slot.view = view_gen;
        slot.refs = refs;
        slot.gen
    };
    let _ = write!(out, "{{\"gen\":{gen},\"items\":[");
    for (i, row) in rows.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str("{\"id\":");
        json_str(&mut out, &row.id);
        out.push_str(",\"title\":");
        json_str(&mut out, &row.title);
        let t = match &row.item {
            Some(LV::Table(t)) => Some(t),
            _ => None,
        };
        let field = |k: &str| t.map(|t| str_field(t, k)).unwrap_or_default();
        let put = |out: &mut String, k: &str, v: &str| {
            if !v.is_empty() {
                let _ = write!(out, ",\"{k}\":");
                json_str(out, v);
            }
        };
        if let Some(input) = &input {
            put(&mut out, "subtitle", input);
        } else {
            put(&mut out, "subtitle", &field("subtitle"));
        }
        if t.is_some_and(|item| crate::conv::bool_field(item, "_plugin_symbol") == Some(true)) {
            out.push_str(",\"plugin_symbol\":true");
        }
        let icon = field("icon");
        put(
            &mut out,
            "icon",
            if icon.is_empty() {
                &row.source_icon
            } else {
                &icon
            },
        );
        let badge = field("badge");
        put(
            &mut out,
            "badge",
            if badge.is_empty() && badges && row.section != Section::Fallback {
                &row.source_title
            } else {
                &badge
            },
        );
        put(&mut out, "mark", &field("mark"));
        put(&mut out, "matched_alias", &row.matched_alias);
        put(&mut out, "alias_match", row.alias_match);
        if let Some(t) = t {
            let alias = match t.raw_get::<LV>("alias") {
                Ok(LV::String(s)) => s.to_string_lossy().to_string(),
                Ok(LV::Table(a)) => a
                    .sequence_values::<String>()
                    .flatten()
                    .min_by(|a, b| a.len().cmp(&b.len()).then_with(|| a.cmp(b)))
                    .unwrap_or_default(),
                _ => String::new(),
            };
            put(&mut out, "alias", &alias);
        }
        let explicit = field("section");
        let section = match row.section {
            Section::Suggested => "Suggestions".to_string(),
            Section::Source => row.source_title.clone(),
            Section::Fallback => format!("Use “{text}” with"),
            Section::None => explicit,
        };
        put(&mut out, "section", &section);
        if let Some(t) = t {
            match t.raw_get::<LV>("disabled") {
                Ok(LV::String(s)) => put(&mut out, "disabled", &s.to_string_lossy()),
                Ok(LV::Boolean(true)) => put(&mut out, "disabled", "Not available on this Mac"),
                _ => {}
            }
            if ["file", "url", "text", "image", "drag"]
                .iter()
                .any(|k| !matches!(t.raw_get::<LV>(*k), Ok(LV::Nil)))
            {
                out.push_str(",\"drag\":true");
            }
        }
        if !row.hl.is_empty() {
            out.push_str(",\"hl\":[");
            for (j, n) in row.hl.iter().enumerate() {
                let _ = write!(out, "{}{n}", if j > 0 { "," } else { "" });
            }
            out.push(']');
        }
        out.push('}');
    }
    let _ = write!(
        out,
        "],\"total\":{total},\"scanned\":{scanned},\"errors\":{},\"took_us\":{}",
        st.errors.borrow().len(),
        t0.elapsed().as_micros()
    );
    if client == Client::Ui && st.view_gen.get() != seen_view {
        let _ = write!(out, ",\"view\":{}", view_info(st));
    }
    if let Some(s) = (client == Client::Ui).then(|| spans(lua, raw)).flatten() {
        let _ = write!(out, ",\"spans\":{s}");
    }
    out.push('}');
    if client == Client::Ui {
        st.ui_dirty.set(false);
        st.view_dirty.set(false);
    }
    out
}

/// Highlights for the query text from Lua `zwei._spans`: a JSON array, or nothing.
fn spans(lua: &Lua, raw: &str) -> Option<String> {
    let zwei: Table = lua.globals().get("zwei").ok()?;
    zwei.get::<LV>("spans").ok()?;
    let f: mlua::Function = zwei.get("_spans").ok()?;
    let s: String = f.call::<Option<String>>(raw).ok()??;
    s.starts_with('[').then_some(s)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::engine::{register_source, remove_source};
    use crate::options::OptionDef;
    use crate::paths::Paths;
    use crate::state::Spawner;
    use serde_json::{json, Value};
    use std::sync::mpsc;

    #[test]
    fn empty_query_rebuilds_after_an_inactive_source_is_removed() -> mlua::Result<()> {
        let lua = Lua::new();
        let dir =
            std::env::temp_dir().join(format!("zwei-empty-query-test-{}", std::process::id()));
        let paths = Paths {
            config: dir.clone(),
            data: dir.clone(),
            plugins: dir.join("plugins"),
            state: dir.join("state"),
            types: dir.join("types"),
            store: dir.join("store"),
            socket: dir.join("socket"),
            init_lua: dir.join("init.lua"),
            log: dir.join("log"),
        };
        let (tx, _rx) = mpsc::channel();
        let st = State::new(paths, None, Spawner { tx, host: None });
        st.options.borrow_mut().define(OptionDef {
            key: "launcher.empty".into(),
            default: json!("all"),
            ..Default::default()
        });

        let inactive = lua
            .load("return {name = 'inactive', root = false}")
            .eval()?;
        let visible = lua
            .load("return {name = 'visible', items = {'Visible'}}")
            .eval()?;
        let uid = register_source(&lua, &st, inactive)?;
        register_source(&lua, &st, visible)?;

        let first = query(&lua, &st, Client::Ui, "", None, 1);
        let first: Value = serde_json::from_str(&first).unwrap();
        assert_eq!(first["items"][0]["title"], "Visible");
        let cached = query(&lua, &st, Client::Ui, "", None, 1);
        let cached: Value = serde_json::from_str(&cached).unwrap();
        assert_eq!(cached["items"], first["items"]);
        remove_source(&lua, &st, uid);
        assert!(st.ui_dirty.get());
        let updated = query(&lua, &st, Client::Ui, "", None, 1);
        let updated: Value = serde_json::from_str(&updated).unwrap();
        assert_eq!(updated["items"], first["items"]);
        Ok(())
    }
}
