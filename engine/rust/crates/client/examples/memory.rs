//! How much memory the engine in an app takes, and for what: runs a file of questions over the files of a release.
//!   cargo run --release -p kante-client --features mem --example memory -- FILES QUESTIONS [LIVE] [ANSWERS]
//! `QUESTIONS`: lines of a method and its request in hex (engine/client/questions.mjs). `LIVE`: a folder with what the server had under `/live/`.
//! `ANSWERS`: the answers go there, or are compared with those that are there. THREADS (4), EACH=1: a line for each question, WAYS: `Engine::ways_at_most`,
//! FETCH=http://…/client: where files that are not there come from. A question whose files cannot be had is left out.
//! With QUESTIONS.kinds beside it (examples/questions.rs) the most of each kind.
use kante_answer::pb;
use kante_client::{Answer, Engine};
use kante_core::mem;
use prost::Message;
use std::{fmt::Write, path::Path, sync::atomic::Ordering::Relaxed, time::Instant};

#[global_allocator]
#[cfg(not(feature = "straight"))]
static COUNT: mem::CountingAlloc = mem::CountingAlloc;
#[cfg(feature = "straight")]
#[global_allocator]
static COUNT: mem::Counting<kante_core::large::Straight> = mem::Counting(kante_core::large::Straight);

fn hex(s: &str) -> Vec<u8> {
    (0..s.len() / 2).map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap()).collect()
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let files = Path::new(&args[0]);
    let release = std::fs::read_dir(files)?.filter_map(|e| e.ok()).find(|e| e.path().is_dir()).unwrap().path();
    let live = args.get(2).filter(|s| !s.is_empty()).map(Path::new);
    let threads = std::env::var("THREADS").map_or(4, |n| n.parse().unwrap());
    let pool = rayon::ThreadPoolBuilder::new().num_threads(threads).build()?;
    let read = |name: &str| {
        if name.starts_with("live/") || name.starts_with("occupancy/") {
            let file = live?.join(name.trim_start_matches("live/"));
            let data = std::fs::read(&file).ok();
            if data.is_none() {
                eprintln!("no {}", file.display());
            }
            return data;
        }
        let file = release.join(format!("{name}.bin"));
        if let (false, Ok(from)) = (file.exists(), std::env::var("FETCH")) {
            let url = format!("{from}/{}/{name}.bin", release.file_name().unwrap().to_string_lossy());
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            let done = std::process::Command::new("curl").args(["-sf", "-o"]).arg(&file).arg(url).status().unwrap();
            if !done.success() {
                let _ = std::fs::remove_file(&file);
            }
        }
        std::fs::read(&file).ok()
    };
    // What the system says is this program's own, looked at every other millisecond.
    let own = std::sync::Arc::new(std::sync::atomic::AtomicU64::new(0));
    let seen = own.clone();
    std::thread::spawn(move || loop {
        seen.fetch_max(mem::os().private, Relaxed);
        std::thread::sleep(std::time::Duration::from_millis(2));
    });
    let none = mem::heap();
    mem::reset_peak();
    let t = Instant::now();
    // KEEP: a folder for what is unpacked, as on a phone; REST=1: a pause after every tenth question.
    let mut e = match std::env::var_os("KEEP") {
        None => pool.install(|| Engine::new(&read("base").unwrap()))?,
        Some(f) => {
            let id = u64::from_str_radix(release.file_name().unwrap().to_str().unwrap(), 16)?;
            match pool.install(|| Engine::in_folder(Path::new(&f), id, None))? {
                Some(e) => e,
                None => pool.install(|| Engine::in_folder(Path::new(&f), id, Some(&read("base").unwrap())))?.unwrap(),
            }
        }
    };
    let of = |b: usize| mem::mb(b.saturating_sub(none));
    println!(
        "open: {:.0} MB, at most {:.0}, {:.2} s; {}",
        of(mem::heap()),
        of(mem::heap_peak()),
        t.elapsed().as_secs_f64(),
        mem::line()
    );
    // Again in the same process, as an app does that was put to rest.
    if let Some(f) = std::env::var_os("KEEP") {
        let id = u64::from_str_radix(release.file_name().unwrap().to_str().unwrap(), 16)?;
        drop(e);
        mem::reset_peak();
        let t = Instant::now();
        e = pool.install(|| Engine::in_folder(Path::new(&f), id, None))?.unwrap();
        let (now, most) = (of(mem::heap()), of(mem::heap_peak()));
        println!("again: {now:.0} MB, at most {most:.0}, {:.3} s", t.elapsed().as_secs_f64());
    }
    if let Ok(n) = std::env::var("WAYS") {
        e.ways_at_most = n.parse()?;
    }
    if std::env::var_os("SIZES").is_some() {
        let tt = &e.app.tt;
        let strings = |v: &mut dyn Iterator<Item = usize>| v.sum::<usize>();
        for (what, n, bytes) in [
            ("trips", tt.trips.len(), tt.trips.heap_bytes()),
            ("trip_times", tt.trip_times.len(), tt.trip_times.heap_bytes()),
            ("times", tt.times.len(), tt.times.heap_bytes()),
            ("strings", tt.strings.len(), tt.strings.heap_bytes()),
            ("service_bits", tt.service_bits.len(), tt.service_bits.heap_bytes()),
            ("patterns", tt.patterns.len(), tt.patterns.capacity() * size_of_val(&tt.patterns[0])),
            ("pattern_stops", tt.pattern_stops.len(), tt.pattern_stops.heap_bytes()),
            ("stop_patterns", tt.stop_patterns.len(), tt.stop_patterns.heap_bytes()),
            ("continuations", tt.continuations.len(), tt.continuations.heap_bytes()),
            (
                "transfers",
                tt.official_transfers.len(),
                tt.official_transfers.capacity() * size_of_val(&tt.official_transfers[0]),
            ),
            ("lines", tt.lines.len(), tt.lines.capacity() * size_of_val(&tt.lines[0])),
            (
                "stops",
                tt.stops.len(),
                tt.stops.capacity() * size_of_val(&tt.stops[0])
                    + strings(&mut tt.stops.iter().map(|s| {
                        s.gtfs_id.capacity() + s.sloid.capacity() + s.label.capacity() + s.sectors.capacity()
                    })),
            ),
            (
                "stations",
                tt.stations.len(),
                tt.stations.capacity() * size_of_val(&tt.stations[0])
                    + strings(
                        &mut tt
                            .stations
                            .iter()
                            .map(|s| s.gtfs_id.capacity() + s.name.capacity() + s.stops.capacity() * 4),
                    ),
            ),
            ("ids", tt.trips.len(), tt.ids.as_ref().map_or(0, |i| i.keys.heap_bytes() + i.numbers.heap_bytes())),
            ("footpaths", e.app.fp_normal.edges.len(), e.app.fp_normal.edges.heap_bytes()),
            (
                "station_norm",
                e.app.station_norm.len(),
                strings(&mut e.app.station_norm.iter().map(|k| k.capacity() + 24)),
            ),
        ] {
            println!("  {:6.1} MB {n:9} {what}", mem::mb(bytes));
        }
        let (a, b) = tt.times.iter().fold((i32::MAX, i32::MIN), |(a, b), &t| (a.min(t), b.max(t)));
        println!("  times from {a} to {b}");
        for (what, bytes) in e.parts() {
            println!("  {:6.1} MB  {what}", mem::mb(bytes));
        }
        return Ok(());
    }
    if live.is_some() {
        mem::reset_peak();
        let now = read("live/now");
        let clock = std::env::var("NOW").ok().map(|t| t.parse().unwrap());
        pool.install(|| e.live(now.as_deref(), clock))?;
        drop(now);
        println!("live data: {:.0} MB, at most {:.0}", of(mem::heap()), of(mem::heap_peak()));
    }
    let kinds = std::fs::read_to_string(format!("{}.kinds", args[1])).unwrap_or_default();
    let kinds: Vec<&str> = kinds.lines().collect();
    let mut by_kind = std::collections::BTreeMap::<&str, Vec<(usize, usize, f64, u64)>>::new();
    let (mut took, mut most, mut said, mut fixed) = (Vec::new(), 0, Said::new(args.get(3))?, 0);
    for (n, line) in std::fs::read_to_string(&args[1])?.lines().enumerate() {
        let (method, request) = line.split_once(' ').unwrap();
        if method == "Due" {
            continue;
        }
        let request = hex(request);
        mem::reset_peak();
        own.store(mem::os().private, Relaxed);
        let (mut ms, mut rounds) = (0., 0);
        let answer = loop {
            let t = Instant::now();
            let a = pool.install(|| e.ask(method, &request));
            ms += t.elapsed().as_secs_f64() * 1e3;
            rounds += 1;
            match a {
                Ok(Answer::Wants(w)) if w.iter().any(|w| w == "server") => {
                    e.give_up();
                    break "elsewhere".into();
                }
                Ok(Answer::Wants(w)) => {
                    let mut gone = None;
                    for name in &w {
                        let data = read(name);
                        // (the days' forecast and learned times may be missing)
                        if data.is_none() && !name.starts_with("live/") && !name.starts_with("occupancy/") {
                            gone = Some(name);
                            break;
                        }
                        let t = Instant::now();
                        pool.install(|| e.add(name, data.as_deref()))?;
                        ms += t.elapsed().as_secs_f64() * 1e3;
                    }
                    if let Some(name) = gone {
                        e.give_up();
                        break format!("no file {name}");
                    }
                }
                Ok(Answer::Done(m)) => {
                    let m = if method == "Plan" {
                        let mut m = pb::PlanResponse::decode(&m[..])?;
                        m.took_ms = 0.;
                        m.encode_to_vec()
                    } else {
                        m
                    };
                    let mut s = String::new();
                    m.iter().for_each(|b| write!(s, "{b:02x}").unwrap());
                    break s;
                }
                Ok(Answer::Refused(s)) => break format!("{:?}: {}", s.code, s.message),
                Err(why) => {
                    e.give_up();
                    break format!("failed: {why:#}");
                }
            }
        };
        if let (Some(k), false) = (kinds.get(n), answer.starts_with("no file")) {
            by_kind.entry(k).or_default().push((
                mem::heap_peak().saturating_sub(none),
                e.ways(),
                ms,
                own.load(Relaxed),
            ));
        }
        said.line(&format!("{method} {answer}"))?;
        drop(answer);
        most = most.max(mem::heap_peak());
        if method == "Plan" {
            took.push(ms);
        }
        if std::env::var_os("EACH").is_some() {
            println!(
                "{n} {method}: {ms:.0} ms, {rounds} rounds, {} ways, {:.0} MB, at most {:.0}, system {:.0}; {}",
                e.ways(),
                of(mem::heap()),
                of(mem::heap_peak()),
                mem::mb(own.load(Relaxed)),
                mem::scratch_line()
            );
        }
        if std::env::var_os("REST").is_some() && n % 10 == 9 {
            let (was, t) = (mem::heap(), Instant::now());
            pool.install(|| e.rest());
            println!(
                "rest: {:.0} → {:.0} MB in {:.0} ms; {}",
                of(was),
                of(mem::heap()),
                t.elapsed().as_secs_f64() * 1e3,
                mem::line()
            );
        }
        fixed = mem::heap();
    }
    took.sort_by(f64::total_cmp);
    println!("after the questions: {:.0} MB, at most {:.0}; {}", of(fixed), of(most), mem::scratch_line());
    println!(
        "trips: half within {:.0} ms, 90 % within {:.0} ms; {}",
        took[took.len() / 2],
        took[took.len() * 9 / 10],
        mem::line()
    );
    for (kind, mut v) in by_kind {
        v.sort_unstable_by_key(|x| x.0);
        let (n, ways, half) = (v.len(), v.iter().map(|x| x.1).max().unwrap(), v[v.len() / 2].0);
        let ms = v.iter().map(|x| x.2).sum::<f64>() / n as f64;
        let most = mem::mb(v[n - 1].0);
        let system = mem::mb(v.iter().map(|x| x.3).max().unwrap());
        println!(
            "{kind:>12}: {n:3}, at most {most:.0} MB (system {system:.0}), half {:.0} MB, up to {ways} ways, {ms:.0} ms",
            mem::mb(half)
        );
    }
    for (what, bytes) in e.parts() {
        println!("  {:6.1} MB  {what}", mem::mb(bytes));
    }
    said.done()?;
    Ok(())
}

/// The answers are written to a file at once, or compared with those in it: kept in memory they would count as the engine's.
struct Said {
    file: String,
    was: Option<std::io::Lines<std::io::BufReader<std::fs::File>>>,
    to: Option<std::fs::File>,
    n: usize,
    other: Vec<usize>,
}
impl Said {
    fn new(file: Option<&String>) -> anyhow::Result<Said> {
        use std::io::BufRead;
        let file = file.cloned().unwrap_or_default();
        let was = std::fs::File::open(&file).ok().map(|f| std::io::BufReader::new(f).lines());
        let to = if was.is_none() && !file.is_empty() { Some(std::fs::File::create(&file)?) } else { None };
        Ok(Said { file, was, to, n: 0, other: Vec::new() })
    }
    fn line(&mut self, line: &str) -> anyhow::Result<()> {
        use std::io::Write;
        if let Some(was) = &mut self.was {
            if was.next().transpose()?.as_deref() != Some(line) {
                self.other.push(self.n);
            }
        }
        if let Some(to) = &mut self.to {
            to.write_all(line.as_bytes())?;
            to.write_all(b"\n")?;
        }
        self.n += 1;
        Ok(())
    }
    fn done(mut self) -> anyhow::Result<()> {
        if let Some(was) = &mut self.was {
            anyhow::ensure!(was.next().is_none(), "another number of answers in {}", self.file);
            println!("{} answers, {} other than in {}: {:?}", self.n, self.other.len(), self.file, self.other);
        }
        Ok(())
    }
}
