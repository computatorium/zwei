use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Default, Serialize, Deserialize, Clone)]
pub struct Entry {
    pub n: u32,
    pub t: u64,
}

#[derive(Default, Serialize, Deserialize)]
pub struct Frecency {
    #[serde(default)]
    pub items: HashMap<String, Entry>,
    #[serde(default)]
    pub learned: HashMap<String, HashMap<String, u32>>,
    #[serde(skip)]
    path: PathBuf,
    #[serde(skip)]
    now: u64,
    #[serde(skip)]
    dirty: bool,
    /// Bumped whenever a score can change other than by time passing.
    #[serde(skip)]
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

pub struct Learned<'a> {
    entries: &'a HashMap<String, u32>,
    total: f32,
    coverage: f32,
}

impl Frecency {
    pub fn load(path: PathBuf) -> Frecency {
        let mut f: Frecency = match std::fs::read(&path) {
            Ok(b) => serde_json::from_slice(&b).unwrap_or_else(|_| {
                let _ = std::fs::rename(&path, path.with_extension("json.corrupt"));
                Frecency::default()
            }),
            Err(_) => Frecency::default(),
        };
        f.path = path;
        f.now = now();
        let cutoff = f.now.saturating_sub(90 * DAY);
        f.items.retain(|_, e| e.n >= 2 || e.t >= cutoff);
        f
    }

    /// Current time in minutes, for caches of scores.
    pub fn minute(&self) -> u64 {
        self.now / 60
    }

    pub fn tick(&mut self) {
        self.now = now();
    }

    pub fn record(&mut self, id: &str, query: &str) {
        let e = self.items.entry(id.to_string()).or_default();
        e.n = e.n.saturating_add(1);
        e.t = now();
        let q = query.trim().to_lowercase();
        if !q.is_empty() && q.len() <= MAX_QUERY_BYTES {
            let count = self
                .learned
                .entry(q)
                .or_default()
                .entry(id.to_string())
                .or_default();
            *count = count.saturating_add(1);
        }
        self.gen += 1;
        if self.learned.len() > 4000 {
            self.learned
                .retain(|_, m| m.values().copied().map(u64::from).sum::<u64>() > 1);
        }
        self.dirty = true;
    }

    pub fn reset(&mut self) -> std::io::Result<()> {
        // A queued flush must not bring the file back.
        crate::writer::sync();
        match std::fs::remove_file(&self.path) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
        self.items.clear();
        self.learned.clear();
        self.dirty = false;
        self.gen += 1;
        Ok(())
    }

    pub fn flush(&mut self) {
        if !self.dirty || self.path.as_os_str().is_empty() {
            return;
        }
        // The fsync runs on the writer thread, off the UI's main thread.
        if let Ok(b) = serde_json::to_vec(self) {
            let path = self.path.clone();
            crate::writer::submit(Box::new(move || {
                let _ = crate::writer::atomic(&path, &b);
            }));
            self.dirty = false;
        }
    }

    pub fn score(&self, id: &str) -> f32 {
        let Some(e) = self.items.get(id) else {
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
            if let Some(entries) = self.learned.get(&q[..end]) {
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
    fn reset_clears_persisted_and_pending_usage() {
        let path =
            std::env::temp_dir().join(format!("zwei-frecency-reset-{}.json", std::process::id()));
        let mut frec = Frecency::load(path.clone());
        frec.record("app:favorites", "favorite");
        frec.flush();
        crate::writer::sync();
        assert!(path.exists());
        frec.record("command:pending", "pending");

        frec.reset().unwrap();
        frec.flush();
        assert!(!path.exists());
        assert!(frec.items.is_empty() && frec.learned.is_empty());

        frec.record("app:later", "later");
        frec.flush();
        crate::writer::sync();
        let reloaded = Frecency::load(path.clone());
        assert_eq!(reloaded.items.len(), 1);
        assert!(reloaded.items.contains_key("app:later"));
        assert!(!reloaded.learned.contains_key("favorite"));
        std::fs::remove_file(path).unwrap();
    }
}
