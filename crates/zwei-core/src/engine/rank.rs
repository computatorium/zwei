//! Pure ranking: no Lua, no I/O.
use super::{Item, Source};
use crate::frecency::{Frecency, Learned};
use crate::state::Client;
use nucleo_matcher::chars::{graphemes, normalize};
use nucleo_matcher::pattern::{Atom, AtomKind, CaseMatching, Normalization};
use nucleo_matcher::{Matcher, Utf32String};
use std::cmp::Ordering;
use std::collections::hash_map::Entry;
use std::collections::{HashMap, HashSet};

/// Ranking knobs, from the `search.*` options.
#[derive(Clone)]
pub struct Tuning {
    pub substring: bool,
    pub case: String,
    pub strictness: f32,
    pub frecency: f32,
    pub prefix: f32,
    pub exact: f32,
    pub alias: f32,
    pub keywords: f32,
    pub fallbacks: usize,
}

impl Default for Tuning {
    fn default() -> Tuning {
        Tuning {
            substring: false,
            case: "ignore".into(),
            strictness: 0.0,
            frecency: 1.0,
            prefix: 10.0,
            exact: 45.0,
            alias: 400.0,
            keywords: 0.7,
            fallbacks: 4,
        }
    }
}

/// Match quality for a one-letter typo: below most real matches, above nothing.
const TYPO: f32 = 0.6;

pub(super) fn weight(w: f64) -> Option<f32> {
    let w = w as f32;
    (w * 100.0).is_finite().then_some(w)
}

pub struct Pattern {
    atoms: Vec<Atom>,
    ideal: f32,
    pub(super) lower: String,
    words: Vec<String>,
    keywords: f32,
    strictness: f32,
    typos: bool,
}

#[derive(Clone, Copy, PartialEq)]
enum AliasMatch {
    None,
    Prefix,
    Exact,
}

impl Pattern {
    pub fn tuned(text: &str, t: &Tuning) -> Option<Pattern> {
        let case = match t.case.as_str() {
            "smart" => CaseMatching::Smart,
            "respect" => CaseMatching::Respect,
            _ => CaseMatching::Ignore,
        };
        let kind = if t.substring {
            AtomKind::Substring
        } else {
            AtomKind::Fuzzy
        };
        let mut ideal = 0.0;
        let atoms: Vec<Atom> = text
            .split_whitespace()
            .map(|w| {
                let normalized;
                let word = if w.is_ascii() {
                    w
                } else {
                    normalized = graphemes(w).map(normalize).collect::<String>();
                    normalized.as_str()
                };
                let atom = Atom::new(word, case, Normalization::Smart, kind, false);
                ideal += 26.0 * atom.needle_text().len() as f32 + 18.0;
                atom
            })
            .collect();
        let lower = super::alias_key(text);
        let typos = !t.substring
            && t.strictness <= TYPO
            && match case {
                CaseMatching::Respect => false,
                CaseMatching::Smart => !text.chars().any(char::is_uppercase),
                _ => true,
            };
        (!atoms.is_empty()).then_some(Pattern {
            atoms,
            ideal,
            words: words(&lower).map(String::from).collect(),
            lower,
            keywords: t.keywords,
            strictness: t.strictness,
            typos,
        })
    }

    fn alias_match(&self, item: &Item) -> AliasMatch {
        let mut matched = AliasMatch::None;
        for alias in &item.aliases {
            if alias.as_ref() == self.lower {
                return AliasMatch::Exact;
            }
            if alias.starts_with(&self.lower) {
                matched = AliasMatch::Prefix;
            }
        }
        matched
    }

    fn quality(&self, item: &Item, m: &mut Matcher, alias: AliasMatch) -> Option<f32> {
        if alias == AliasMatch::Exact {
            return Some(1.0);
        }
        let text = self.text_quality(item, m);
        let q = if alias == AliasMatch::Prefix {
            text.unwrap_or_default().max(0.85)
        } else {
            text?
        };
        (q >= self.strictness).then_some(q)
    }

    /// Each word may match the title or the keywords.
    fn text_quality(&self, item: &Item, m: &mut Matcher) -> Option<f32> {
        let mut total = 0.0;
        for atom in &self.atoms {
            let a = atom.score(item.title.slice(..), m).map(f32::from);
            let b = item
                .extra
                .as_ref()
                .and_then(|e| atom.score(e.slice(..), m))
                .map(|v| f32::from(v) * self.keywords);
            total += match (a, b) {
                (Some(a), Some(b)) => a.max(b),
                (Some(a), None) => a,
                (None, Some(b)) => b,
                (None, None) => return None,
            };
        }
        Some((total / self.ideal).min(1.0))
    }

    pub fn indices(&self, item: &Item, m: &mut Matcher, out: &mut Vec<u32>) {
        out.clear();
        for atom in &self.atoms {
            atom.indices(item.title.slice(..), m, out);
        }
        out.sort_unstable();
        out.dedup();
    }

    fn exact(&self, item: &Item) -> bool {
        match &item.title {
            Utf32String::Ascii(s) => s.eq_ignore_ascii_case(&self.lower),
            Utf32String::Unicode(_) => item
                .display
                .as_deref()
                .is_some_and(|s| s.to_lowercase() == self.lower),
        }
    }

    /// The whole text names this item outright: an exact alias, or its words start the title's words in order.
    pub fn strong(&self, item: &Item) -> bool {
        !item.disabled
            && (self.alias_match(item) == AliasMatch::Exact
                || word_match(&self.words, &title(item), true))
    }

    /// One word typed with an initial per title word, such as "fm" for Find My.
    fn initials(&self, title: &str) -> bool {
        let [w] = self.words.as_slice() else {
            return false;
        };
        let mut chars = w.chars();
        let mut words = words(title);
        w.chars().nth(1).is_some()
            && chars.all(|c| {
                words
                    .next()
                    .is_some_and(|w| lower_chars(w).next() == Some(c))
            })
    }

    /// A single word of four or more letters one edit away from a title word or its start, first letter kept.
    fn typo(&self, item: &Item) -> bool {
        if !self.typos {
            return false;
        }
        let [w] = self.words.as_slice() else {
            return false;
        };
        let w = w.as_bytes();
        w.len() >= 4
            && w.is_ascii()
            && words(&title(item)).any(|t| {
                let matches = |t: &[u8]| {
                    t.first().is_some_and(|c| c.eq_ignore_ascii_case(&w[0]))
                        && (w.len() - 1..=w.len() + 1).any(|n| t.len() >= n && near(w, &t[..n]))
                };
                if t.is_ascii() {
                    matches(t.as_bytes())
                } else {
                    matches(lower_chars(t).collect::<String>().as_bytes())
                }
            })
    }

    fn prefix(&self, item: &Item) -> bool {
        match &item.title {
            Utf32String::Ascii(s) => s
                .get(..self.lower.len())
                .is_some_and(|prefix| prefix.eq_ignore_ascii_case(&self.lower)),
            Utf32String::Unicode(_) => item
                .display
                .as_deref()
                .is_some_and(|s| s.to_lowercase().starts_with(&self.lower)),
        }
    }
}

fn title(item: &Item) -> std::borrow::Cow<'_, str> {
    match (&item.title, item.display.as_deref()) {
        (Utf32String::Ascii(s), _) => std::borrow::Cow::Borrowed(s),
        (_, Some(d)) => std::borrow::Cow::Borrowed(d),
        (t, None) => std::borrow::Cow::Owned(t.to_string()),
    }
}

fn lower_chars(s: &str) -> impl Iterator<Item = char> + '_ {
    s.chars().flat_map(char::to_lowercase)
}

/// Split at punctuation and at a capital following a lowercase letter.
fn words(mut s: &str) -> impl Iterator<Item = &str> {
    std::iter::from_fn(move || {
        s = s.trim_start_matches(|c: char| !c.is_alphanumeric());
        let mut chars = s.char_indices();
        let (_, mut prev) = chars.next()?;
        for (i, c) in chars {
            if !c.is_alphanumeric() || (prev.is_lowercase() && c.is_uppercase()) {
                let (word, rest) = s.split_at(i);
                s = rest;
                return Some(word);
            }
            prev = c;
        }
        Some(std::mem::take(&mut s))
    })
}

/// Each query word starts a later title word; `anchored` pins the first to the title's first word.
fn word_match(q: &[String], title: &str, anchored: bool) -> bool {
    let mut words = words(title);
    for (n, w) in q.iter().enumerate() {
        loop {
            let Some(tw) = words.next() else { return false };
            let matches = if tw.is_ascii() {
                tw.as_bytes()
                    .get(..w.len())
                    .is_some_and(|prefix| prefix.eq_ignore_ascii_case(w.as_bytes()))
            } else {
                let mut lower = lower_chars(tw);
                w.chars().all(|c| lower.next() == Some(c))
            };
            if matches {
                break;
            }
            if anchored && n == 0 {
                return false;
            }
        }
    }
    !q.is_empty()
}

/// At most one substitution, insertion, deletion or swap of neighbours apart.
fn near(a: &[u8], b: &[u8]) -> bool {
    let (a, b) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    if b.len() - a.len() > 1 {
        return false;
    }
    let p = a
        .iter()
        .zip(b)
        .take_while(|(x, y)| x.eq_ignore_ascii_case(y))
        .count();
    if p == a.len() {
        return true;
    }
    let eq = |x: &[u8], y: &[u8]| x.eq_ignore_ascii_case(y);
    if a.len() < b.len() {
        return eq(&a[p..], &b[p + 1..]);
    }
    eq(&a[p + 1..], &b[p + 1..])
        || (p + 1 < a.len()
            && a[p].eq_ignore_ascii_case(&b[p + 1])
            && a[p + 1].eq_ignore_ascii_case(&b[p])
            && eq(&a[p + 2..], &b[p + 2..]))
}

#[derive(Clone, Copy, PartialEq)]
pub enum Section {
    None,
    Suggested,
    Source,
    Fallback,
}

#[derive(Clone, Copy)]
pub struct Hit {
    pub score: f32,
    pub src: u32,
    pub idx: u32,
    pub dynamic: bool,
    pub section: Section,
    pub(super) order: u32,
    disabled: bool,
}

impl Hit {
    fn identity(&self) -> (u32, u32, bool) {
        (self.src, self.idx, self.dynamic)
    }
}

fn top(hits: &mut Vec<Hit>, n: usize, compare: &impl Fn(&Hit, &Hit) -> Ordering) {
    if hits.len() > n {
        hits.select_nth_unstable_by(n, compare);
        hits.truncate(n);
    }
    hits.sort_unstable_by(compare);
}

/// Everything a rooted empty-query ranking depends on.
#[derive(PartialEq)]
pub struct EmptyKey {
    pub client: usize,
    pub limit: usize,
    pub suggestions: usize,
    pub browse: bool,
    pub frecency: (u64, u64),
    /// Per active source: vector position, uid, static load time and dynamic revision.
    pub sources: Vec<(usize, u64, Option<std::time::Instant>, u64)>,
}

pub type Cached = (EmptyKey, Vec<Hit>, usize);

pub struct Scope<'a> {
    pub pattern: Option<&'a Pattern>,
    pub rooted: bool,
    pub learned: &'a [Learned<'a>],
    pub suggestions: usize,
    pub limit: usize,
    pub browse: bool,
    pub tune: &'a Tuning,
    /// Per-source weight overrides, indexed like `sources`.
    pub weights: &'a [Option<f32>],
    pub priorities: &'a [usize],
    pub reserves: &'a [usize],
    pub client: Client,
}

pub fn rank(
    sources: &[Source],
    active: &[usize],
    scope: &Scope,
    frec: &Frecency,
    m: &mut Matcher,
) -> (Vec<Hit>, usize) {
    let mut hits: Vec<Hit> = Vec::with_capacity(256);
    let slot = scope.client as usize;
    for (order, &si) in active.iter().enumerate() {
        let s = &sources[si];
        let weight = scope.weights.get(si).copied().flatten().unwrap_or(s.weight);
        let t = scope.tune;
        let rooted = scope.rooted;
        for (ii, it) in s.items.iter().enumerate() {
            if it.title.is_empty() {
                continue;
            }
            let (score, section) = match scope.pattern {
                Some(p) => {
                    let alias = p.alias_match(it);
                    let (q, typo) = match p.quality(it, m, alias) {
                        Some(q) => (q, false),
                        None if p.typo(it) => (TYPO, true),
                        None => continue,
                    };
                    let title = title(it);
                    let shape = if typo || word_match(&p.words, &title, false) || p.initials(&title)
                    {
                        t.prefix
                    } else {
                        0.0
                    };
                    let usage = if s.frecency && !it.disabled {
                        (frec.score(&it.id) + Frecency::learned_bonus(scope.learned, &it.id))
                            * t.frecency
                    } else {
                        0.0
                    };
                    let mut sc = q * (100.0 * weight + usage)
                        + it.boost
                        + if t.exact != 0.0 && p.exact(it) {
                            t.exact
                        } else {
                            0.0
                        }
                        + if t.prefix > 0.0 && p.prefix(it) {
                            t.prefix
                        } else {
                            0.0
                        }
                        + shape
                        + if alias == AliasMatch::Exact {
                            t.alias
                        } else {
                            0.0
                        };
                    if it.disabled {
                        sc -= 40.0;
                    }
                    (sc, Section::None)
                }
                None => {
                    let used = if rooted && s.frecency && !it.disabled {
                        frec.score(&it.id)
                    } else {
                        0.0
                    };
                    if used > 0.0 {
                        (1.0e6 + used, Section::Suggested)
                    } else {
                        (
                            0.0,
                            if rooted {
                                Section::Source
                            } else {
                                Section::None
                            },
                        )
                    }
                }
            };
            hits.push(Hit {
                score,
                src: si as u32,
                idx: ii as u32,
                dynamic: false,
                section,
                order: order as u32,
                disabled: it.disabled,
            });
        }
        for (ii, it) in s.dynamic[slot].items.iter().enumerate() {
            if it.title.is_empty() {
                continue;
            }
            let score = if s.fallback {
                0.0
            } else if scope.pattern.is_none() || !rooted {
                it.boost - ii as f32
            } else {
                70.0 * weight + it.boost - ii as f32 * 0.01
            };
            let section = if s.fallback {
                Section::Fallback
            } else {
                Section::None
            };
            hits.push(Hit {
                score,
                src: si as u32,
                idx: ii as u32,
                dynamic: true,
                section,
                order: order as u32,
                disabled: it.disabled,
            });
        }
    }
    let empty = scope.pattern.is_none();
    let priority = |h: &Hit| {
        scope
            .priorities
            .get(h.src as usize)
            .copied()
            .unwrap_or(usize::MAX)
    };
    let group = |h: &Hit| match h.section {
        Section::Suggested => 0,
        Section::Fallback => 3,
        _ if h.disabled && !empty => 2,
        _ => 1,
    };
    let by_score = |a: &Hit, b: &Hit| {
        let compare = group(a).cmp(&group(b));
        if compare.is_ne() {
            return compare;
        }
        let source_first = (empty || !scope.rooted) && a.section != Section::Suggested;
        let prioritized = !empty && scope.rooted && a.section != Section::Fallback;
        (if source_first {
            a.order.cmp(&b.order)
        } else {
            std::cmp::Ordering::Equal
        })
        .then_with(|| {
            if prioritized {
                priority(a).cmp(&priority(b))
            } else {
                std::cmp::Ordering::Equal
            }
        })
        .then_with(|| b.score.total_cmp(&a.score))
        .then(a.order.cmp(&b.order))
        .then(a.idx.cmp(&b.idx))
        .then(a.dynamic.cmp(&b.dynamic))
    };
    let key = |h: &Hit| {
        let s = &sources[h.src as usize];
        let it = if h.dynamic {
            &s.dynamic[slot].items[h.idx as usize]
        } else {
            &s.items[h.idx as usize]
        };
        it.key.as_deref()
    };
    let mut winners = HashMap::<&str, usize>::new();
    for i in 0..hits.len() {
        let Some(k) = key(&hits[i]) else { continue };
        let discarded = match winners.entry(k) {
            Entry::Vacant(slot) => {
                slot.insert(i);
                continue;
            }
            Entry::Occupied(mut slot) if by_score(&hits[i], &hits[*slot.get()]).is_lt() => {
                slot.insert(i)
            }
            Entry::Occupied(_) => i,
        };
        hits[discarded].src = u32::MAX;
    }
    hits.retain(|hit| hit.src != u32::MAX);
    let total = hits.len();
    if scope.rooted && empty && !scope.browse {
        hits.retain(|h| h.section == Section::Suggested);
        top(&mut hits, scope.limit.min(scope.suggestions), &by_score);
    } else if scope.rooted && empty {
        hits.sort_unstable_by(by_score);
        let mut suggested = 0;
        let mut per_source: HashMap<u32, usize> = HashMap::new();
        let cap = (scope.limit.saturating_sub(scope.suggestions) / active.len().max(1)).max(4);
        hits.retain_mut(|h| {
            if h.section == Section::Suggested {
                suggested += 1;
                if suggested <= scope.suggestions {
                    return true;
                }
                h.section = Section::Source;
                h.score = 0.0;
            }
            let n = per_source.entry(h.src).or_default();
            *n += 1;
            *n <= cap
        });
        top(&mut hits, scope.limit, &by_score);
    } else {
        let mut fallbacks = Vec::new();
        hits.retain(|h| {
            if h.section != Section::Fallback {
                return true;
            }
            fallbacks.push(*h);
            false
        });
        top(&mut fallbacks, scope.tune.fallbacks, &by_score);
        let keep = scope.limit.saturating_sub(fallbacks.len()).max(1);
        let mut reserved = HashMap::<u32, Vec<Hit>>::new();
        if hits.len() > keep && keep > 1 && scope.reserves.iter().any(|&n| n != 0) {
            for hit in &hits {
                if !hit.disabled && scope.reserves[hit.src as usize] > 0 {
                    reserved.entry(hit.src).or_default().push(*hit);
                }
            }
        }
        top(&mut hits, keep, &by_score);
        if !reserved.is_empty() {
            let first = hits[0].identity();
            let mut required = Vec::new();
            for (src, mut candidates) in reserved {
                top(
                    &mut candidates,
                    scope.reserves[src as usize].min(keep),
                    &by_score,
                );
                required.extend(candidates.into_iter().filter(|h| h.identity() != first));
            }
            top(&mut required, keep - 1, &by_score);
            let ids: HashSet<_> = required.iter().map(Hit::identity).collect();
            hits.retain(|h| !ids.contains(&h.identity()));
            hits.truncate(keep - required.len());
            hits.extend(required);
            hits.sort_unstable_by(by_score);
        }
        hits.extend(fallbacks);
        hits.truncate(scope.limit);
    }
    (hits, total)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn typo_fallback_respects_matching_options() {
        let item = Item {
            title: Utf32String::from("Safari"),
            ..Default::default()
        };
        let mut config = Tuning::default();
        let matches = |q, t: &Tuning| {
            let p = Pattern::tuned(q, t).unwrap();
            p.quality(&item, &mut crate::state::new_matcher(), AliasMatch::None)
                .is_some()
                || p.typo(&item)
        };
        assert!(matches("safrai", &config));
        config.substring = true;
        assert!(!matches("safrai", &config));
        assert!(matches("safa", &config));

        config.substring = false;
        config.case = "respect".into();
        assert!(!matches("safari", &config));
        assert!(matches("Safari", &config));

        config.case = "smart".into();
        assert!(!matches("SAfari", &config));
        assert!(matches("safrai", &config));
    }

    #[test]
    fn word_shapes_keep_camel_case_and_unicode_boundaries() {
        let config = Tuning::default();
        let p = Pattern::tuned("find my", &config).unwrap();
        assert!(word_match(&p.words, "FindMy", true));
        assert!(word_match(&p.words, "My Find My", false));
        assert!(!word_match(&p.words, "My Find My", true));

        let p = Pattern::tuned("ém", &config).unwrap();
        assert!(p.initials("Écran Miroir"));
        assert!(!p.initials("Écran"));
        assert!(word_match(&p.words, "Émission", true));
    }
}
