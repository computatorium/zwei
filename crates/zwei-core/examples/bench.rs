//! Engine timings: `ZWEI_CONFIG_DIR=… ZWEI_DATA_DIR=… cargo run --release --example bench`.
use serde_json::json;
use std::time::{Duration, Instant};
use zwei_core::{Client, Core};

fn rss() -> u64 {
    let mut u: libc::rusage = unsafe { std::mem::zeroed() };
    // SAFETY: `u` is a valid out pointer.
    unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut u) };
    u.ru_maxrss as u64 / 1024
}

fn ms(d: Duration) -> f64 {
    d.as_secs_f64() * 1e3
}

fn kb(core: &Core) -> u64 {
    core.call(Client::Remote, "gc", json!({}))
        .unwrap()
        .into_json()
        .as_u64()
        .unwrap_or(0)
        / 1024
}

fn main() {
    let t = Instant::now();
    let core = Core::new(None);
    core.boot();
    println!("boot           {:8.2} ms", ms(t.elapsed()));
    core.pump_for(Duration::from_millis(1500));
    println!("lua after boot {:8} KB  rss {} KB", kb(&core), rss());
    let mut v = Vec::new();
    for _ in 0..5 {
        let t = Instant::now();
        core.call(Client::Remote, "reload", json!({})).unwrap();
        v.push(ms(t.elapsed()));
        core.pump_for(Duration::from_millis(50));
    }
    v.sort_by(f64::total_cmp);
    println!("reload median  {:8.2} ms", v[2]);
    core.pump_for(Duration::from_millis(1500));
    let words = [
        "s", "sa", "saf", "safari", "term", "terminal", "notes", "2+3*4", "xyzzyq", "doc",
        "sys set", "zwei",
    ];
    let mut all = Vec::new();
    for w in words {
        let mut per = Vec::new();
        for _ in 0..20 {
            for i in 1..=w.len() {
                let t = Instant::now();
                core.call(Client::Ui, "query", json!({ "text": &w[..i] }))
                    .unwrap();
                per.push(ms(t.elapsed()));
            }
            core.pump();
        }
        per.sort_by(f64::total_cmp);
        let (p50, p99) = (per[per.len() / 2], per[per.len() * 99 / 100]);
        println!("query {w:10} p50 {p50:6.3} ms  p99 {p99:6.3} ms");
        all.extend(per);
    }
    all.sort_by(f64::total_cmp);
    println!(
        "all queries    p50 {:6.3} ms  p99 {:6.3} ms  n={}",
        all[all.len() / 2],
        all[all.len() * 99 / 100],
        all.len()
    );
    let before = kb(&core);
    for i in 0..1000 {
        core.call(
            Client::Ui,
            "query",
            json!({ "text": words[i % words.len()] }),
        )
        .unwrap();
        core.pump();
    }
    println!(
        "lua 1000 q     {:8} KB -> {} KB  rss {} KB",
        before,
        kb(&core),
        rss()
    );
    for _ in 0..50 {
        core.call(Client::Remote, "reload", json!({})).unwrap();
    }
    println!("lua 50 reloads {:8} KB  rss {} KB", kb(&core), rss());
}
