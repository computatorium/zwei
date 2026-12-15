use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Default, Serialize, Deserialize, Clone)]
pub struct Entry {
    pub n: u32,
    pub t: u64,
}

#[derive(Clone, Default, Serialize, Deserialize)]
struct History {
    #[serde(default)]
    pub items: HashMap<String, Entry>,
    #[serde(default)]
    pub learned: HashMap<String, HashMap<String, u32>>,
}

#[derive(Default)]
pub struct Frecency {
    history: Arc<History>,
    path: PathBuf,
    now: u64,
    dirty: bool,
    failed: Arc<AtomicBool>,
    pub read_error: Option<String>,
    /// Bumped whenever a score can change other than by time passing.
    pub gen: u64,
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

const DAY: u64 = 86_400;
const MAX_QUERY_BYTES: usize = 32;
const MAX_ITEMS: usize = 4096;
const MAX_QUERIES: usize = 4000;
const MAX_PICKS: usize = 8;

fn trim<V, K: Ord>(map: &mut HashMap<String, V>, keep: usize, rank: impl Fn(&V) -> K) {
    if map.len() <= keep {
        return;
    }
    let mut rows: Vec<_> = map.drain().map(|(id, v)| (rank(&v), id, v)).collect();
    rows.select_nth_unstable_by(keep, |a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    map.extend(rows.into_iter().take(keep).map(|(_, id, v)| (id, v)));
    map.shrink_to_fit();
}

pub struct Learned<'a> {
    entries: &'a HashMap<String, u32>,
    total: f32,
    coverage: f32,
}

impl History {
    fn record(&mut self, id: &str, query: &str) {
        let q = query.trim().to_lowercase();
        if (self.items.len() >= MAX_ITEMS && !self.items.contains_key(id))
            || (self.learned.len() >= MAX_QUERIES && !self.learned.contains_key(&q))
        {
            self.prune();
        }
        let e = self.items.entry(id.to_string()).or_default();
        e.n = e.n.saturating_add(1);
        e.t = now();
        if !q.is_empty() && q.len() <= MAX_QUERY_BYTES {
            let entries = self.learned.entry(q).or_default();
            let count = entries.entry(id.to_string()).or_default();
            *count = count.saturating_add(1);
            if entries.len() > MAX_PICKS {
                let victim = entries
                    .iter()
                    .filter(|(k, _)| *k != id)
                    .min_by_key(|(k, n)| (*n, self.items[*k].t, *k))
                    .map(|(k, _)| k.clone());
                if let Some(k) = victim {
                    entries.remove(&k);
                }
            }
        }
    }

    fn prune(&mut self) {
        // Leave room for a run of new picks before scanning history again.
        if self.items.len() >= MAX_ITEMS {
            trim(&mut self.items, MAX_ITEMS * 7 / 8, |e| (e.t, e.n));
        }
        self.learned.retain(|q, picks| {
            picks.retain(|id, n| *n > 0 && self.items.contains_key(id));
            trim(picks, MAX_PICKS, |n| *n);
            !picks.is_empty() && q.len() <= MAX_QUERY_BYTES
        });
        if self.learned.len() >= MAX_QUERIES {
            trim(&mut self.learned, MAX_QUERIES * 7 / 8, |picks| {
                let latest = picks.keys().map(|id| self.items[id].t).max().unwrap_or(0);
                let count = picks.values().copied().map(u64::from).sum::<u64>();
                (latest, count)
            });
        }
    }
}

impl Frecency {
    pub fn load(path: PathBuf) -> Frecency {
        let result = match std::fs::read(&path) {
            Ok(b) => match serde_json::from_slice::<History>(&b) {
                Ok(history) => Ok(history),
                Err(_) => std::fs::rename(&path, path.with_extension("json.corrupt"))
                    .map(|_| History::default()),
            },
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(History::default()),
            Err(e) => Err(e),
        };
        let (mut history, read_error) = match result {
            Ok(history) => (history, None),
            Err(e) => (
                History::default(),
                Some(format!(
                    "Cannot read {}. Ranking changes will not be saved: {e}",
                    path.display()
                )),
            ),
        };
        let now = now();
        let cutoff = now.saturating_sub(90 * DAY);
        history.items.retain(|_, e| e.n >= 2 || e.t >= cutoff);
        history.prune();
        Frecency {
            path,
            now,
            history: Arc::new(history),
            read_error,
            ..Default::default()
        }
    }

    /// Current time in minutes, for caches of scores.
    pub fn minute(&self) -> u64 {
        self.now / 60
    }

    pub fn tick(&mut self) {
        self.now = now();
    }

    pub fn record(&mut self, id: &str, query: &str) {
        Arc::make_mut(&mut self.history).record(id, query);
        self.gen += 1;
        self.dirty = true;
    }

    pub fn forget(&mut self, id: &str) -> bool {
        let history = Arc::make_mut(&mut self.history);
        if history.items.remove(id).is_none() {
            return false;
        }
        history.learned.retain(|_, picks| {
            picks.remove(id);
            !picks.is_empty()
        });
        self.gen += 1;
        self.dirty = true;
        true
    }

    pub fn reset(&mut self) -> std::io::Result<()> {
        // A queued flush must not bring the file back.
        crate::writer::sync();
        for path in [&self.path.with_extension("json.corrupt"), &self.path] {
            if let Err(e) = std::fs::remove_file(path) {
                if e.kind() != std::io::ErrorKind::NotFound {
                    return Err(e);
                }
            }
        }
        self.read_error = None;
        self.failed.store(false, Ordering::Release);
        self.history = Arc::default();
        self.dirty = false;
        self.gen += 1;
        Ok(())
    }

    pub fn flush(&mut self) {
        if self.read_error.is_some()
            || self.path.as_os_str().is_empty()
            || (!self.dirty && !self.failed.load(Ordering::Acquire))
        {
            return;
        }
        let path = self.path.clone();
        let failed = self.failed.clone();
        let snapshot = self.history.clone();
        crate::writer::submit(Box::new(move || {
            let result = crate::writer::json(&path, &*snapshot);
            failed.store(result.is_err(), Ordering::Release);
            if let Err(e) = result {
                eprintln!("zwei: could not save usage history: {e}");
            }
        }));
        self.dirty = false;
    }

    /// Called after the writer has drained at shutdown.
    pub fn retry(&mut self) {
        if self.failed.load(Ordering::Acquire) {
            self.flush();
            crate::writer::sync();
        }
    }

    pub fn score(&self, id: &str) -> f32 {
        let Some(e) = self.history.items.get(id) else {
            return 0.0;
        };
        let age = self.now.saturating_sub(e.t);
        let decay = match age {
            a if a < 4 * 3600 => 1.0,
            a if a < DAY => 0.85,
            a if a < 7 * DAY => 0.6,
            a if a < 30 * DAY => 0.4,
            _ => 0.2,
        };
        (12.0 * (1.0 + e.n as f32).ln()).min(45.0) * decay
    }

    /// Bonus tables for every stored query that `text` extends, weighted by how much of it they cover.
    pub fn learned_for(&self, text: &str) -> Vec<Learned<'_>> {
        let q = text.trim().to_lowercase();
        let total = q.chars().count().max(1) as f32;
        let mut out = Vec::new();
        for (i, (end, _)) in q
            .char_indices()
            .map(|(i, c)| (i + c.len_utf8(), c))
            .take_while(|(end, _)| *end <= MAX_QUERY_BYTES)
            .enumerate()
        {
            if let Some(entries) = self.history.learned.get(&q[..end]) {
                let picks = entries.values().copied().map(u64::from).sum::<u64>();
                out.push(Learned {
                    entries,
                    total: picks.max(1) as f32,
                    coverage: (i + 1) as f32 / total,
                });
            }
        }
        out
    }

    pub fn learned_bonus(tables: &[Learned<'_>], id: &str) -> f32 {
        let mut best = 0.0f32;
        for learned in tables {
            if let Some(n) = learned.entries.get(id) {
                let n = *n as f32;
                let share = n / learned.total;
                best = best.max(120.0 * share * (1.0 - 1.0 / (1.0 + n)) * learned.coverage);
            }
        }
        best
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bound_history_and_forget_only_the_chosen_item() {
        let mut f = Frecency::default();
        for n in 0..=MAX_QUERIES {
            let id = n.to_string();
            f.record(&id, &id);
            f.record(&id, &id);
        }
        assert!(f.history.learned.len() <= MAX_QUERIES);
        for n in 0..500 {
            f.record(&format!("new-{n}"), "same");
        }
        assert!(f.history.items.len() <= MAX_ITEMS);
        assert_eq!(f.history.learned["same"].len(), MAX_PICKS);
        assert!(f
            .history
            .learned
            .values()
            .flatten()
            .all(|(id, _)| f.history.items.contains_key(id)));
        f.record("keep", "test");
        f.record("drop", "test");
        f.record("drop", "other");
        let gen = f.gen;
        assert!(f.forget("drop"));
        assert!(!f.forget("drop"));
        assert_eq!(f.gen, gen + 1);
        assert_eq!(f.history.learned["test"].len(), 1);
        assert!(!f.history.learned.contains_key("other"));
        assert_eq!(f.score("drop"), 0.0);
    }

    #[test]
    fn failed_recovery_keeps_existing_file_until_reset() {
        let dir = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
        let path = dir.join("history.json");
        let bad = path.with_extension("json.corrupt");
        std::fs::write(&path, "{invalid").unwrap();
        std::fs::create_dir(&bad).unwrap();
        let mut history = Frecency::load(path.clone());
        assert!(history.read_error.is_some());
        history.record("id", "query");
        history.flush();
        crate::writer::sync();
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "{invalid");
        std::fs::remove_dir(&bad).unwrap();
        std::fs::write(&bad, "old").unwrap();
        history.reset().unwrap();
        assert!(history.read_error.is_none());
        assert!(!path.exists() && !bad.exists());
        std::fs::remove_dir(dir).unwrap();
    }

    #[test]
    fn failed_write_can_retry_without_another_selection() {
        let dir = crate::writer::temp_dir(&std::env::temp_dir()).unwrap();
        let path = dir.join("history");
        let mut history = Frecency::load(path.clone());
        std::fs::create_dir(&path).unwrap();
        history.record("id", "query");
        history.flush();
        crate::writer::sync();
        std::fs::remove_dir(&path).unwrap();
        history.retry();
        assert_eq!(Frecency::load(path.clone()).history.items["id"].n, 1);
        history.record("second", "test");
        history.flush();
        history.forget("id");
        history.flush();
        crate::writer::sync();
        let disk = Frecency::load(path.clone());
        assert!(disk.score("second") > 0.0);
        assert_eq!(disk.score("id"), 0.0);
        history.reset().unwrap();
        history.retry();
        assert!(!path.exists());
        std::fs::remove_dir(dir).unwrap();
    }
}
