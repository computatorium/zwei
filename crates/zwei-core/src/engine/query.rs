use super::rank::{rank, EmptyKey, Pattern, Scope, Section, Tuning};
use super::{cancel_inactive, ensure_loaded, run_dynamic, view_info, ResultRef};
use crate::conv::{json_str, str_field};
use crate::state::{Client, State};
use mlua::{Lua, Table, Value as LV};
use std::collections::HashMap;
use std::fmt::Write;
use std::rc::Rc;
use std::time::Instant;
use unicode_segmentation::UnicodeSegmentation;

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

fn tight(prefix: &str) -> bool {
    let mut chars = prefix.chars();
    chars.next().is_some_and(|c| !c.is_alphanumeric()) && chars.next().is_none()
}

fn keyword(st: &State, word: &str) -> Option<String> {
    st.options.borrow().with("launcher.keywords", |m| {
        m.get(word.to_lowercase())?.as_str().map(String::from)
    })
}

fn expand(st: &State, text: &str) -> Option<String> {
    let (word, rest) = text.split_once(' ')?;
    let to = keyword(st, word)?;
    let rest = rest.trim_start();
    Some(if tight(&to) {
        format!("{to}{rest}")
    } else {
        format!("{} {rest}", to.trim_end())
    })
}

pub(super) struct Rule {
    disabled: bool,
    pub(super) root: bool,
    pub(super) items: Option<usize>,
    dynamic: Option<usize>,
}

impl Rule {
    fn eligible(&self, len: usize) -> bool {
        self.root
            && (self.items.is_some_and(|n| len >= n) || self.dynamic.is_some_and(|n| len >= n))
    }
}

#[derive(Default)]
pub(crate) struct Policy {
    by_name: HashMap<String, usize>,
    pub(super) by_uid: HashMap<u64, usize>,
    pub(super) rules: Vec<Rule>,
    pub(super) root: Vec<usize>,
    prefixes: Vec<usize>,
    weights: Vec<Option<f32>>,
    priorities: Vec<usize>,
    reserves: Vec<usize>,
    favorites: HashMap<String, usize>,
}

fn length(text: &str) -> usize {
    let text = text.trim();
    if text.is_ascii() {
        text.len()
    } else {
        text.graphemes(true).count()
    }
}

pub(super) fn policy(st: &State) -> Rc<Policy> {
    if let Some(policy) = st.search_policy.borrow().as_ref() {
        return policy.clone();
    }
    let sources = st.sources.borrow();
    let mut p = Policy::default();
    for (i, s) in sources.iter().enumerate() {
        p.by_name.insert(s.name.clone(), i);
        p.by_uid.insert(s.uid, i);
    }
    let disabled = names(st, "search.disabled");
    let hidden = names(st, "search.hidden");
    let order = names(st, "search.order");
    let min_query = st.opt("search.min_query");
    let weights = st.opt("search.weights");
    let reserves = st.opt("search.reserve");
    for (i, s) in sources.iter().enumerate() {
        // An exact source name takes precedence over a shared display title.
        let named = |key: &str| {
            p.by_name.get(key).map_or_else(
                || key.eq_ignore_ascii_case(&s.name) || key.eq_ignore_ascii_case(&s.title),
                |&idx| idx == i,
            )
        };
        let lookup = |map: &serde_json::Value| {
            let v = map.get(&s.name).or_else(|| {
                map.as_object()?
                    .iter()
                    .find(|(k, _)| named(k))
                    .map(|(_, value)| value)
            })?;
            v.as_f64()
                .or_else(|| v.as_str()?.trim().parse().ok())
                .filter(|n| n.is_finite())
        };
        let disabled = disabled.iter().any(|key| named(key));
        let root =
            s.root && s.prefix.is_empty() && !disabled && !hidden.iter().any(|key| named(key));
        let min = lookup(&min_query).map(|n| n as usize);
        p.rules.push(Rule {
            disabled,
            root,
            items: s
                .has_items
                .then(|| min.unwrap_or(if s.has_query { 0 } else { s.min_query })),
            dynamic: s.has_query.then(|| min.unwrap_or(s.min_query)),
        });
        if root {
            p.root.push(i);
        } else if !disabled && !s.prefix.is_empty() {
            p.prefixes.push(i);
        }
        p.weights
            .push(lookup(&weights).and_then(super::rank::weight));
        if order.is_empty() {
            p.reserves
                .push(lookup(&reserves).unwrap_or_default() as usize);
        } else {
            p.priorities
                .push(order.iter().position(|k| named(k)).unwrap_or(usize::MAX));
        }
    }
    if !order.is_empty() {
        p.root.sort_by_key(|&i| p.priorities[i]);
    }
    p.prefixes
        .sort_by_key(|&i| std::cmp::Reverse(sources[i].prefix.len()));
    for (i, key) in names(st, "launcher.favorites").into_iter().enumerate() {
        p.favorites.entry(key).or_insert(i);
    }
    let p = Rc::new(p);
    st.empty_rank.take();
    st.search_policy.replace(Some(p.clone()));
    p
}

fn prefix(st: &State, policy: &Policy, text: &str) -> Option<(usize, usize)> {
    let sources = st.sources.borrow();
    policy.prefixes.iter().find_map(|&i| {
        let p = &sources[i].prefix;
        let rest = text.strip_prefix(p.as_str())?;
        (tight(p) || rest.starts_with(char::is_whitespace)).then_some((i, p.len()))
    })
}

pub(crate) fn query_prefix(st: &State, raw: &str) -> (usize, usize) {
    let text = raw.trim_start();
    let offset = raw.len() - text.len();
    let len = prefix(st, &policy(st), text).map(|(_, n)| n).or_else(|| {
        let (word, _) = text.split_once(' ')?;
        keyword(st, word).map(|_| word.len())
    });
    len.map_or((0, 0), |n| (offset + 1, offset + n))
}

pub(crate) fn source_eligible(st: &State, name: &str, query: Option<&str>) -> bool {
    let policy = policy(st);
    policy.by_name.get(name).is_some_and(|&i| {
        let rule = &policy.rules[i];
        query.map_or(rule.root, |text| rule.eligible(length(text)))
    })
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

fn exact_root_alias(lua: &Lua, st: &State, raw: &str) -> bool {
    let alias = super::alias_key(raw);
    let len = length(raw);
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
        let policy = policy(st);
        policy
            .root
            .iter()
            .filter(|&&i| policy.rules[i].items.is_some_and(|min| len >= min))
            .map(|&i| &sources[i])
            .filter(|s| {
                (s.loaded.is_none() || s.dirty)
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
    let policy = policy(st);
    policy.root.iter().any(|&i| {
        policy.rules[i].items.is_some_and(|min| len >= min)
            && sources[i].aliases.contains_key(alias.as_str())
    })
}

fn exact_command(lua: &Lua, st: &State, text: &str) -> bool {
    let candidate = lua
        .globals()
        .raw_get::<Table>("zwei")
        .and_then(|z| z.raw_get::<Table>("_command_titles"))
        .and_then(|t| t.raw_get::<String>(text.trim().to_lowercase()));
    let Ok(name) = candidate else { return false };
    if !source_eligible(st, &name, Some(text)) {
        return false;
    }
    let uid = st.sources.borrow()[policy(st).by_name[&name]].uid;
    ensure_loaded(lua, st, uid, false);
    super::source(st, uid).is_some_and(|s| {
        s.items.iter().any(|it| {
            !it.disabled
                && match &it.title {
                    nucleo_matcher::Utf32String::Ascii(t) => t.eq_ignore_ascii_case(text.trim()),
                    _ => it
                        .display
                        .as_ref()
                        .is_some_and(|t| t.to_lowercase() == text.trim().to_lowercase()),
                }
        })
    })
}

/// Whether the whole text names a root item outright, such as "find my" for Find My. A keyword then
/// stays a word: the normal results show, with its expansion as a row of its own.
fn direct(lua: &Lua, st: &State, text: &str) -> bool {
    let Some(p) = Pattern::tuned(text.trim(), &tuning(st)) else {
        return false;
    };
    let uids: Vec<u64> = {
        let sources = st.sources.borrow();
        let policy = policy(st);
        let len = length(text);
        policy
            .root
            .iter()
            .filter(|&&i| policy.rules[i].items.is_some_and(|min| len >= min))
            .map(|&i| sources[i].uid)
            .collect()
    };
    for uid in uids {
        ensure_loaded(lua, st, uid, true);
        if super::source(st, uid).is_some_and(|s| s.items.iter().any(|it| p.strong(it))) {
            return true;
        }
    }
    false
}

fn workflow_command(lua: &Lua, st: &State, raw: &str) -> (Vec<String>, Option<String>) {
    let matches = lua
        .globals()
        .raw_get::<Table>("zwei")
        .and_then(|z| z.raw_get::<mlua::Function>("_workflow_commands"))
        .and_then(|f| f.call::<(Vec<String>, Option<String>)>(raw));
    let Ok((mut commands, input)) = matches else {
        return Default::default();
    };
    commands.retain(|id| source_eligible(st, id, Some(raw)));
    if commands.is_empty() {
        return Default::default();
    }
    if input.is_some() && (exact_command(lua, st, raw) || exact_root_alias(lua, st, raw)) {
        return (commands, None);
    }
    (commands, input)
}

pub fn alias_conflicts(lua: &Lua, st: &State, load: bool) -> serde_json::Value {
    use std::collections::BTreeMap;
    if load {
        let ids: Vec<_> = {
            let sources = st.sources.borrow();
            policy(st)
                .root
                .iter()
                .filter(|&&i| sources[i].has_items)
                .map(|&i| sources[i].uid)
                .collect()
        };
        for uid in ids {
            ensure_loaded(lua, st, uid, true);
        }
    }
    let sources = st.sources.borrow();
    let mut owners = BTreeMap::<&str, BTreeMap<&str, String>>::new();
    let policy = policy(st);
    for &i in &policy.root {
        let s = &sources[i];
        let d = &s.dynamic[Client::Ui as usize];
        for (index, items) in [(&s.aliases, &s.items), (&d.aliases, &d.items)] {
            for (alias, rows) in index {
                if !policy.rules[i].eligible(length(alias)) {
                    continue;
                }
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
                    owners
                        .entry(alias)
                        .or_default()
                        .entry(item.identity())
                        .or_insert(owner);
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
    let (commands, input) = if rooted && raw.contains(char::is_whitespace) {
        workflow_command(lua, st, raw)
    } else {
        Default::default()
    };
    let expanded = if rooted && commands.is_empty() {
        expand(st, raw.trim_start()).filter(|_| {
            !exact_command(lua, st, raw) && !exact_root_alias(lua, st, raw) && !direct(lua, st, raw)
        })
    } else {
        None
    };
    let mut text = expanded.as_deref().unwrap_or(raw.trim_start());
    let initial = policy(st);
    let plan = {
        let prefixed = (rooted && commands.is_empty())
            .then(|| prefix(st, &initial, text))
            .flatten();
        if input.is_some() {
            text = "";
            rooted = false;
            commands
                .iter()
                .filter_map(|k| initial.by_name.get(k).copied())
                .collect()
        } else if let Some((i, n)) = prefixed {
            text = text[n..].trim_start();
            rooted = false;
            vec![i]
        } else if let Some(uids) = &view_sources {
            uids.iter()
                .filter_map(|uid| initial.by_uid.get(uid).copied())
                .filter(|&i| !initial.rules[i].disabled)
                .collect()
        } else {
            initial.root.clone()
        }
    };
    let text = text.trim_end();
    let chars = length(if input.is_some() { raw } else { text });
    let slot = client as usize;
    let mut active = Vec::with_capacity(plan.len());
    let mut run = vec![false; initial.rules.len()];
    let mut jobs = Vec::new();
    {
        let sources = st.sources.borrow();
        for i in plan {
            let s = &sources[i];
            let rule = &initial.rules[i];
            let items = rule.items.is_some_and(|min| chars >= min);
            run[i] = rule.dynamic.is_some_and(|min| chars >= min);
            if items || run[i] {
                active.push(i);
            }
            let load = items && s.needs_load();
            let query = run[i] && (s.dynamic[slot].request == 0 || s.dynamic[slot].text != text);
            if load || query {
                jobs.push((s.uid, load, query));
            }
        }
    }
    cancel_inactive(st, client, &run);
    for (uid, load, query) in jobs {
        if load {
            ensure_loaded(lua, st, uid, client == Client::Remote);
        }
        if query {
            run_dynamic(lua, st, uid, client, text);
        }
    }

    let tune = tuning(st);
    let current = policy(st);
    // Providers may add or remove sources while answering.
    if !Rc::ptr_eq(&initial, &current) {
        let mut remap = vec![None; initial.rules.len()];
        for (uid, &old) in &initial.by_uid {
            remap[old] = current.by_uid.get(uid).copied();
        }
        active = active
            .into_iter()
            .filter_map(|i| remap[i])
            .filter(|&i| {
                let r = &current.rules[i];
                if rooted {
                    r.eligible(chars)
                } else {
                    !r.disabled
                }
            })
            .collect();
    }
    let pattern = Pattern::tuned(text, &tune);
    let mut refs = Vec::new();
    let mut rows = Vec::new();
    let (total, scanned);
    {
        let sources = st.sources.borrow();
        let frec = st.frecency.borrow();
        let mut matcher = st.matcher.borrow_mut();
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
                            let id = items[row].identity();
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
        let scope = Scope {
            pattern: pattern.as_ref(),
            rooted,
            learned: &learned,
            suggestions: st.opt_num("launcher.suggestions", 6.0) as usize,
            browse: st.opt_is("launcher.empty", "all"),
            limit,
            tune: &tune,
            weights: &current.weights,
            priorities: &current.priorities,
            reserves: if rooted { &current.reserves } else { &[] },
            favorites: &current.favorites,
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
        if client == Client::Remote {
            let mut results = st.results.borrow_mut();
            let loading = &mut results[slot].loading;
            loading.clear();
            loading.extend(
                active
                    .iter()
                    .filter_map(|&i| sources[i].loading.then_some(sources[i].uid)),
            );
        }
        for h in &hits {
            let s = &sources[h.src as usize];
            let it = if h.dynamic {
                &s.dynamic[slot].items[h.idx as usize]
            } else {
                &s.items[h.idx as usize]
            };
            let table = if h.dynamic {
                &s.dynamic[slot].table
            } else {
                &s.table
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
                    .and_then(|key| lua.registry_value::<Table>(key).ok())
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
        put(&mut out, "shortcut", &field("shortcut"));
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
            Section::Favorite => "Favorites".to_string(),
            Section::Suggested => "Suggestions".to_string(),
            Section::Source => row.source_title.clone(),
            Section::Fallback => format!("Use “{text}” with"),
            Section::None => explicit,
        };
        put(&mut out, "section", &section);
        if let Some(t) = t {
            if matches!(
                t.raw_get::<LV>("disabled"),
                Ok(LV::String(_) | LV::Boolean(true))
            ) && matches!(t.raw_get::<LV>("fix"), Ok(LV::Function(_)))
            {
                out.push_str(",\"fixable\":true");
            }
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
    use crate::engine::{register_source, remove_source, test_state as state};
    use crate::options::OptionDef;
    use serde_json::{json, Value};

    fn option(st: &State, key: &str, value: Value) {
        st.options.borrow_mut().define(OptionDef {
            key: key.into(),
            default: value,
            ..Default::default()
        });
        crate::engine::option_changed(st, key);
    }

    fn rows(lua: &Lua, st: &State, text: &str, limit: usize) -> Vec<Value> {
        let output = query(lua, st, Client::Ui, text, Some(limit), 1);
        let mut result: Value = serde_json::from_str(&output).unwrap();
        serde_json::from_value(result["items"].take()).unwrap()
    }

    #[test]
    fn favorites_keep_order_and_separate_usage_by_path() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        register_source(
            &lua,
            &st,
            lua.load(
                r#"return {name="local", items={
            {title="Same", file="/a"}, {title="Same", file="/b"},
            {title="Else", id="else", shortcut="cmd+k"},
            {title="Missing", id="x", disabled="Install", fix=function() end}
        }}"#,
            )
            .eval()?,
        )?;
        option(&st, "launcher.favorites", json!(["x", "else", "/a", "/a"]));
        option(&st, "launcher.suggestions", json!(1));
        for id in ["/a", "/b"] {
            st.frecency
                .borrow_mut()
                .record(&format!("local\u{1f}{id}"), "s");
        }
        let list = rows(&lua, &st, "", 10);
        assert_eq!(list.len(), 3);
        assert_eq!(list[0]["shortcut"], "cmd+k");
        assert_eq!(list[1]["section"], "Favorites");
        assert_eq!(list[2]["section"], "Suggestions");
        assert_eq!(list[2]["id"], "local\u{1e}/b");
        assert_eq!(rows(&lua, &st, "", 10), list);
        option(&st, "launcher.favorites", json!(["/a", "else"]));
        assert_eq!(rows(&lua, &st, "", 1), [list[1].clone()]);
        assert_eq!(rows(&lua, &st, "Missing", 1)[0]["fixable"], true);
        assert!(rows(&lua, &st, "Else", 1)[0]["section"].is_null());
        option(&st, "search.hidden", json!(["Local"]));
        assert!(rows(&lua, &st, "", 10).is_empty());
        Ok(())
    }

    #[test]
    fn remote_empty_search_waits_for_active_static_favorites_only() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        let noop = lua.create_function(|_, ()| Ok(()))?;
        st.tramp.replace(Some(crate::state::Trampolines {
            run: noop.clone(),
            query: noop.clone(),
            cancel_query: noop,
            items: lua
                .load("return function(_, set) publish = set end")
                .eval()?,
        }));
        let uid = register_source(
            &lua,
            &st,
            lua.load("return {name='pins',items=function() end}")
                .eval()?,
        )?;
        register_source(
            &lua,
            &st,
            lua.load("return {name='other',prefix='?',items={}}")
                .eval()?,
        )?;
        option(&st, "launcher.favorites", json!(["/one"]));
        let remote = |text| query(&lua, &st, Client::Remote, text, None, 1);
        let pending = || crate::engine::query_activity(&st, Client::Remote).pending;
        remote("");
        assert!(pending());
        remote("?x");
        assert!(!pending());
        remote("");
        assert!(pending());
        lua.load("publish({{title='One',file='/one'}})").exec()?;
        assert!(!pending());
        let result: Value = serde_json::from_str(&remote("")).unwrap();
        assert_eq!(result["items"][0]["section"], "Favorites");
        remove_source(&lua, &st, uid);
        st.tramp.take();
        Ok(())
    }

    #[test]
    fn prefix_visibility_and_debounce_follow_the_latest_query() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        register_source(
            &lua,
            &st,
            lua.load("return {name='smile', prefix='😎', debounce=3600, query=function() end}")
                .eval()?,
        )?;
        assert_eq!(query_prefix(&st, "  😎work"), (3, 6));
        for i in 0..100 {
            rows(&lua, &st, &format!("  😎{i}"), 1);
            assert_eq!(st.timers.borrow().len(), 1);
        }
        query(&lua, &st, Client::Remote, "😎remote", Some(1), 1);
        assert_eq!(st.timers.borrow().len(), 2);
        cancel_inactive(&st, Client::Ui, &[]);
        assert_eq!(st.timers.borrow().len(), 1);
        option(&st, "search.disabled", json!(["smile"]));
        assert_eq!(query_prefix(&st, "😎work"), (0, 0));
        assert!(st.timers.borrow().is_empty());
        Ok(())
    }

    #[test]
    fn visibility_and_order_follow_live_source_names_and_minimum_lengths() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        option(&st, "search.hidden", json!(["File"]));
        option(&st, "search.order", json!(["two", "one"]));
        for spec in [
            "return {name='one', title='File', items={'Find Me'}}",
            "return {name='two', items={'Find Alternative'}}",
            "return {name='prefix', prefix='?', items={'Find Me'}}",
        ] {
            register_source(&lua, &st, lua.load(spec).eval()?)?;
        }
        assert!(!source_eligible(&st, "one", None));
        assert!(!source_eligible(&st, "prefix", None));
        let uid = register_source(
            &lua,
            &st,
            lua.load("return {name='File', items={}}").eval()?,
        )?;
        assert!(source_eligible(&st, "one", None));
        option(&st, "search.min_query", json!({"one": 10}));
        assert!(!direct(&lua, &st, "Find Me"));
        assert!(st.sources.borrow()[0].loaded.is_none());
        assert!(!source_eligible(&st, "one", Some("12345678e\u{301}")));
        assert!(source_eligible(&st, "one", Some("123456789é")));
        option(&st, "search.min_query", json!({}));
        assert_eq!(rows(&lua, &st, "Find", 1)[0]["title"], "Find Alternative");
        option(&st, "search.order", json!(["one", "two"]));
        assert_eq!(rows(&lua, &st, "Find", 1)[0]["title"], "Find Me");
        remove_source(&lua, &st, uid);
        assert!(!source_eligible(&st, "one", None));
        Ok(())
    }

    #[test]
    fn dynamic_aliases_ignore_duplicate_owners_and_stale_publications() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        register_source(&lua, &st, lua.load("return {name='static', items={{title='Find', id='same', alias='find'}, 'Zqxv test'}}").eval()?)?;
        let uid = register_source(
            &lua,
            &st,
            lua.load("return {name='dynamic', query=function() end}")
                .eval()?,
        )?;
        let publish = |request, code| -> mlua::Result<bool> {
            Ok(crate::engine::set_dynamic(
                &lua,
                &st,
                uid,
                Client::Ui,
                request,
                Some(lua.load(code).eval()?),
            ))
        };
        let request = |text| {
            rows(&lua, &st, text, 3);
            st.sources.borrow()[1].dynamic[0].request
        };
        let first = request("find");
        let second = request("zqxv");
        assert!(publish(second, "return {{title='Shortcut',alias='zqxv'}}")?);
        assert_eq!(rows(&lua, &st, "zqxv", 1)[0]["title"], "Shortcut");
        let third = request("find");
        assert!(!publish(first, "return {'Obsolete'}")?);
        assert!(publish(
            third,
            "return {{title='Proxy',id='same',alias='find'}}"
        )?);
        assert_eq!(rows(&lua, &st, "find", 1)[0]["alias_match"], "exact");
        assert_eq!(alias_conflicts(&lua, &st, false), json!([]));
        assert!(publish(
            third,
            "return {{title='Distinct',id='other',alias='find'}}"
        )?);
        assert_eq!(rows(&lua, &st, "find", 1)[0]["alias_match"], "ambiguous");
        assert_eq!(alias_conflicts(&lua, &st, false)[0]["alias"], "find");
        option(&st, "search.disabled", json!(["dynamic"]));
        assert!(!publish(third, "return {'Obsolete'}")?);
        Ok(())
    }

    #[test]
    fn browse_redistributes_unused_space_without_starving_small_sources() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        option(&st, "launcher.empty", json!("all"));
        option(&st, "launcher.suggestions", json!(6));
        for (name, count) in [("many", 50), ("none", 0), ("few", 2)] {
            let code = format!("local t={{}} for i=1,{count} do t[i]='{name}'..i end return {{name='{name}', items=t}}");
            register_source(&lua, &st, lua.load(code).eval()?)?;
        }
        let list = rows(&lua, &st, "", 20);
        assert_eq!(list.len(), 20);
        assert_eq!(list[17]["title"], "many18");
        assert_eq!(list[18]["title"], "few1");
        assert_eq!(list[19]["title"], "few2");
        Ok(())
    }

    #[test]
    fn small_limits_keep_local_matches_and_fill_spare_slots() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        register_source(
            &lua,
            &st,
            lua.load("return {name='web',fallback=true,query=function() end}")
                .eval()?,
        )?;
        for count in [0, 1, 3, 12] {
            let code = format!("local items={{}} for i=1,{count} do items[i]='Local '..i end return {{name='local', items=items}}");
            register_source(&lua, &st, lua.load(code).eval()?)?;
            rows(&lua, &st, "local", 1);
            let request = st.sources.borrow()[0].dynamic[0].request;
            let uid = st.sources.borrow()[0].uid;
            let links = lua.load("return {'Web one', 'Web two'}").eval()?;
            assert!(crate::engine::set_dynamic(
                &lua,
                &st,
                uid,
                Client::Ui,
                request,
                Some(links)
            ));
            for limit in [1, 2, 3, 12] {
                let list = rows(&lua, &st, "local", limit);
                assert_eq!(list.len(), limit.min(count + 2));
                assert!(list
                    .iter()
                    .take(count.min(3))
                    .all(|r| r["title"].as_str().unwrap().starts_with("Local")));
            }
        }
        Ok(())
    }

    #[test]
    fn equivalent_titles_match_and_highlight_the_same_graphemes() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        register_source(
            &lua,
            &st,
            lua.load("return {name='accent',items={'Café','Cafe','Cafe\u{301}','Calendar'}}")
                .eval()?,
        )?;
        let list = rows(&lua, &st, "café", 10);
        assert_eq!(list, rows(&lua, &st, "cafe\u{301}", 10));
        for row in list.iter().take(3) {
            assert_eq!(row["hl"], json!([0, 1, 2, 3]));
        }
        Ok(())
    }

    #[test]
    fn empty_query_rebuilds_after_an_inactive_source_is_removed() -> mlua::Result<()> {
        let lua = Lua::new();
        let st = state();
        option(&st, "launcher.empty", json!("all"));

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
