//! Developer tool for the geocoder: build | query | repl | samples | bench | stats.

use anyhow::{bail, Context, Result};
use kante_core::{io, BBox, LatLon, Timetable, TIMETABLE_SCHEMA};
use kante_search::{Hit, SearchIndex};
use std::{
    io::{BufRead, Write},
    path::PathBuf,
    time::Instant,
};

const BERN: (f64, f64) = (46.9488, 7.4391);
fn root() -> PathBuf {
    let mut d = std::env::current_dir().unwrap_or_default();
    while !d.join("data/raw").is_dir() {
        if !d.pop() {
            return PathBuf::from(".");
        }
    }
    d
}
struct Args {
    flags: Vec<(String, String)>,
    rest: Vec<String>,
}
impl Args {
    fn parse(mut it: impl Iterator<Item = String>) -> Self {
        let (mut flags, mut rest) = (Vec::new(), Vec::new());
        while let Some(x) = it.next() {
            if let Some(name) = x.strip_prefix("--") {
                flags.push((name.into(), it.next().unwrap_or_default()));
            } else {
                rest.push(x);
            }
        }
        Self { flags, rest }
    }
    fn get(&self, name: &str) -> Option<&str> {
        self.flags.iter().find(|f| f.0 == name).map(|f| f.1.as_str())
    }
    fn path(&self, name: &str, default: &str) -> PathBuf {
        self.get(name).map(PathBuf::from).unwrap_or_else(|| root().join(default))
    }
}
fn latlon(s: &str) -> Result<LatLon> {
    let (a, b) = s.split_once(',').context("expected lat,lon")?;
    Ok(LatLon::from_deg(a.trim().parse()?, b.trim().parse()?))
}
fn rss_mb() -> (f64, f64) {
    let s = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
    let get = |k: &str| {
        s.lines()
            .find(|l| l.starts_with(k))
            .and_then(|l| l.split_whitespace().nth(1))
            .and_then(|v| v.parse::<f64>().ok())
            .unwrap_or(0.0)
            / 1024.0
    };
    (get("VmRSS:"), get("VmHWM:"))
}
fn load(a: &Args) -> Result<SearchIndex> {
    let (p, (before, _), t) = (a.path("index", "data/built/search.bin"), rss_mb(), Instant::now());
    let ix = kante_search::load(&p)?;
    eprintln!("loaded {} in {:.2}s, +{:.0} MB resident", p.display(), t.elapsed().as_secs_f32(), rss_mb().0 - before);
    Ok(ix)
}
fn show(hits: &[Hit], near: Option<LatLon>) {
    for (i, h) in hits.iter().enumerate() {
        let (dist, sep) = (
            near.map(|n| format!("  {:.1} km", n.dist_m(&h.pos) / 1000.0)).unwrap_or_default(),
            if h.detail.is_empty() { "" } else { " — " },
        );
        println!(
            "  {}. [{:7}] {}{sep}{}  ({:.5},{:.5})  score {:.1}{dist}  {}",
            i + 1,
            format!("{:?}", h.kind),
            h.name,
            h.detail,
            h.pos.lat_deg(),
            h.pos.lon_deg(),
            h.score,
            h.id
        );
    }
    if hits.is_empty() {
        println!("  (nothing)");
    }
}
fn timed_query(ix: &SearchIndex, q: &str, near: Option<LatLon>, limit: usize) -> (Vec<Hit>, f64) {
    let (hits, mut best) = (ix.search(q, near, limit), f64::MAX);
    for _ in 0..5 {
        let t = Instant::now();
        std::hint::black_box(ix.search(q, near, limit));
        best = best.min(t.elapsed().as_secs_f64() * 1e6);
    }
    (hits, best)
}
fn cmd_build(a: &Args) -> Result<()> {
    let (tt_path, pbf, out) = (
        a.path("tt", "data/built/timetable.bin"),
        a.path("pbf", "data/raw/osm/switzerland-latest.osm.pbf"),
        a.path("out", "data/built/search.bin"),
    );
    let bbox = a
        .get("bbox")
        .map(|s| -> Result<BBox> {
            let v: Vec<f64> = s.split(',').map(|x| x.trim().parse()).collect::<Result<_, _>>()?;
            if v.len() != 4 {
                bail!("--bbox minlat,minlon,maxlat,maxlon");
            }
            Ok(BBox::from_deg(v[0], v[1], v[2], v[3]))
        })
        .transpose()?;
    let (mut tt, t) = (Timetable::default(), Instant::now());
    if tt_path.exists() {
        tt = io::load(&tt_path, TIMETABLE_SCHEMA)?;
        eprintln!("timetable {} loaded in {:.1}s", tt_path.display(), t.elapsed().as_secs_f32());
    } else {
        eprintln!("warning: {} not found — building without stations", tt_path.display());
    }
    let tt = Timetable { feed_version: tt.feed_version, stations: tt.stations, ..Timetable::default() };
    let (t, pics, pbfs) = (
        Instant::now(),
        a.path("pictures", "data/raw/wikidata/pictures.tsv"),
        [pbf].into_iter().filter(|p| p.exists()).collect::<Vec<_>>(),
    );
    let ix = kante_search::build_with(
        &tt,
        &pbfs,
        bbox,
        &Default::default(),
        pics.exists().then_some(pics.as_path()),
        &mut |l| eprintln!("  {l}"),
    )?;
    let (build_s, (_, peak), t) = (t.elapsed().as_secs_f32(), rss_mb(), Instant::now());
    kante_search::save(&out, &ix)?;
    println!(
        "index build {build_s:.1}s (peak process memory {peak:.0} MB), saved {} ({:.1} MB) in {:.1}s\n{:#?}",
        out.display(),
        std::fs::metadata(&out)?.len() as f64 / 1e6,
        t.elapsed().as_secs_f32(),
        ix.stats()
    );
    Ok(())
}
fn cmd_samples(a: &Args) -> Result<()> {
    let (ix, bern) = (load(a)?, Some(LatLon::from_deg(BERN.0, BERN.1)));
    let cases = [
        ("bern", None),
        ("bern bah", None),
        ("zurich", None),
        ("zürich hb", None),
        ("geneve aero", None),
        ("bundesgasse 3 bern", None),
        ("bundesplatz", None),
        ("bahnhofstrasse 10 zurich", None),
        ("zytglogge", None),
        ("inselspital", None),
        ("uni bern", None),
        ("wankdorf", None),
        ("jungfraujoch", None),
        ("luzern verkehrshaus", None),
        ("coop", bern),
        ("kornhausplatz 18", None),
        ("hirschengrabn", None),
        ("migros", bern),
        ("bahnhof", bern),
        ("b", None),
        ("be", None),
        ("bahnhofstrasse 10 8001", None),
        ("3 rue du mont-blanc genève", None),
        ("bundesgasse 3", None),
        ("bundesgasse", None),
        ("bahnhof bern", None),
        ("zuerich hbf", None),
        ("genf", None),
        ("geneva airport", None),
        ("st gallen", None),
        ("sankt gallen", None),
        ("bahnhofstr 10 zurich", None),
        ("zurihc hb", None),
        ("matterhorn", None),
        ("gurten", None),
        ("3011", None),
    ];
    for (q, near) in cases {
        let (hits, us) = timed_query(&ix, q, near, 5);
        println!("{q:?}{}  [{us:.0} µs]", if near.is_some() { " near Bern station" } else { "" });
        show(&hits, near);
    }
    for (lat, lon) in [(46.94658, 7.44414), (46.9488, 7.4391), (46.9470, 7.4520), (46.5475, 7.9851), (47.3769, 8.5417)]
    {
        let (p, t) = (LatLon::from_deg(lat, lon), Instant::now());
        let h = ix.reverse(p);
        for _ in 0..1000 {
            std::hint::black_box(ix.reverse(p));
        }
        let us = t.elapsed().as_secs_f64() * 1e3;
        match h {
            Some(h) => {
                println!("reverse({lat},{lon}) → {} — {}  ({:.0} m, {})  [{us:.1} µs]", h.name, h.detail, h.score, h.id)
            }
            None => println!("reverse({lat},{lon}) → nothing  [{us:.1} µs]"),
        }
    }
    Ok(())
}
fn percentiles(label: &str, mut v: Vec<f64>) {
    if v.is_empty() {
        return;
    }
    v.sort_by(f64::total_cmp);
    let p = |q: f64| v[((v.len() - 1) as f64 * q) as usize];
    println!(
        "{label:42} n={:5}  median {:7.1} µs  p90 {:7.1}  p99 {:7.1}  max {:8.1}  mean {:7.1}",
        v.len(),
        p(0.5),
        p(0.9),
        p(0.99),
        v[v.len() - 1],
        v.iter().sum::<f64>() / v.len() as f64
    );
}
fn cmd_bench(a: &Args) -> Result<()> {
    let (ix, n, mut seed) =
        (load(a)?, a.get("n").map(str::parse).transpose()?.unwrap_or(5000), 0x9E37_79B9_7F4A_7C15u64);
    let mut below = |m: usize| {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        (seed % m.max(1) as u64) as usize
    };
    let (st, prefix) = (ix.stats(), |s: &str, c: usize| -> String { s.chars().take(c).collect() });
    let run = |q: &str, near: Option<LatLon>| {
        let t = Instant::now();
        std::hint::black_box(ix.search(q, near, 10));
        t.elapsed().as_secs_f64() * 1e6
    };
    let labels = [
        "random prefix of a real name",
        "random prefix + position",
        "1-letter prefix",
        "2-letter prefix",
        "1-letter prefix + position",
        "2-letter prefix + position",
        "whole name",
        "name with one wrong letter",
        "full address (street no, postcode town)",
        "address while typing",
    ];
    let mut buckets: [Vec<f64>; 10] = std::array::from_fn(|_| Vec::new());
    for _ in 0..n {
        let name =
            ix.doc_name(if below(2) == 0 { below(ix.doc_count() / 20 + 1) } else { below(ix.doc_count()) }).to_string();
        let len = name.chars().count();
        if len == 0 {
            continue;
        }
        let (q, p1, p2) = (prefix(&name, 1 + below(len)), prefix(&name, 1), prefix(&name, 2));
        let near = loop {
            if let Some(h) = ix.search(ix.doc_name(below(ix.doc_count() / 10 + 1)), None, 1).into_iter().next() {
                break h.pos;
            }
        };
        let mut chars: Vec<char> = name.chars().collect();
        let i = below(chars.len());
        chars[i] = 'x';
        let typo: String = chars.into_iter().collect();
        for (k, (s, np)) in [
            (&q, None),
            (&q, Some(near)),
            (&p1, None),
            (&p2, None),
            (&p1, Some(near)),
            (&p2, Some(near)),
            (&name, None),
            (&typo, None),
        ]
        .into_iter()
        .enumerate()
        {
            buckets[k].push(run(s, np));
        }
        if let Some(h) = (st.houses > 0).then(|| ix.resolve(&format!("addr:{}", 2 * below(st.houses)))).flatten() {
            buckets[8].push(run(&format!("{} {}", h.name, h.detail), None));
            buckets[9].push(run(&prefix(&h.name, 1 + below(h.name.chars().count())), None));
        }
    }
    println!("search latency, single thread, limit 10:");
    for (label, b) in labels.into_iter().zip(buckets) {
        percentiles(label, b);
    }
    let (mut rev, mut found) = (Vec::new(), 0);
    for _ in 0..n * 4 {
        let base = if st.houses > 0 && below(4) != 0 {
            ix.resolve(&format!("addr:{}", 2 * below(st.houses))).map(|h| h.pos)
        } else {
            loop {
                if let Some(h) = ix.search(ix.doc_name(below(ix.doc_count() / 10 + 1)), None, 1).into_iter().next() {
                    break Some(h.pos);
                }
            }
        };
        let Some(b) = base else { continue };
        let (p, t) =
            (LatLon { lat: b.lat + below(6000) as i32 - 3000, lon: b.lon + below(9000) as i32 - 4500 }, Instant::now());
        let r = std::hint::black_box(ix.reverse(p));
        rev.push(t.elapsed().as_secs_f64() * 1e6);
        found += usize::from(r.is_some());
    }
    println!("reverse geocoding ({found} of {} answered):", rev.len());
    percentiles("reverse", rev);
    let (rss, peak) = rss_mb();
    println!(
        "process memory: {rss:.0} MB resident, {peak:.0} MB peak; index heap {:.0} MB",
        st.heap_bytes as f64 / 1e6
    );
    Ok(())
}
fn cmd_repl(a: &Args) -> Result<()> {
    let ix = load(a)?;
    let prompt = || {
        eprint!("> ");
        std::io::stderr().flush().ok();
    };
    prompt();
    for line in std::io::stdin().lock().lines() {
        let line = line?;
        let line = line.trim();
        if let Some(r) = line.strip_prefix("r ") {
            match latlon(r) {
                Ok(p) => {
                    let (t, h) = (Instant::now(), ix.reverse(p));
                    println!("  [{:.1} µs]", t.elapsed().as_secs_f64() * 1e6);
                    show(h.as_slice(), Some(p));
                }
                Err(e) => println!("  {e}"),
            }
        } else if let Some(id) = line.strip_prefix("id ") {
            show(ix.resolve(id.trim()).as_slice(), None);
        } else if !line.is_empty() {
            let (near, q) = line
                .strip_prefix('@')
                .and_then(|r| r.split_once(' '))
                .map_or((None, line), |(pos, q)| (latlon(pos).ok(), q));
            let (hits, us) = timed_query(&ix, q, near, 8);
            println!("  [{us:.0} µs]");
            show(&hits, near);
        }
        prompt();
    }
    Ok(())
}
fn main() -> Result<()> {
    let mut argv = std::env::args().skip(1);
    let (cmd, a) = (argv.next().unwrap_or_default(), Args::parse(argv));
    match cmd.as_str() {
        "build" => cmd_build(&a),
        "repl" => cmd_repl(&a),
        "samples" => cmd_samples(&a),
        "bench" => cmd_bench(&a),
        "query" => {
            let (ix, near, limit, q) = (
                load(&a)?,
                a.get("near").map(latlon).transpose()?,
                a.get("limit").map(str::parse).transpose()?.unwrap_or(8),
                a.rest.join(" "),
            );
            let (hits, us) = timed_query(&ix, &q, near, limit);
            println!("{q:?}  [{us:.0} µs]");
            show(&hits, near);
            Ok(())
        }
        "stats" => {
            let ix = load(&a)?;
            println!("{:#?}\ntimetable feed {:?}, {} stations", ix.stats(), ix.feed_version(), ix.station_count());
            Ok(())
        }
        _ => {
            eprintln!("usage: search-cli build|query|repl|samples|bench|stats");
            Ok(())
        }
    }
}
