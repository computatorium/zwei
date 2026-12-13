//! In-memory file index: a compact tree of names built by a background scan,
//! searched with a character-mask prefilter and parallel fuzzy matching.
use nucleo_matcher::chars::{graphemes, normalize, to_lower_case};
use nucleo_matcher::pattern::{Atom, AtomKind, CaseMatching, Normalization};
use nucleo_matcher::{Config, Matcher, Utf32Str};
use std::cmp::Reverse;
use std::collections::{BinaryHeap, HashSet};
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::SystemTime;

const NONE: u32 = u32::MAX;

const MASK: u64 = (1 << 39) - 1;

/// 16 bytes: name offset, parent, and the character mask packed with the
/// dir flag, depth and name length.
#[derive(Clone, Copy, PartialEq)]
struct Entry {
    name: u32,
    parent: u32,
    bits: u64,
}

impl Entry {
    fn new(name: u32, len: u16, dir: bool, depth: u8, parent: u32, mask: u64) -> Entry {
        let bits = (mask & MASK) | (dir as u64) << 39 | (depth as u64) << 40 | (len as u64) << 48;
        Entry { name, parent, bits }
    }

    fn len(&self) -> u16 {
        (self.bits >> 48) as u16
    }

    fn dir(&self) -> bool {
        self.bits >> 39 & 1 == 1
    }

    fn depth(&self) -> u8 {
        (self.bits >> 40) as u8
    }

    fn mask(&self) -> u64 {
        self.bits & MASK
    }
}

#[derive(Default, PartialEq)]
struct Tree {
    names: String,
    entries: Vec<Entry>,
    roots: Vec<String>,
}

#[derive(Clone, PartialEq, Hash)]
pub struct Options {
    pub roots: Vec<PathBuf>,
    pub skip: Vec<String>,
    pub hidden: bool,
    pub limit: usize,
    pub depth: u8,
}

#[derive(Default)]
pub struct Index {
    tree: RwLock<Arc<Tree>>,
    /// Shared with searches, which take a cheap snapshot; writers copy on write.
    recent: Mutex<Arc<recents::Recent>>,
    scanning: AtomicBool,
    count: AtomicUsize,
    built: Mutex<Option<SystemTime>>,
    opts: Mutex<Option<(Options, Arc<Rules>)>>,
    latest: [AtomicU64; 2],
    gen: AtomicU64,
    snapshot_loaded: AtomicBool,
    snapshot: PathBuf,
    on_publish: Option<Box<dyn Fn() + Send + Sync>>,
}

pub struct Hit {
    pub path: String,
    pub name: String,
    pub dir: bool,
    pub score: u32,
}

type Candidate = Reverse<(u32, Reverse<u32>)>;

fn mask_of(s: &[u8]) -> u64 {
    let mut m = 0u64;
    for &b in s {
        let c = b.to_ascii_lowercase();
        let bit = match c {
            b'a'..=b'z' => c - b'a',
            b'0'..=b'9' => 26 + c - b'0',
            b'.' => 36,
            b'-' | b'_' | b' ' => 37,
            0x80.. => 38,
            _ => continue,
        };
        m |= 1 << bit;
    }
    m
}

fn filename_bonus(name: &str, lower: &str) -> u32 {
    let normalized;
    let name = if name.is_ascii() || lower.is_ascii() {
        name
    } else {
        normalized = name.to_lowercase();
        &normalized
    };
    let stem = &name[..name.rfind('.').filter(|&i| i > 0).unwrap_or(name.len())];
    if name.eq_ignore_ascii_case(lower) {
        240
    } else if stem.eq_ignore_ascii_case(lower) {
        200
    } else if name
        .get(..lower.len())
        .is_some_and(|s| s.eq_ignore_ascii_case(lower))
    {
        120
    } else {
        0
    }
}

fn word_separator(c: char) -> bool {
    matches!(c, '-' | '_' | '\u{2010}'..='\u{2015}') || c.is_whitespace()
}

fn word_alignment(name: &str, words: &[&str]) -> Option<(bool, bool)> {
    let mut parts = name
        .split(|c| c == '.' || word_separator(c))
        .filter(|part| !part.is_empty());
    let mut whole = true;
    for word in words {
        let part = parts.next()?;
        if part.is_ascii() && word.is_ascii() {
            if !part.get(..word.len())?.eq_ignore_ascii_case(word) {
                return None;
            }
            whole &= part.len() == word.len();
        } else {
            let fold = |c| to_lower_case(normalize(c));
            let mut haystack = graphemes(part).map(fold);
            for needle in graphemes(word).map(fold) {
                if haystack.next() != Some(needle) {
                    return None;
                }
            }
            whole &= haystack.next().is_none();
        }
    }
    Some((whole, parts.next().is_none()))
}

fn aligned_bonus(name: &str, lower: &str, words: &[&str]) -> u32 {
    let bonus = filename_bonus(name, lower);
    if words.len() < 2 || bonus == 240 {
        return bonus;
    }
    let aligned = word_alignment(name, words);
    if aligned == Some((true, true)) {
        return 225;
    }
    if let Some(dot) = name.rfind('.').filter(|&i| i > 0) {
        match word_alignment(&name[..dot], words) {
            Some((true, true)) => return bonus.max(185),
            Some((false, true)) => return bonus.max(160),
            _ => {}
        }
    }
    match aligned {
        Some((false, true)) => bonus.max(160),
        Some(_) => bonus.max(120),
        None => bonus,
    }
}

fn filename<'a>(
    name: &'a str,
    chars: &'a mut Vec<char>,
    bytes: &'a mut Vec<u8>,
    join: bool,
) -> Utf32Str<'a> {
    if name.is_ascii() {
        if join {
            bytes.clear();
            bytes.extend(
                name.bytes()
                    .filter(|b| !matches!(b, b'-' | b'_') && !b.is_ascii_whitespace()),
            );
            return Utf32Str::Ascii(bytes);
        }
        Utf32Str::Ascii(name.as_bytes())
    } else {
        chars.clear();
        chars.extend(graphemes(name).filter(|&c| !join || !word_separator(c)));
        Utf32Str::Unicode(chars)
    }
}

impl Tree {
    fn name(&self, e: &Entry) -> &str {
        &self.names[e.name as usize..e.name as usize + e.len() as usize]
    }

    fn has_named_ancestor(&self, mut i: u32, names: &std::collections::HashSet<&str>) -> bool {
        while i != NONE {
            let e = &self.entries[i as usize];
            let name = self.name(e);
            if e.parent == NONE {
                return name.rsplit('/').any(|part| names.contains(part));
            }
            if names.contains(name) {
                return true;
            }
            i = e.parent;
        }
        false
    }

    fn path(&self, mut i: u32) -> String {
        let mut parts = Vec::new();
        while i != NONE {
            let e = &self.entries[i as usize];
            parts.push(self.name(e));
            i = e.parent;
        }
        let mut out = String::new();
        for p in parts.iter().rev() {
            if !out.is_empty() && !out.ends_with('/') {
                out.push('/');
            }
            out.push_str(p);
        }
        out
    }
}

struct Rules {
    names: HashSet<String>,
    paths: Vec<PathBuf>,
    roots: Vec<(PathBuf, PathBuf)>,
    hidden: bool,
    depth: u8,
    limit: usize,
}

impl Rules {
    fn new(opts: &Options) -> Rules {
        let mut names = HashSet::new();
        let mut paths = Vec::new();
        for s in &opts.skip {
            if s == "~" || s.starts_with("~/") || s.starts_with('/') {
                let path = crate::paths::expand(s);
                if let Ok(real) = path.canonicalize() {
                    if real != path {
                        paths.push(real);
                    }
                }
                paths.push(path);
            } else {
                names.insert(s.clone());
            }
        }
        let roots: Vec<_> = opts
            .roots
            .iter()
            .map(|root| {
                let real = root.canonicalize().unwrap_or_else(|_| root.clone());
                (root.clone(), real)
            })
            .collect();
        let mut skips = Vec::new();
        for (root, real) in &roots {
            for path in &paths {
                if real.starts_with(path) {
                    skips.push(root.clone());
                } else if let Ok(relative) = path.strip_prefix(real) {
                    skips.push(root.join(relative));
                }
            }
        }
        paths.extend(skips);
        Rules {
            names,
            paths,
            roots,
            hidden: opts.hidden,
            depth: opts.depth,
            limit: opts.limit,
        }
    }

    fn skip_name(&self, name: &str) -> bool {
        (!self.hidden && name.starts_with('.')) || self.names.contains(name)
    }

    fn skip_path(&self, path: &Path) -> bool {
        self.paths.iter().any(|p| path.starts_with(p))
    }

    fn affected<'a>(&'a self, event: &'a Path) -> impl Iterator<Item = (PathBuf, bool)> + 'a {
        self.roots.iter().filter_map(move |(root, real)| {
            let relative = event
                .strip_prefix(root)
                .or_else(|_| event.strip_prefix(real))
                .ok()?;
            if self.skip_path(root) {
                return None;
            }
            if relative.as_os_str().is_empty() {
                return Some((root.clone(), true));
            }
            let depth = relative.components().count();
            if depth > usize::from(self.depth) + 1
                || !relative.components().enumerate().all(|(i, part)| {
                    matches!(part, Component::Normal(name) if name.to_str().is_some_and(|name| {
                        !self.skip_name(name) && (i + 1 == depth || !bundle(name))
                    }))
                })
            {
                return None;
            }
            let path = root.join(relative);
            (!self.skip_path(&path)).then_some((path, false))
        })
    }
}

pub(crate) fn bundle(name: &str) -> bool {
    name.rsplit_once('.').is_some_and(|(_, ext)| {
        [
            "app",
            "bundle",
            "framework",
            "photoslibrary",
            "xcodeproj",
            "pkg",
        ]
        .iter()
        .any(|b| ext.eq_ignore_ascii_case(b))
    })
}

/// Folder filter for `folder/needle` queries, lowercase with a trailing `/`.
enum Scope {
    Absolute(String),
    Relative(String),
}

impl Scope {
    fn split(query: &str) -> Option<(Option<Self>, &str)> {
        let Some((folder, needle)) = query.rsplit_once('/') else {
            return Some((None, query));
        };
        let mut dir = PathBuf::new();
        for part in Path::new(folder).components() {
            match part {
                Component::ParentDir => return None,
                Component::Normal(name) => dir.push(name),
                _ => {}
            }
        }
        let abs = |p: PathBuf| {
            let s = p.to_string_lossy().to_lowercase();
            Self::Absolute(format!("{}/", s.trim_end_matches('/')))
        };
        let scope = if folder.is_empty() || folder.starts_with('/') {
            Some(abs(Path::new("/").join(dir)))
        } else if folder == "~" || folder.starts_with("~/") {
            Some(abs(crate::paths::expand(&dir.to_string_lossy())))
        } else if dir.as_os_str().is_empty() {
            None
        } else {
            Some(Self::Relative(format!(
                "/{}/",
                dir.to_string_lossy().to_lowercase()
            )))
        };
        Some((scope, needle))
    }

    fn matches(&self, parent: &str) -> bool {
        let p = format!("{}/", parent.to_lowercase());
        match self {
            Self::Absolute(dir) => p.starts_with(dir),
            Self::Relative(scope) => p.contains(scope),
        }
    }
}

mod recents {
    use std::collections::HashMap;
    use std::path::PathBuf;

    #[derive(Clone, Default)]
    pub struct Recent {
        pub order: Vec<PathBuf>,
        pub present: HashMap<PathBuf, bool>,
        pub evicted_deletion: bool,
        pub version: u64,
    }

    impl Recent {
        pub fn put(&mut self, p: PathBuf, exists: bool) {
            self.version += 1;
            if self.present.insert(p.clone(), exists).is_none() {
                self.order.push(p);
            }
            if self.order.len() > 5000 {
                let drop: Vec<PathBuf> = self.order.drain(..1000).collect();
                for d in drop {
                    self.evicted_deletion |= self.present.remove(&d) == Some(false);
                }
            }
        }

        pub fn clear(&mut self) {
            self.order.clear();
            self.present.clear();
            self.evicted_deletion = false;
        }
    }
}

/// Children of one directory; `sub` is the chunk holding a child's own
/// children when it was descended into.
#[derive(Default)]
struct Chunk {
    names: String,
    kids: Vec<Entry>,
}

struct Work {
    queue: Vec<(PathBuf, u32, u8)>,
    active: usize,
}

fn read(
    rules: &Rules,
    dir: &std::path::Path,
    depth: u8,
    ids: &AtomicU32,
    more: &mut Vec<(PathBuf, u32, u8)>,
    found: &AtomicUsize,
    stop: &(dyn Fn() -> bool + Sync),
) -> Chunk {
    let limit = rules.limit;
    let mut c = Chunk::default();
    let Ok(rd) = std::fs::read_dir(dir) else {
        return c;
    };
    for e in rd.flatten() {
        if found.load(Ordering::Relaxed) >= limit || stop() {
            break;
        }
        let name = e.file_name();
        let Some(name) = name.to_str() else { continue };
        if rules.skip_name(name) || (!rules.paths.is_empty() && rules.skip_path(&e.path())) {
            continue;
        }
        let Ok(ft) = e.file_type() else { continue };
        if ft.is_symlink() {
            continue;
        }
        if found.fetch_add(1, Ordering::Relaxed) >= limit {
            break;
        }
        let is_dir = ft.is_dir();
        let mut sub = NONE;
        if is_dir && !bundle(name) && depth < rules.depth {
            sub = ids.fetch_add(1, Ordering::Relaxed);
            more.push((e.path(), sub, depth + 1));
        }
        let Ok(len) = u16::try_from(name.len()) else {
            continue;
        };
        c.names.push_str(name);
        c.kids
            .push(Entry::new(0, len, is_dir, 0, sub, mask_of(name.as_bytes())));
    }
    c
}

/// Walk the roots on a few threads, then lay the chunks out as one tree.
fn scan(rules: &Rules, stop: &(dyn Fn() -> bool + Sync)) -> Tree {
    let mut t = Tree::default();
    let ids = AtomicU32::new(0);
    let mut queue = Vec::new();
    let mut tops = Vec::new();
    for (root, _) in &rules.roots {
        if rules.skip_path(root) || !root.is_dir() {
            continue;
        }
        let name = match root.to_string_lossy().trim_end_matches('/') {
            "" => "/".to_string(),
            n => n.to_string(),
        };
        let Ok(len) = u16::try_from(name.len()) else {
            continue;
        };
        let off = t.names.len() as u32;
        t.names.push_str(&name);
        t.roots.push(name);
        t.entries.push(Entry::new(off, len, true, 0, NONE, 0));
        let id = ids.fetch_add(1, Ordering::Relaxed);
        tops.push(((t.entries.len() - 1) as u32, id));
        queue.push((root.clone(), id, 0u8));
    }
    if queue.is_empty() || stop() {
        return t;
    }
    let work = Mutex::new(Work { queue, active: 0 });
    let cv = std::sync::Condvar::new();
    let found = AtomicUsize::new(0);
    let threads = std::thread::available_parallelism()
        .map(|p| p.get())
        .unwrap_or(4)
        .clamp(1, 6);
    let mut chunks: Vec<Option<Chunk>> = Vec::new();
    std::thread::scope(|s| {
        let handles: Vec<_> = (0..threads)
            .map(|_| {
                let (work, cv, ids, found) = (&work, &cv, &ids, &found);
                s.spawn(move || {
                    lower_qos();
                    let mut done: Vec<(u32, Chunk)> = Vec::new();
                    let mut w = work.lock().unwrap();
                    loop {
                        let Some((dir, id, depth)) = w.queue.pop() else {
                            if w.active == 0 {
                                cv.notify_all();
                                break;
                            }
                            w = cv.wait(w).unwrap();
                            continue;
                        };
                        w.active += 1;
                        drop(w);
                        let mut more = Vec::new();
                        let halt = found.load(Ordering::Relaxed) >= rules.limit || stop();
                        if !halt {
                            let c = read(rules, &dir, depth, ids, &mut more, found, stop);
                            done.push((id, c));
                        }
                        w = work.lock().unwrap();
                        w.active -= 1;
                        if halt {
                            w.queue.clear();
                        }
                        let wake = !more.is_empty() || w.active == 0;
                        w.queue.append(&mut more);
                        if wake {
                            cv.notify_all();
                        }
                    }
                    done
                })
            })
            .collect();
        chunks.resize_with(ids.load(Ordering::Relaxed) as usize, || None);
        for h in handles {
            for (id, c) in h.join().unwrap_or_default() {
                let id = id as usize;
                if id >= chunks.len() {
                    chunks.resize_with(id + 1, || None);
                }
                chunks[id] = Some(c);
            }
        }
    });
    if stop() {
        return t;
    }
    let (entries, names) = chunks
        .iter()
        .flatten()
        .fold((0, 0), |(entries, names), chunk| {
            (entries + chunk.kids.len(), names + chunk.names.len())
        });
    t.entries.reserve_exact(entries);
    t.names.reserve_exact(names);
    let mut stack: Vec<(u32, u32, u8)> = tops.into_iter().map(|(e, id)| (e, id, 0)).collect();
    stack.reverse();
    while let Some((parent, id, depth)) = stack.pop() {
        let Some(c) = chunks.get_mut(id as usize).and_then(Option::take) else {
            continue;
        };
        let mut at = 0usize;
        for mut entry in c.kids {
            let len = entry.len() as usize;
            let sub = entry.parent;
            entry.name = t.names.len() as u32;
            entry.parent = parent;
            entry.bits |= (depth.saturating_add(1) as u64) << 40;
            t.names.push_str(&c.names[at..at + len]);
            at += len;
            t.entries.push(entry);
            if sub != NONE {
                stack.push(((t.entries.len() - 1) as u32, sub, depth + 1));
            }
        }
    }
    t
}

fn lower_qos() {
    // SAFETY: adjusts only the calling thread's scheduling class.
    unsafe {
        libc::pthread_set_qos_class_self_np(libc::qos_class_t::QOS_CLASS_UTILITY, 0);
    }
}

fn opts_hash(opts: &Options) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    opts.hash(&mut h);
    h.finish()
}

const MAGIC: &[u8; 8] = b"ZWEIIDX4";

/// Removes `<path>.<pid>.tmp` files that processes which have since exited left behind.
fn sweep(path: &Path) {
    let (Some(dir), Some(name)) = (path.parent(), path.file_name().and_then(|n| n.to_str())) else {
        return;
    };
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let file = e.file_name();
        let pid = file.to_str().and_then(|f| {
            f.strip_prefix(name)?
                .strip_prefix('.')?
                .strip_suffix(".tmp")
        });
        if pid
            .and_then(|p| p.parse().ok())
            .is_some_and(crate::paths::exited)
        {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

fn save(path: &Path, key: u64, t: &Tree) -> std::io::Result<()> {
    sweep(path);
    let mut tmp = path.as_os_str().to_owned();
    tmp.push(format!(".{}.tmp", std::process::id()));
    let mut w = std::io::BufWriter::new(std::fs::File::create(&tmp)?);
    w.write_all(MAGIC)?;
    w.write_all(&key.to_le_bytes())?;
    w.write_all(&(t.roots.len() as u64).to_le_bytes())?;
    for r in &t.roots {
        w.write_all(&(r.len() as u64).to_le_bytes())?;
        w.write_all(r.as_bytes())?;
    }
    w.write_all(&(t.names.len() as u64).to_le_bytes())?;
    w.write_all(t.names.as_bytes())?;
    w.write_all(&(t.entries.len() as u64).to_le_bytes())?;
    for e in &t.entries {
        w.write_all(&e.name.to_le_bytes())?;
        w.write_all(&e.parent.to_le_bytes())?;
        w.write_all(&e.bits.to_le_bytes())?;
    }
    w.into_inner().map_err(|e| e.into_error())?.sync_all()?;
    std::fs::rename(&tmp, path)
}

fn read_num(r: &mut impl Read) -> Option<u64> {
    let mut raw = [0; 8];
    r.read_exact(&mut raw).ok()?;
    Some(u64::from_le_bytes(raw))
}

fn read_string(r: &mut impl Read, max: u64) -> Option<String> {
    let len = read_num(r)?;
    if len > max {
        return None;
    }
    let mut bytes = vec![0; len.try_into().ok()?];
    r.read_exact(&mut bytes).ok()?;
    String::from_utf8(bytes).ok()
}

fn load(path: &Path, key: u64, opts: &Options) -> Option<Tree> {
    let f = std::fs::File::open(path).ok()?;
    let len = f.metadata().ok()?.len();
    let mut r = std::io::BufReader::new(f);
    let mut magic = [0; 8];
    r.read_exact(&mut magic).ok()?;
    if &magic != MAGIC || read_num(&mut r)? != key {
        return None;
    }
    let roots_count: usize = read_num(&mut r)?.try_into().ok()?;
    if roots_count > opts.roots.len() {
        return None;
    }
    let mut roots = Vec::new();
    for _ in 0..roots_count {
        roots.push(read_string(&mut r, len).filter(|s| !s.is_empty())?);
    }
    let names = read_string(&mut r, len)?;
    let count: usize = read_num(&mut r)?.try_into().ok()?;
    if count.saturating_sub(roots_count) > opts.limit || count as u64 > len / 16 {
        return None;
    }
    let mut entries = Vec::with_capacity(count);
    let mut raw = [0; 16];
    for _ in 0..count {
        r.read_exact(&mut raw).ok()?;
        let e = Entry {
            name: u32::from_le_bytes(raw[0..4].try_into().ok()?),
            parent: u32::from_le_bytes(raw[4..8].try_into().ok()?),
            bits: u64::from_le_bytes(raw[8..16].try_into().ok()?),
        };
        let (a, b) = (e.name as usize, e.name as usize + e.len() as usize);
        let parent_ok = e.parent == NONE || (e.parent as usize) < entries.len();
        if !parent_ok
            || (e.parent == NONE && e.len() == 0)
            || b > names.len()
            || !names.is_char_boundary(a)
            || !names.is_char_boundary(b)
        {
            return None;
        }
        entries.push(e);
    }
    Some(Tree {
        names,
        entries,
        roots,
    })
}

impl Index {
    pub fn new(snapshot: PathBuf) -> Index {
        Index {
            snapshot,
            ..Default::default()
        }
    }

    pub(crate) fn on_publish(&mut self, callback: impl Fn() + Send + Sync + 'static) {
        self.on_publish = Some(Box::new(callback));
    }

    pub fn configure(self: &Arc<Self>, opts: Options) {
        {
            let mut cur = self.opts.lock().unwrap();
            if cur.as_ref().is_some_and(|(old, _)| old == &opts)
                && (self.count.load(Ordering::Relaxed) > 0 || self.scanning.load(Ordering::Acquire))
            {
                return;
            }
            if cur.as_ref().is_some_and(|(old, _)| old != &opts) {
                let version = self.recent.lock().unwrap().version;
                self.publish(Tree::default(), None, Some(version), false);
            }
            let rules = Arc::new(Rules::new(&opts));
            *cur = Some((opts, rules));
        }
        self.rebuild();
    }

    /// Stop any scan; the index stays idle until configured again.
    pub fn stop(&self) {
        let mut opts = self.opts.lock().unwrap();
        *opts = None;
        self.gen.fetch_add(1, Ordering::AcqRel);
    }

    fn clear_recent(&self, version: u64) -> bool {
        let mut recent = self.recent.lock().unwrap();
        if recent.version != version || recent.order.is_empty() {
            return false;
        }
        Arc::make_mut(&mut recent).clear();
        true
    }

    fn publish(
        &self,
        t: Tree,
        built: Option<SystemTime>,
        cover: Option<u64>,
        cached: bool,
    ) -> Arc<Tree> {
        let tree = Arc::new(t);
        let mut current = self.tree.write().unwrap();
        *current = tree.clone();
        self.snapshot_loaded.store(cached, Ordering::Release);
        self.count.store(tree.entries.len(), Ordering::Relaxed);
        if let Some(version) = cover {
            self.clear_recent(version);
        }
        drop(current);
        *self.built.lock().unwrap() = built;
        if let Some(notify) = &self.on_publish {
            notify();
        }
        tree
    }

    /// Scan in the background. A call during a scan restarts it with the
    /// latest options; a saved snapshot serves searches until the first
    /// scan finishes.
    pub fn rebuild(self: &Arc<Self>) {
        {
            let opts = self.opts.lock().unwrap();
            if opts.is_none() {
                return;
            }
            self.gen.fetch_add(1, Ordering::AcqRel);
            if self.scanning.swap(true, Ordering::AcqRel) {
                return;
            }
        }
        let me = self.clone();
        let worker = std::thread::Builder::new()
            .name("zwei-index".into())
            .spawn(move || {
                lower_qos();
                loop {
                    let (gen, opts, rules) = {
                        let mut current = me.opts.lock().unwrap();
                        let gen = me.gen.load(Ordering::Acquire);
                        let Some((opts, rules)) = current.as_mut() else {
                            me.scanning.store(false, Ordering::Release);
                            break;
                        };
                        *rules = Arc::new(Rules::new(opts));
                        (gen, opts.clone(), rules.clone())
                    };
                    let key = opts_hash(&opts);
                    let snap = !me.snapshot.as_os_str().is_empty();
                    if snap && me.count.load(Ordering::Relaxed) == 0 {
                        if let Some(t) = load(&me.snapshot, key, &opts) {
                            let at = std::fs::metadata(&me.snapshot)
                                .and_then(|m| m.modified())
                                .ok();
                            let current = me.opts.lock().unwrap();
                            if me.gen.load(Ordering::Acquire) != gen
                                || current.as_ref().map(|(opts, _)| opts).is_none()
                            {
                                continue;
                            }
                            me.publish(t, at, None, true);
                        }
                    }
                    let version = me.recent.lock().unwrap().version;
                    let t = scan(&rules, &|| me.gen.load(Ordering::Relaxed) != gen);
                    let current = me.opts.lock().unwrap();
                    if me.gen.load(Ordering::Acquire) != gen
                        || current.as_ref().map(|(opts, _)| opts) != Some(&opts)
                    {
                        continue;
                    }
                    let cached = me.snapshot_loaded.load(Ordering::Acquire);
                    let same = **me.tree.read().unwrap() == t;
                    if same {
                        let cleared = {
                            let _tree = me.tree.write().unwrap();
                            me.snapshot_loaded.store(false, Ordering::Release);
                            me.clear_recent(version)
                        };
                        *me.built.lock().unwrap() = Some(SystemTime::now());
                        if cached || cleared {
                            if let Some(notify) = &me.on_publish {
                                notify();
                            }
                        }
                        drop(current);
                        if snap && t.entries.is_empty() {
                            let _ = save(&me.snapshot, key, &t);
                        }
                    } else {
                        let t = me.publish(t, Some(SystemTime::now()), Some(version), false);
                        drop(current);
                        if snap {
                            let _ = save(&me.snapshot, key, &t);
                        }
                    }
                    let _current = me.opts.lock().unwrap();
                    if me.gen.load(Ordering::Acquire) == gen {
                        me.scanning.store(false, Ordering::Release);
                        break;
                    }
                }
            });
        if worker.is_err() {
            self.scanning.store(false, Ordering::Release);
        }
    }

    /// Note changed paths; returns true when any of them is indexable.
    pub fn touch(self: &Arc<Self>, paths: &[String]) -> bool {
        let current = self.opts.lock().unwrap();
        let Some((_, rules)) = current.as_ref() else {
            return false;
        };
        let mut guard = self.recent.lock().unwrap();
        let mut any = false;
        let mut rebuild = false;
        for event in paths {
            for (path, root) in rules.affected(Path::new(event)) {
                let exists = std::fs::symlink_metadata(&path)
                    .is_ok_and(|m| !m.file_type().is_symlink() || (root && path.is_dir()));
                any = true;
                let recent = Arc::make_mut(&mut guard);
                let had_overflow = recent.evicted_deletion;
                rebuild |=
                    root || (exists && recent.present.get(&path) != Some(&true) && path.is_dir());
                if !root || !exists {
                    recent.put(path, exists);
                }
                rebuild |= recent.evicted_deletion && !had_overflow;
            }
        }
        drop(guard);
        drop(current);
        if rebuild {
            self.rebuild();
        }
        any
    }

    pub fn status(&self) -> (usize, bool, Option<SystemTime>) {
        (
            self.count.load(Ordering::Relaxed),
            self.scanning.load(Ordering::Relaxed),
            *self.built.lock().unwrap(),
        )
    }

    pub fn ticket(&self, client: usize) -> (usize, u64) {
        let client = client.min(self.latest.len() - 1);
        (
            client,
            self.latest[client].fetch_add(1, Ordering::AcqRel) + 1,
        )
    }

    pub fn search(&self, query: &str, limit: usize, dirs_only: bool) -> Vec<Hit> {
        self.search_as(query, limit, dirs_only, None)
    }

    pub fn search_as(
        &self,
        query: &str,
        limit: usize,
        dirs_only: bool,
        ticket: Option<(usize, u64)>,
    ) -> Vec<Hit> {
        let stale = || {
            ticket.is_some_and(|(client, ticket)| {
                self.latest[client].load(Ordering::Relaxed) != ticket
            })
        };
        let query = query.trim();
        if query.is_empty() || limit == 0 || stale() {
            return Vec::new();
        }
        let (extensions, query) = if let Some(query) = query.strip_prefix("ext:") {
            let (exts, rest) = query.split_once(char::is_whitespace).unwrap_or((query, ""));
            let extensions: HashSet<_> = exts
                .split(',')
                .map(|ext| ext.trim_start_matches('.').to_ascii_lowercase())
                .filter(|ext| !ext.is_empty())
                .collect();
            if extensions.is_empty() || dirs_only {
                return Vec::new();
            }
            (Some(extensions), rest.trim())
        } else {
            (None, query)
        };
        let matches_ext = |name: &str, dir: bool| {
            extensions.as_ref().is_none_or(|exts| {
                !dir && Path::new(name)
                    .extension()
                    .and_then(|ext| ext.to_str())
                    .is_some_and(|ext| {
                        exts.contains(ext)
                            || (ext.bytes().any(|b| b.is_ascii_uppercase())
                                && exts.contains(&ext.to_ascii_lowercase()))
                    })
            })
        };
        let Some((scope, needle)) = Scope::split(query) else {
            return Vec::new();
        };
        let lower = needle.trim().to_lowercase();
        if lower.is_empty() && extensions.is_none() {
            return Vec::new();
        }
        let words: Vec<_> = lower
            .split(word_separator)
            .filter(|word| !word.is_empty())
            .collect();
        let joined;
        let join = words.len() > 1;
        let pattern = if join {
            joined = words.concat();
            joined.as_str()
        } else {
            lower.as_str()
        };
        let normalized;
        let pattern = if pattern.is_ascii() {
            pattern
        } else {
            normalized = graphemes(pattern).map(normalize).collect::<String>();
            normalized.as_str()
        };
        let atom = Atom::new(
            pattern,
            CaseMatching::Ignore,
            Normalization::Smart,
            AtomKind::Fuzzy,
            false,
        );
        let qmask = mask_of(pattern.as_bytes());
        let (tree, recent, cached) = {
            let tree = self.tree.read().unwrap();
            (
                tree.clone(),
                self.recent.lock().unwrap().clone(),
                self.snapshot_loaded.load(Ordering::Acquire),
            )
        };
        let verify = cached || recent.evicted_deletion;
        let mut deleted = HashSet::new();
        for (path, _) in recent.present.iter().filter(|(_, exists)| !**exists) {
            deleted.insert(path.file_name().and_then(|name| name.to_str()));
        }
        let named = deleted.iter().filter_map(|name| *name).collect();
        let check_all_ancestors = deleted.contains(&None);
        let is_deleted = |path: &Path| {
            !deleted.is_empty()
                && path
                    .ancestors()
                    .any(|p| recent.present.get(p) == Some(&false))
        };
        let n = tree.entries.len();
        let scan_range = |start: usize, end: usize| {
            let mut config = Config::DEFAULT;
            config.prefer_prefix = true;
            let mut m = None;
            let mut heap: BinaryHeap<Candidate> = BinaryHeap::with_capacity(limit.min(end - start));
            let mut buf = Vec::new();
            let mut bytes = Vec::new();
            let mut parent = NONE;
            let mut in_scope = true;
            for i in start..end {
                if (i - start).is_multiple_of(8192) && stale() {
                    return BinaryHeap::new();
                }
                let e = &tree.entries[i];
                if (e.mask() & qmask != qmask && e.mask() & (1 << 38) == 0)
                    || e.parent == NONE
                    || (dirs_only && !e.dir())
                {
                    continue;
                }
                if let Some(scope) = &scope {
                    if e.parent != parent {
                        parent = e.parent;
                        in_scope = scope.matches(&tree.path(parent));
                    }
                }
                if !in_scope {
                    continue;
                }
                let name = tree.name(e);
                if !matches_ext(name, e.dir()) {
                    continue;
                }
                let score = if pattern.is_empty() {
                    0
                } else if let Some(score) = atom.score(
                    filename(name, &mut buf, &mut bytes, join),
                    m.get_or_insert_with(|| Matcher::new(config.clone())),
                ) {
                    score
                } else {
                    continue;
                };
                let mut sc = score as u32 * 4 + aligned_bonus(name, &lower, &words);
                sc = sc.saturating_sub(e.depth() as u32 * 9);
                if e.dir() {
                    sc += 12;
                }
                let candidate = Reverse((sc, Reverse(i as u32)));
                if heap.len() == limit && heap.peek().is_some_and(|worst| candidate >= *worst) {
                    continue;
                }
                if verify
                    || check_all_ancestors
                    || (!deleted.is_empty() && tree.has_named_ancestor(i as u32, &named))
                {
                    let path = tree.path(i as u32);
                    let path = Path::new(&path);
                    if is_deleted(path)
                        || (verify
                            && !std::fs::symlink_metadata(path).is_ok_and(|m| {
                                !m.file_type().is_symlink() && m.is_dir() == e.dir()
                            }))
                    {
                        continue;
                    }
                }
                if heap.len() < limit {
                    heap.push(candidate);
                } else if let Some(mut worst) = heap.peek_mut() {
                    *worst = candidate;
                }
            }
            heap
        };
        static THREADS: std::sync::OnceLock<usize> = std::sync::OnceLock::new();
        let threads = *THREADS.get_or_init(|| {
            std::thread::available_parallelism()
                .map_or(4, usize::from)
                .clamp(1, 8)
        });
        let chunk = n.div_ceil(threads).max(16_384);
        let heaps = if n <= chunk {
            vec![scan_range(0, n)]
        } else {
            std::thread::scope(|s| {
                let scan_range = &scan_range;
                let handles: Vec<_> = (chunk..n)
                    .step_by(chunk)
                    .map(|start| s.spawn(move || scan_range(start, (start + chunk).min(n))))
                    .collect();
                let mut heaps = vec![scan_range(0, chunk)];
                heaps.extend(handles.into_iter().filter_map(|h| h.join().ok()));
                heaps
            })
        };
        if stale() {
            return Vec::new();
        }
        let mut all: Vec<(u32, u32)> = heaps
            .into_iter()
            .flat_map(|h| h.into_iter().map(|Reverse((score, Reverse(i)))| (score, i)))
            .collect();
        all.sort_unstable_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)));
        all.truncate(limit);
        let mut out: Vec<Hit> = all
            .into_iter()
            .map(|(score, i)| {
                let e = &tree.entries[i as usize];
                Hit {
                    path: tree.path(i),
                    name: tree.name(e).to_string(),
                    dir: e.dir(),
                    score,
                }
            })
            .collect();
        let mut seen = HashSet::new();
        out.retain(|h| seen.insert(h.path.clone()));
        let mut m = None;
        let mut buf = Vec::new();
        let mut bytes = Vec::new();
        for p in recent.order.iter().rev() {
            if recent.present.get(p) != Some(&true)
                || is_deleted(p)
                || scope.as_ref().is_some_and(|scope| {
                    !p.parent()
                        .is_some_and(|parent| scope.matches(&parent.to_string_lossy()))
                })
            {
                continue;
            }
            let Some(name) = p.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            let path = p.to_string_lossy();
            if seen.contains::<str>(&path) {
                continue;
            }
            let Ok(meta) = std::fs::symlink_metadata(p) else {
                continue;
            };
            let dir = meta.is_dir();
            if meta.file_type().is_symlink() || (dirs_only && !dir) || !matches_ext(name, dir) {
                continue;
            }
            let score = if pattern.is_empty() {
                0
            } else if let Some(score) = atom.score(
                filename(name, &mut buf, &mut bytes, join),
                m.get_or_insert_with(|| Matcher::new(Config::DEFAULT)),
            ) {
                score
            } else {
                continue;
            };
            out.push(Hit {
                path: path.into_owned(),
                name: name.to_string(),
                dir,
                score: score as u32 * 4 + aligned_bonus(name, &lower, &words) + 40,
            });
        }
        out.sort_by_key(|a| std::cmp::Reverse(a.score));
        out.truncate(limit);
        out
    }
}

pub fn default_roots() -> Vec<PathBuf> {
    vec![crate::paths::expand("~"), PathBuf::from("/Applications")]
}

pub const SKIP: &[&str] = &[
    "Library",
    "node_modules",
    "target",
    ".git",
    "build",
    "dist",
    "DerivedData",
    "Pods",
    "__pycache__",
    "venv",
    ".venv",
    "site-packages",
    "vendor",
    "bower_components",
    "Caches",
    "cache",
    ".build",
    "out",
];

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, os::unix::fs::symlink};

    #[test]
    fn events_preserve_root_alias_and_remove_descendants() {
        let scratch = crate::paths::staging(&std::env::temp_dir()).unwrap();
        let real = scratch.join("real");
        let alias = scratch.join("alias");
        fs::create_dir_all(real.join("folder")).unwrap();
        fs::create_dir(real.join("folder.pdf")).unwrap();
        fs::write(real.join("folder/report.PDF"), b"report").unwrap();
        symlink(&real, &alias).unwrap();
        let opts = Options {
            roots: vec![alias.clone()],
            skip: vec![real.join("skip").to_string_lossy().into_owned()],
            hidden: false,
            limit: 100,
            depth: 4,
        };
        let rules = Arc::new(Rules::new(&opts));
        let index = Arc::new(Index::default());
        index.publish(scan(&rules, &|| false), None, None, false);
        *index.opts.lock().unwrap() = Some((opts, rules));
        let find = |query| index.search(query, 10, false);

        let parent = real.canonicalize().unwrap();
        let hits = find("ext:pdf");
        assert_eq!(hits.len(), 1);
        assert_eq!(Path::new(&hits[0].path), alias.join("folder/report.PDF"));

        let added = parent.join("added.png");
        fs::write(&added, b"png").unwrap();
        assert!(index.touch(&[added.to_string_lossy().into_owned()]));
        assert_eq!(
            Path::new(&find("ext:png added")[0].path),
            alias.join("added.png"),
        );

        fs::remove_dir_all(parent.join("folder")).unwrap();
        assert!(index.touch(&[parent.join("folder").to_string_lossy().into_owned()]));
        assert!(find("ext:pdf").is_empty());
        fs::remove_dir_all(scratch).unwrap();
    }

    #[test]
    fn verification_backfills_missing_snapshot_hits() {
        let root = crate::paths::staging(&std::env::temp_dir()).unwrap();
        fs::write(root.join("report.pdf"), b"stale").unwrap();
        fs::write(root.join("report2.pdf"), b"current").unwrap();
        let rules = Rules::new(&Options {
            roots: vec![root.clone()],
            skip: Vec::new(),
            hidden: false,
            limit: 100,
            depth: 4,
        });
        let index = Index::default();
        index.publish(scan(&rules, &|| false), None, None, true);
        fs::remove_file(root.join("report.pdf")).unwrap();
        let hits = index.search("report", 1, false);
        assert_eq!(hits[0].name, "report2.pdf");
        fs::remove_dir_all(root).unwrap();
    }
}
