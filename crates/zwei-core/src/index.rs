//! In-memory file index: a compact tree of names built by a background scan,
//! searched with a character-mask prefilter and parallel fuzzy matching.
use nucleo_matcher::chars::{graphemes, normalize, to_lower_case};
use nucleo_matcher::pattern::{Atom, AtomKind, CaseMatching, Normalization};
use nucleo_matcher::{Config, Matcher, Utf32Str};
use std::cmp::Reverse;
use std::collections::BinaryHeap;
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
    opts: Mutex<Option<Options>>,
    latest: [AtomicU64; 2],
    gen: AtomicU64,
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
    names: std::collections::HashSet<String>,
    paths: Vec<PathBuf>,
    hidden: bool,
    depth: u8,
    limit: usize,
}

impl Rules {
    fn new(opts: &Options) -> Rules {
        let mut names = std::collections::HashSet::new();
        let mut paths = Vec::new();
        for s in &opts.skip {
            if s == "~" || s.starts_with("~/") || s.starts_with('/') {
                paths.push(crate::paths::expand(s));
            } else {
                names.insert(s.clone());
            }
        }
        Rules {
            names,
            paths,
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
    kids: Vec<(u16, bool, u64, u32)>,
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
        let len = name.len().min(u16::MAX as usize);
        c.names.push_str(&name[..len]);
        c.kids
            .push((len as u16, is_dir, mask_of(name.as_bytes()), sub));
    }
    c
}

/// Walk the roots on a few threads, then lay the chunks out as one tree.
fn scan(opts: &Options, stop: &(dyn Fn() -> bool + Sync)) -> Tree {
    let rules = Rules::new(opts);
    let mut t = Tree::default();
    let ids = AtomicU32::new(0);
    let mut queue = Vec::new();
    let mut tops = Vec::new();
    for root in &opts.roots {
        if rules.skip_path(root) || !root.is_dir() {
            continue;
        }
        let name = match root.to_string_lossy().trim_end_matches('/') {
            "" => "/".to_string(),
            n => n.to_string(),
        };
        let off = t.names.len() as u32;
        t.names.push_str(&name);
        t.roots.push(name.clone());
        let len = name.len().min(u16::MAX as usize) as u16;
        t.entries.push(Entry::new(off, len, true, 0, NONE, 0));
        let id = ids.fetch_add(1, Ordering::Relaxed);
        tops.push(((t.entries.len() - 1) as u32, id));
        queue.push((root.clone(), id, 0u8));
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
                let (work, cv, rules, ids, found) = (&work, &cv, &rules, &ids, &found);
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
                        let halt = found.load(Ordering::Relaxed) >= opts.limit || stop();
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
    let mut stack: Vec<(u32, u32, u8)> = tops.into_iter().map(|(e, id)| (e, id, 0)).collect();
    stack.reverse();
    while let Some((parent, id, depth)) = stack.pop() {
        let Some(c) = chunks.get_mut(id as usize).and_then(Option::take) else {
            continue;
        };
        let mut at = 0usize;
        for (len, dir, mask, sub) in c.kids {
            let off = t.names.len() as u32;
            t.names.push_str(&c.names[at..at + len as usize]);
            at += len as usize;
            t.entries.push(Entry::new(
                off,
                len,
                dir,
                depth.saturating_add(1),
                parent,
                mask,
            ));
            if sub != NONE {
                stack.push(((t.entries.len() - 1) as u32, sub, depth + 1));
            }
        }
    }
    t.names.shrink_to_fit();
    t.entries.shrink_to_fit();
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
            if cur.as_ref() == Some(&opts)
                && (self.count.load(Ordering::Relaxed) > 0 || self.scanning.load(Ordering::Acquire))
            {
                return;
            }
            if cur.as_ref().is_some_and(|old| old != &opts) {
                let version = self.recent.lock().unwrap().version;
                self.publish(Tree::default(), None, Some(version));
            }
            *cur = Some(opts);
        }
        self.rebuild();
    }

    /// Stop any scan; the index stays idle until configured again.
    pub fn stop(&self) {
        *self.opts.lock().unwrap() = None;
        self.gen.fetch_add(1, Ordering::AcqRel);
    }

    fn clear_recent(&self, version: u64) {
        let mut recent = self.recent.lock().unwrap();
        if recent.version == version {
            Arc::make_mut(&mut recent).clear();
        }
    }

    fn publish(&self, t: Tree, built: Option<SystemTime>, cover: Option<u64>) -> Arc<Tree> {
        let tree = Arc::new(t);
        let mut current = self.tree.write().unwrap();
        *current = tree.clone();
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
        if self.opts.lock().unwrap().is_none() {
            return;
        }
        self.gen.fetch_add(1, Ordering::AcqRel);
        if self.scanning.swap(true, Ordering::AcqRel) {
            return;
        }
        let me = self.clone();
        let worker = std::thread::Builder::new()
            .name("zwei-index".into())
            .spawn(move || {
                lower_qos();
                loop {
                    let gen = me.gen.load(Ordering::Acquire);
                    let Some(opts) = me.opts.lock().unwrap().clone() else {
                        break;
                    };
                    let key = opts_hash(&opts);
                    let snap = !me.snapshot.as_os_str().is_empty();
                    if snap && me.count.load(Ordering::Relaxed) == 0 {
                        if let Some(t) = load(&me.snapshot, key, &opts) {
                            let at = std::fs::metadata(&me.snapshot)
                                .and_then(|m| m.modified())
                                .ok();
                            let current = me.opts.lock().unwrap();
                            if current.as_ref() != Some(&opts) {
                                continue;
                            }
                            me.publish(t, at, None);
                        }
                    }
                    let version = me.recent.lock().unwrap().version;
                    let t = scan(&opts, &|| me.gen.load(Ordering::Relaxed) != gen);
                    let current = me.opts.lock().unwrap();
                    if me.gen.load(Ordering::Acquire) != gen || current.as_ref() != Some(&opts) {
                        continue;
                    }
                    let same = **me.tree.read().unwrap() == t;
                    if same {
                        me.clear_recent(version);
                        *me.built.lock().unwrap() = Some(SystemTime::now());
                        drop(current);
                        if snap && t.entries.is_empty() {
                            let _ = save(&me.snapshot, key, &t);
                        }
                    } else {
                        let t = me.publish(t, Some(SystemTime::now()), Some(version));
                        drop(current);
                        if snap {
                            let _ = save(&me.snapshot, key, &t);
                        }
                    }
                    me.scanning.store(false, Ordering::Release);
                    if me.gen.load(Ordering::Acquire) != gen
                        && !me.scanning.swap(true, Ordering::AcqRel)
                    {
                        continue;
                    }
                    break;
                }
            });
        if worker.is_err() {
            self.scanning.store(false, Ordering::Release);
        }
    }

    /// Note changed paths; returns true when any of them is indexable.
    pub fn touch(self: &Arc<Self>, paths: &[String]) -> bool {
        let current = self.opts.lock().unwrap();
        let Some(opts) = current.as_ref() else {
            return false;
        };
        let rules = Rules::new(opts);
        let mut guard = self.recent.lock().unwrap();
        let r = Arc::make_mut(&mut guard);
        let already_overflowed = r.evicted_deletion;
        let mut any = false;
        for p in paths {
            let path = PathBuf::from(p);
            if rules.skip_path(&path)
                || !opts.roots.iter().any(|root| {
                    let Ok(relative) = path.strip_prefix(root) else {
                        return false;
                    };
                    let depth = relative.components().count();
                    (1..=usize::from(opts.depth) + 1).contains(&depth)
                        && relative.components().enumerate().all(|(i, part)| {
                            part.as_os_str().to_str().is_some_and(|name| {
                                !rules.skip_name(name) && (i + 1 == depth || !bundle(name))
                            })
                        })
                })
            {
                continue;
            }
            any = true;
            let exists =
                std::fs::symlink_metadata(&path).is_ok_and(|m| !m.file_type().is_symlink());
            r.put(path, exists);
        }
        let rebuild = r.evicted_deletion && !already_overflowed;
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
        let Some((scope, needle)) = Scope::split(query) else {
            return Vec::new();
        };
        if needle.is_empty() {
            return Vec::new();
        }
        let lower = needle.trim().to_lowercase();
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
        let (tree, recent) = {
            let tree = self.tree.read().unwrap();
            (tree.clone(), self.recent.lock().unwrap().clone())
        };
        let deleted: std::collections::HashSet<_> = recent
            .present
            .iter()
            .filter(|(_, exists)| !**exists)
            .filter_map(|(path, _)| path.file_name()?.to_str())
            .collect();
        let is_deleted = |path: &Path| {
            !deleted.is_empty()
                && path
                    .ancestors()
                    .any(|p| recent.present.get(p) == Some(&false))
        };
        let n = tree.entries.len();
        let threads = std::thread::available_parallelism()
            .map(|p| p.get())
            .unwrap_or(4)
            .clamp(1, 8);
        let chunk = n.div_ceil(threads).max(4096);
        let mut heaps: Vec<BinaryHeap<Candidate>> = Vec::new();
        std::thread::scope(|s| {
            let handles: Vec<_> = (0..n)
                .step_by(chunk)
                .map(|start| {
                    let (tree, atom, lower, words, scope, stale, is_deleted, deleted) = (
                        &tree,
                        &atom,
                        &lower,
                        &words,
                        &scope,
                        &stale,
                        &is_deleted,
                        &deleted,
                    );
                    s.spawn(move || {
                        let mut config = Config::DEFAULT;
                        config.prefer_prefix = true;
                        let mut m = Matcher::new(config);
                        let mut heap: BinaryHeap<Candidate> = BinaryHeap::with_capacity(limit);
                        let mut buf = Vec::new();
                        let mut bytes = Vec::new();
                        let mut parent = NONE;
                        let mut in_scope = true;
                        for i in start..(start + chunk).min(n) {
                            if i % 8192 == 0 && stale() {
                                return BinaryHeap::new();
                            }
                            let e = &tree.entries[i];
                            if (e.mask() & qmask != qmask && e.mask() & (1 << 38) == 0)
                                || e.parent == NONE
                                || (dirs_only && !e.dir())
                            {
                                continue;
                            }
                            if let Some(scope) = scope {
                                if e.parent != parent {
                                    parent = e.parent;
                                    in_scope = scope.matches(&tree.path(parent));
                                }
                            }
                            if !in_scope {
                                continue;
                            }
                            let name = tree.name(e);
                            let Some(score) =
                                atom.score(filename(name, &mut buf, &mut bytes, join), &mut m)
                            else {
                                continue;
                            };
                            let mut sc = score as u32 * 4 + aligned_bonus(name, lower, words);
                            sc = sc.saturating_sub(e.depth() as u32 * 9);
                            if e.dir() {
                                sc += 12;
                            }
                            if !deleted.is_empty()
                                && tree.has_named_ancestor(i as u32, deleted)
                                && is_deleted(Path::new(&tree.path(i as u32)))
                            {
                                continue;
                            }
                            let candidate = Reverse((sc, Reverse(i as u32)));
                            if heap.len() < limit {
                                heap.push(candidate);
                            } else if let Some(mut worst) = heap.peek_mut() {
                                if candidate < *worst {
                                    *worst = candidate;
                                }
                            }
                        }
                        heap
                    })
                })
                .collect();
            heaps = handles.into_iter().filter_map(|h| h.join().ok()).collect();
        });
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
        let mut m = Matcher::new(Config::DEFAULT);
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
            if out.iter().any(|h| h.path == path) {
                continue;
            }
            if let Some(score) = atom.score(filename(name, &mut buf, &mut bytes, join), &mut m) {
                let dir = p.is_dir();
                if dirs_only && !dir {
                    continue;
                }
                out.push(Hit {
                    path: path.into_owned(),
                    name: name.to_string(),
                    dir,
                    score: score as u32 * 4 + aligned_bonus(name, &lower, &words) + 40,
                });
            }
        }
        out.sort_by_key(|a| std::cmp::Reverse(a.score));
        if recent.evicted_deletion {
            out.retain(|h| Path::new(&h.path).exists());
        }
        let mut seen = std::collections::HashSet::new();
        out.retain(|h| seen.insert(h.path.clone()));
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

    #[test]
    fn filename_terms_match_common_separators_and_folded_accents() {
        let root = std::env::temp_dir().join(format!("zwei-name-test-{}", std::process::id()));
        let tree = root.join("tree");
        let other = root.join("other");
        std::fs::create_dir_all(tree.join("late-optimizations")).unwrap();
        std::fs::create_dir_all(&other).unwrap();
        for name in [
            "late-optimizations.factor",
            "latency_optimizer.rs",
            "late optimization notes.txt",
            "Láté_Optímízátíóns.pdf",
        ] {
            std::fs::write(tree.join(name), "").unwrap();
        }
        std::fs::write(other.join("late_optimizator.txt"), "").unwrap();
        let index = Arc::new(Index::default());
        let opts = Options {
            roots: vec![root.clone()],
            skip: Vec::new(),
            hidden: false,
            limit: 30,
            depth: 10,
        };
        index.publish(scan(&opts, &|| false), None, None);
        *index.opts.lock().unwrap() = Some(opts);

        for needle in [
            "late optimiza",
            "late_optimiza",
            "late-optimiza",
            "late–optimiza",
            "late—optimiza",
            "LATÉ  OPTIMIZA",
            "lat opti",
        ] {
            let hits = index.search(needle, 20, false);
            assert!(hits
                .iter()
                .take(4)
                .any(|h| h.dir && h.name == "late-optimizations"));
            assert!(hits.iter().any(|h| h.name == "late optimization notes.txt"));
            assert!(hits.iter().any(|h| h.name == "Láté_Optímízátíóns.pdf"));
        }
        let exact = index.search("tree/late optimizations", 20, false);
        assert!(exact[0].dir);
        assert_eq!(exact[0].name, "late-optimizations");
        assert!(exact.iter().all(|h| h.path.contains("/tree/")));
        let dirs = index.search("tree/late optimiza", 20, true);
        assert_eq!(dirs.len(), 1);
        assert_eq!(dirs[0].name, "late-optimizations");

        let recent = tree.join("late fresh_optimizations");
        std::fs::create_dir(&recent).unwrap();
        assert!(index.touch(&[recent.to_string_lossy().into_owned()]));
        assert!(index
            .search("tree/late fresh opt", 20, true)
            .iter()
            .any(|h| h.path == recent.to_string_lossy()));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn scopes_and_watcher_updates_follow_directory_boundaries() {
        let root = std::env::temp_dir().join(format!("zwei-scope-test-{}", std::process::id()));
        for folder in [
            "work",
            "work-old",
            "network",
            "renamed/child",
            "Demo.app/Contents",
        ] {
            std::fs::create_dir_all(root.join(folder)).unwrap();
        }
        for name in [
            "work/report.txt",
            "work-old/report.txt",
            "network/report.txt",
            "renamed/child/moving.txt",
            "work/moving.txt",
        ] {
            std::fs::write(root.join(name), "").unwrap();
        }
        let index = Arc::new(Index::default());
        let opts = Options {
            roots: vec![root.clone()],
            skip: Vec::new(),
            hidden: false,
            limit: 30,
            depth: 2,
        };
        index.publish(scan(&opts, &|| false), None, None);
        *index.opts.lock().unwrap() = Some(opts);
        let fresh = root.join("work-old/report-new.txt");
        std::fs::write(&fresh, "").unwrap();
        assert!(index.touch(&[fresh.display().to_string()]));
        let absolute = format!("{}/work/report", root.display());
        for query in [&absolute, "work/report"] {
            let hits = index.search(query, 10, false);
            assert_eq!(hits.len(), 1);
            assert_eq!(hits[0].path, root.join("work/report.txt").to_string_lossy());
        }

        std::fs::rename(root.join("renamed"), root.join("moved")).unwrap();
        assert!(
            index.touch(&["renamed", "moved"].map(|name| root.join(name).display().to_string()))
        );
        let hits = index.search("moving", 10, false);
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].path, root.join("work/moving.txt").to_string_lossy());

        let inner = root.join("Demo.app/Contents/hidden-in-bundle.txt");
        std::fs::write(&inner, "").unwrap();
        assert!(!index.touch(&[inner.display().to_string()]));
        assert!(index.search("hidden-in-bundle", 10, false).is_empty());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn save_sweeps_temp_files_of_exited_processes() {
        let dir = std::env::temp_dir().join(format!("zwei-sweep-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mine = dir.join(format!("index.bin.{}.tmp", std::process::id()));
        for f in [
            &mine,
            &dir.join("index.bin.999999.tmp"),
            &dir.join("other.bin.999999.tmp"),
        ] {
            std::fs::write(f, "").unwrap();
        }
        super::sweep(&dir.join("index.bin"));
        let mut left: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        left.sort();
        assert_eq!(
            left,
            [
                mine.file_name().unwrap().to_owned(),
                "other.bin.999999.tmp".into()
            ]
        );
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn folder_scopes_ignore_case() {
        let root = std::env::temp_dir().join(format!("zwei-case-test-{}", std::process::id()));
        std::fs::create_dir_all(root.join("Work/Notes.APP")).unwrap();
        std::fs::write(root.join("Work/Report.txt"), "").unwrap();
        std::fs::write(root.join("Work/Notes.APP/inside.txt"), "").unwrap();
        let index = Arc::new(Index::default());
        let opts = Options {
            roots: vec![root.clone()],
            skip: Vec::new(),
            hidden: false,
            limit: 30,
            depth: 3,
        };
        index.publish(scan(&opts, &|| false), None, None);
        let upper = root.display().to_string().to_uppercase();
        for query in [format!("{upper}/WORK/report"), "wORK/Report".into()] {
            let hits = index.search(&query, 10, false);
            assert_eq!(hits.len(), 1, "{query}");
            assert_eq!(hits[0].path, root.join("Work/Report.txt").to_string_lossy());
        }
        assert!(index.search("inside", 10, false).is_empty());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn absolute_skips_cover_entries_nested_roots_and_snapshots() {
        let root = std::env::temp_dir().join(format!("zwei-skip-test-{}", std::process::id()));
        let blocked = root.join("draft");
        let nested = blocked.join("nested");
        std::fs::create_dir_all(&nested).unwrap();
        for name in ["draft/nested/secret", "drafts", "private.txt"] {
            std::fs::write(root.join(name), "").unwrap();
        }
        let opts = Options {
            roots: vec![root.clone(), blocked.clone(), nested],
            skip: vec![
                blocked.display().to_string(),
                root.join("private.txt").display().to_string(),
            ],
            hidden: false,
            limit: 30,
            depth: 4,
        };
        let tree = scan(&opts, &|| false);
        assert_eq!(tree.entries.len(), 2);
        assert_eq!(tree.path(1), root.join("drafts").to_string_lossy());
        let snapshot = root.join("index");
        save(&snapshot, opts_hash(&opts), &tree).unwrap();
        assert!(load(&snapshot, opts_hash(&opts), &opts).unwrap() == tree);
        let mut old = std::fs::read(&snapshot).unwrap();
        old[..8].copy_from_slice(b"ZWEIIDX3");
        std::fs::write(&snapshot, old).unwrap();
        assert!(load(&snapshot, opts_hash(&opts), &opts).is_none());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn file_cap_and_recent_scope_survive_rebuilds() {
        let root = std::env::temp_dir().join(format!("zwei-index-test-{}", std::process::id()));
        let a = root.join("project-a");
        let b = root.join("project-b");
        std::fs::create_dir_all(&a).unwrap();
        std::fs::create_dir_all(&b).unwrap();
        let original = a.join("Cafe\u{301}.txt");
        std::fs::write(&original, "").unwrap();
        std::fs::write(a.join("Cafe.md"), "").unwrap();
        for i in 0..60 {
            std::fs::write(a.join(format!("random-{i}.txt")), "").unwrap();
        }
        let mut opts = Options {
            roots: vec![root.clone()],
            skip: Vec::new(),
            hidden: false,
            limit: 30,
            depth: 4,
        };
        assert_eq!(scan(&opts, &|| false).entries.len(), opts.limit + 1);
        opts.limit = 100;
        let index = Arc::new(Index::default());
        index.publish(scan(&opts, &|| false), None, None);
        let stale = scan(&opts, &|| false);
        let before = index.recent.lock().unwrap().version;
        *index.opts.lock().unwrap() = Some(opts);
        let initial = index.search("Café", 20, false);
        assert_eq!(initial.len(), 2);
        assert!(initial.iter().any(|h| h.path == original.to_string_lossy()));
        std::fs::remove_file(&original).unwrap();
        let out_of_scope = b.join("Cafe-logo.txt");
        std::fs::write(&out_of_scope, "").unwrap();
        let dir = a.join("Cafe-Photos");
        std::fs::create_dir(&dir).unwrap();
        let changed = [&original, &out_of_scope, &dir].map(|p| p.to_string_lossy().into_owned());
        assert!(index.touch(&changed));
        index.publish(stale, None, Some(before));
        let scoped = index.search("project-a/Café", 20, false);
        assert_eq!(scoped.len(), 2);
        assert!(scoped
            .iter()
            .all(|h| h.path.contains("/project-a/") && h.path != changed[0]));
        let dirs = index.search("project-a/Café", 20, true);
        assert_eq!(dirs.len(), 1);
        assert_eq!(dirs[0].path, changed[2]);
        let deep = a.join("one/two/three/four/five/Cafe-Deep");
        std::fs::create_dir_all(&deep).unwrap();
        assert!(!index.touch(&[deep.to_string_lossy().into_owned()]));
        {
            let mut guard = index.recent.lock().unwrap();
            let recent = Arc::make_mut(&mut guard);
            for n in 0..5001 {
                recent.put(a.join(format!("unrelated-{n}")), true);
            }
            assert!(recent.evicted_deletion);
        }
        assert!(index
            .search("Café", 20, false)
            .iter()
            .all(|h| h.path != changed[0]));
        std::fs::remove_dir_all(root).unwrap();
    }
}
