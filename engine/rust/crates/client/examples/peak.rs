//! What the memory at the peak of a question is made of: what is held then, by the place in the code that asked for it.
//!     peak FILES QUESTIONS 229,411 [KEEP folder] (numbers of lines; those before them are not asked)
use kante_client::{Answer, Engine};
use std::alloc::{GlobalAlloc, Layout, System};
use std::backtrace::Backtrace;
use std::cell::Cell;
use std::collections::{BTreeMap, HashMap};
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::{Arc, Mutex};

/// Of the smaller pieces one in so many is looked at, and stands for all of them.
const ONE_IN: usize = 61;
const LARGE: usize = 32 << 10;
struct Traced;
static LIVE: AtomicUsize = AtomicUsize::new(0);
static SMALL: AtomicUsize = AtomicUsize::new(0);
static TURN: AtomicUsize = AtomicUsize::new(0);
static NEXT: AtomicUsize = AtomicUsize::new(usize::MAX);
type Pieces = Vec<(usize, Arc<Backtrace>)>;
static HELD: Mutex<Option<HashMap<usize, (usize, Arc<Backtrace>)>>> = Mutex::new(None);
static PEAK: Mutex<(usize, usize, Pieces)> = Mutex::new((0, 0, Vec::new()));
thread_local!(static INSIDE: Cell<bool> = const { Cell::new(false) });

fn quietly(f: impl FnOnce()) {
    let _ = INSIDE.try_with(|i| {
        if !i.replace(true) {
            f();
            i.set(false);
        }
    });
}
fn came(p: *mut u8, n: usize) {
    // (what the looking itself takes)
    if INSIDE.try_with(Cell::get).unwrap_or(true) {
        return;
    }
    let live = LIVE.fetch_add(n, Relaxed) + n;
    if n < LARGE {
        SMALL.fetch_add(n, Relaxed);
    }
    let of = if n < LARGE { ONE_IN } else { 1 };
    if of == 1 || TURN.fetch_add(1, Relaxed) % ONE_IN == 0 {
        quietly(|| {
            let t = Arc::new(Backtrace::force_capture());
            HELD.lock().unwrap().get_or_insert_default().insert(p as usize, (n * of, t));
        });
    }
    if live > NEXT.load(Relaxed) {
        quietly(|| {
            NEXT.store(live + (1 << 20), Relaxed);
            let held = HELD.lock().unwrap().as_ref().map_or(Vec::new(), |h| h.values().cloned().collect());
            *PEAK.lock().unwrap() = (live, SMALL.load(Relaxed), held);
        });
    }
}
fn went(p: *mut u8, n: usize) {
    // (what the looking itself takes)
    if INSIDE.try_with(Cell::get).unwrap_or(true) {
        return;
    }
    LIVE.fetch_sub(n, Relaxed);
    if n < LARGE {
        SMALL.fetch_sub(n, Relaxed);
    }
    quietly(|| {
        HELD.lock().unwrap().get_or_insert_default().remove(&(p as usize));
    });
}
// SAFETY: `System` does it all; beside it the pieces are written down.
unsafe impl GlobalAlloc for Traced {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        let p = System.alloc(l);
        came(p, l.size());
        p
    }
    unsafe fn alloc_zeroed(&self, l: Layout) -> *mut u8 {
        let p = System.alloc_zeroed(l);
        came(p, l.size());
        p
    }
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        went(p, l.size());
        System.dealloc(p, l)
    }
    unsafe fn realloc(&self, p: *mut u8, l: Layout, new: usize) -> *mut u8 {
        went(p, l.size());
        let q = System.realloc(p, l, new);
        came(q, new);
        q
    }
}
#[global_allocator]
static ALLOC: Traced = Traced;

/// The places in this project's code, the innermost first.
fn place(t: &Backtrace) -> String {
    let all = t.to_string();
    let mut out: Vec<String> = Vec::new();
    let lines: Vec<&str> = all.lines().map(str::trim).collect();
    for w in lines.windows(2) {
        if let (Some((_, name)), Some(at)) = (w[0].split_once(": "), w[1].strip_prefix("at ")) {
            if at.contains("crates/") && !at.contains("examples/") && !at.contains(".cargo") {
                let at = at.rsplit_once("crates/").unwrap().1.rsplit_once(':').unwrap().0;
                let name = name.split("::").filter(|s| !s.starts_with("{{")).last().unwrap_or("");
                out.push(format!("{at} {name}"));
            }
        }
    }
    out.truncate(4);
    out.join(" < ")
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let pool = rayon::ThreadPoolBuilder::new().num_threads(4).build()?;
    let dir = std::fs::read_dir(&args[0])?.flatten().map(|f| f.path()).find(|p| p.is_dir()).unwrap();
    let file = |name: &str| std::fs::read(dir.join(format!("{name}.bin"))).ok();
    let release = u64::from_str_radix(dir.file_name().unwrap().to_str().unwrap(), 16)?;
    let keep = std::path::PathBuf::from(args.get(3).map_or("keep", |s| s));
    std::fs::create_dir_all(&keep)?;
    let base = file("base").unwrap();
    let mut e = pool.install(|| Engine::in_folder(&keep, release, Some(&base)))?.unwrap();
    drop(base);
    e.ways_at_most = usize::MAX;
    let questions = std::fs::read_to_string(&args[1])?;
    for n in args[2].split(',').map(|n| n.parse::<usize>().unwrap()) {
        let (method, request) = questions.lines().nth(n).unwrap().split_once(' ').unwrap();
        let request: Vec<u8> =
            (0..request.len() / 2).map(|i| u8::from_str_radix(&request[2 * i..][..2], 16).unwrap()).collect();
        NEXT.store(0, Relaxed);
        *PEAK.lock().unwrap() = Default::default();
        while let Answer::Wants(w) = pool.install(|| e.ask(method, &request))? {
            for name in &w {
                let data = file(name);
                pool.install(|| e.add(name, data.as_deref()))?;
            }
        }
        NEXT.store(usize::MAX, Relaxed);
        let (live, small, held) = std::mem::take(&mut *PEAK.lock().unwrap());
        println!(
            "#{n} {method}: {:.1} MB at the peak, {:.1} of it in small pieces",
            live as f64 / 1e6,
            small as f64 / 1e6
        );
        // (looking up names asks for memory too, and must not be looked up itself)
        INSIDE.set(true);
        let (mut by, mut known) = (BTreeMap::<String, (usize, usize)>::new(), HashMap::new());
        for (bytes, t) in &held {
            let at = known.entry(Arc::as_ptr(t)).or_insert_with(|| place(t)).clone();
            let x = by.entry(at).or_default();
            *x = (x.0 + bytes, x.1 + 1);
        }
        let mut by: Vec<_> = by.into_iter().collect();
        by.sort_by_key(|x| std::cmp::Reverse(x.1 .0));
        for (at, (bytes, n)) in by.iter().take(40) {
            println!("  {:6.1} MB in {n:4}  {at}", *bytes as f64 / 1e6);
        }
        drop((by, known, held));
        INSIDE.set(false);
    }
    Ok(())
}
