//! What the searches in the timetable alone take, by kind of question: memory, cycles, time. Made-up questions, always the same ones for a `SEED`.
//!   cargo run --release -p kante-client --features mem,kante-raptor/compact --example searches -- BASE KEPT [ANSWERS]
//! `BASE`: the file `base.bin` of a release. `KEPT`: a folder for what is unpacked of it, as on a phone. `ANSWERS`: what was found goes there, or is
//! compared with what is there. N (questions of each kind), SEED, THREADS, KIND (only this one), DAY.
use kante_client::Engine;
use kante_core::live::{DelayBounds, DelayIndex, DerivedSlot, LiveView, TripLive};
use kante_core::time::{Date, Secs};
use kante_core::{mem, Footpaths, StopIdx, Timetable, TripIdx};
use kante_raptor::{Journey, Onboard, Query, Router, Via, ALL_MODES};
use rayon::prelude::*;
use std::{collections::HashMap, fmt::Write, path::Path, time::Instant};

#[global_allocator]
static COUNT: mem::CountingAlloc = mem::CountingAlloc;

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n.max(1) as u64) as usize
    }
    fn secs(&mut self, a: Secs, b: Secs) -> Secs {
        a + self.below((b - a + 1) as usize) as Secs
    }
}

struct Live {
    trips: HashMap<(Date, TripIdx), TripLive>,
    bounds: DelayIndex,
    max: Secs,
    derived: DerivedSlot,
}
impl LiveView for Live {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        self.trips.get(&(date, trip))
    }
    fn max_delay(&self) -> Secs {
        self.max
    }
    fn delay_bounds(&self, date: Date) -> DelayBounds<'_> {
        self.bounds.get(date)
    }
    fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
        self.trips.iter().for_each(|(&(d, t), l)| f(d, t, l));
        true
    }
    fn derived(&self) -> Option<&DerivedSlot> {
        Some(&self.derived)
    }
}
impl Live {
    /// Every fifth trip of the day has some of everything: late, early, cancelled, stops left out.
    fn new(tt: &Timetable, day: Date, r: &mut Rng) -> Live {
        let mut trips = HashMap::new();
        for d in [day - 1, day] {
            for t in (0..tt.trips.len() as TripIdx).filter(|&t| tt.trip_active(t, d)) {
                if r.below(5) > 0 {
                    continue;
                }
                let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
                let mut late = [0, 60, 120, 180, 420, 900, 2400][r.below(7)];
                let mut l = TripLive::with_stops(n);
                for p in 0..n {
                    late = (late + r.secs(-40, 40)).max(-60);
                    l.set_arr_delay(p, late);
                    l.set_dep_delay(p, late);
                }
                match r.below(40) {
                    0 => l.cancelled = true,
                    1 => l.set_skipped(r.below(n), true),
                    2 => (n / 2..n).for_each(|p| l.set_skipped(p, true)),
                    _ => {}
                }
                trips.insert((d, t), l);
            }
        }
        let max = trips.values().flat_map(|l| l.dep_delays().max()).max().unwrap_or(0);
        let bounds = DelayIndex::build(Some(tt), trips.iter().map(|(&(d, t), l)| (d, t, l)));
        Live { trips, bounds, max, derived: DerivedSlot::default() }
    }
}

/// What the system counts as this process's own (as on a phone), in bytes; its time on all processors, in ms.
fn counted() -> (u64, f64) {
    extern "C" {
        fn clock() -> std::ffi::c_long;
    }
    // SAFETY: only reads a clock, in µs on every system this runs on.
    (mem::os().private, unsafe { clock() } as f64 / 1e3)
}

const KINDS: [&str; 16] = [
    "leave now",
    "the 12 h after",
    "earlier",
    "arrive by",
    "at once",
    "live",
    "chosen modes",
    "one via",
    "place vias",
    "three vias",
    "step-free",
    "long walks",
    "on board",
    "live, vias",
    "at night",
    "few changes",
];

type Stops = Vec<(StopIdx, Secs)>;

fn chunked(rt: &Router, base: &Query, from: Secs, total: Secs, chunks: i32) -> Vec<Journey> {
    let chunks = (chunks.min(rayon::current_num_threads() as i32) / (base.via.len() as i32 + 1)).max(1);
    let step = total / chunks;
    (0..chunks)
        .into_par_iter()
        .flat_map_iter(|k| {
            let start = from + k * step + (k > 0) as i32;
            let end = if k + 1 == chunks { from + total } else { from + (k + 1) * step };
            rt.plan(&Query { from: start, window: end - start, ..*base })
        })
        .collect()
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let num = |k: &str, or: usize| std::env::var(k).map_or(or, |n| n.parse().unwrap());
    let (n, seed, threads) = (num("N", 20), num("SEED", 1) as u64, num("THREADS", 4));
    let only = std::env::var("KIND").ok().map(|k| k.parse::<usize>().unwrap());
    let pool = rayon::ThreadPoolBuilder::new().num_threads(threads).stack_size(8 << 20).build()?;
    std::fs::create_dir_all(&args[1])?;
    let base = std::fs::read(&args[0])?;
    let release = pool.install(|| kante_client::base::read(&base))?.0;
    let e = match Engine::in_folder(Path::new(&args[1]), release, None)? {
        Some(e) => e,
        None => pool.install(|| Engine::in_folder(Path::new(&args[1]), release, Some(&base)))?.unwrap(),
    };
    drop(base);
    let (tt, rt, fp) = (&*e.app.tt, &e.app.router, &e.app.fp_normal);
    let day = tt.start_date + num("DAY", 30) as Date;
    let mut r = Rng(seed);
    let live = Live::new(tt, day, &mut Rng(7));
    // Every third way between stops is not there without steps, the others take longer.
    let mut free = Footpaths::default();
    free.off.push(0);
    for s in 0..tt.stops.len() as StopIdx {
        for (i, e) in fp.row(s).iter().enumerate().filter(|(i, _)| i % 3 != 1) {
            let mut e = *e;
            e.var_m = e.var_m.saturating_add(20 * (i % 7) as u16);
            free.edges.push(e);
        }
        free.off.push(free.edges.len() as u32);
    }
    let places: Vec<usize> = (0..tt.stations.len())
        .filter(|&s| tt.stations[s].stops.iter().any(|&s| !tt.stop_patterns(s).is_empty()))
        .collect();
    let mut big = places.clone();
    big.sort_by_key(|&s| std::cmp::Reverse(tt.stations[s].weight));
    let somewhere = |r: &mut Rng| match r.below(3) {
        0 => big[r.below(60)],
        1 => big[r.below(2000)],
        _ => places[r.below(places.len())],
    };
    let round = |st: usize, walk: Secs| -> Stops {
        let at = tt.stations[st].pos;
        let far = |s: &kante_core::Stop| (s.pos.dist_m(&at) * 1.3 / 1.3) as Secs;
        let near = tt.stops.iter().enumerate().filter(|(_, s)| !s.pos.is_none() && far(s) <= walk);
        near.map(|(i, s)| (i as StopIdx, if s.station as usize == st { 0 } else { far(s) + 30 })).collect()
    };
    // (what is worked out once for a timetable is not of a search)
    pool.install(|| {
        for f in [fp, &free] {
            rt.prepare_footpaths(f);
        }
    });
    let open = mem::heap();
    let line = |b: usize| format!("{:.1}", mem::mb(b));
    let mut said = String::new();
    println!("open: {} MB; {threads} threads", line(open));
    println!(
        "{:14} {:>8} {:>8} {:>8} | {:>7} {:>7} {:>7} {:>7}",
        "kind", "search", "most", "kept MB", "cpu 1st", "again", "ms 1st", "again"
    );
    let (mut worst, mut sum) = (0, [0f64; 4]);
    for (kind, name) in KINDS.iter().enumerate() {
        let (mut most, mut all, mut kept, mut took, mut found) = (0, 0, 0, [0f64; 4], 0);
        for i in 0..n {
            let (a, b) = (somewhere(&mut r), somewhere(&mut r));
            let walk = r.secs(300, 1100);
            let (acc, egr) = (round(a, walk), round(b, walk));
            let mut from = r.secs(5 * 3600, 21 * 3600);
            let when = day + r.secs(0, 1);
            let stops = [0, 1, 2].map(|_| somewhere(&mut r));
            let walks = stops.map(|s| round(s, 600));
            let (stay, sel, modes) = (r.secs(0, 3) * 600, r.below(4), r.below(5));
            let trip = loop {
                let t = r.below(tt.trips.len()) as TripIdx;
                if tt.trip_active(t, when) && tt.trip_times(t).len() > 6 {
                    break t;
                }
            };
            if only.is_some_and(|k| k != kind) || a == b {
                continue;
            }
            let mut q = Query {
                transfer_margin: [0, 120, 300][i % 3],
                max_transfers: 14,
                ..Query::new(when, from, &acc, &egr, fp)
            };
            let station = |j: usize| Via {
                stops: &tt.stations[stops[j]].stops,
                stay,
                arrive: &walks[j],
                leave: &walks[j],
                ..Default::default()
            };
            let place = |j: usize| Via { stay, arrive: &walks[j], leave: &walks[j], ..Default::default() };
            let (one, two) = ([station(0)], [place(0), if sel < 2 { station(1) } else { place(1) }]);
            let three = [station(0), place(1), station(2)];
            let late: Vec<Secs> = acc.iter().map(|&(_, w)| if w > 400 { 900 } else { 0 }).collect();
            let mut total = 4 * 3600;
            match kind {
                1 => (from, total) = (from + 4 * 3600 + 1, 12 * 3600 - 1),
                2 => total = 6 * 3600,
                3 => q.max_arr = Some(from + total),
                4 => total = 0,
                5 => (q.live, q.date) = (Some(&live as _), day),
                6 => q.modes = [1, 1 << 7 | 1, ALL_MODES & !4, ALL_MODES & !1, 6][modes],
                7 => q.via = &one,
                8 => q.via = &two,
                9 => q.via = &three,
                10 => (q.footpaths, q.walk_speed, q.transfer_margin) = (&free, 0.8, 300),
                11 => q.access_late = &late,
                12 => {
                    let t = tt.trip_times(trip);
                    let next = 1 + sel % (t.len() / 2 - 1);
                    (from, total) = (t.arr(next), 0);
                    q.onboard = Some(Onboard { trip, date: when, next_pos: next as u16 });
                    q.live = (sel == 0).then_some(&live as _);
                }
                13 => (q.live, q.date, q.via) = (Some(&live as _), day, if sel == 0 { &two[..] } else { &one }),
                14 => from = r.secs(22 * 3600, 27 * 3600),
                15 => q.max_transfers = sel as u8,
                _ => {}
            }
            q.from = from;
            // The first time without anything that a search before has left, then once more.
            rt.prepare(day + 60);
            kante_core::pool::trim(std::time::Duration::ZERO);
            let mut was = Vec::new();
            for again in [0, 1] {
                let before = mem::heap();
                mem::reset_peak();
                let (c, t) = (counted(), Instant::now());
                let js = pool.install(|| {
                    let rides = (!q.via.is_empty()).then(|| rt.ride_bounds(q.footpaths, q.egress, q.via));
                    let q = Query { rides: rides.as_deref(), ..q };
                    if total == 0 {
                        rt.plan(&q)
                    } else {
                        chunked(rt, &q, from, total, 4)
                    }
                });
                took[2 + again] += t.elapsed().as_secs_f64() * 1e3;
                took[again] += counted().1 - c.1;
                let peak = mem::heap_peak();
                (most, all) = (most.max(peak.saturating_sub(before)), all.max(peak.saturating_sub(open)));
                kept = kept.max(mem::heap().saturating_sub(open));
                anyhow::ensure!(again == 0 || js == was, "{name} {i}: another answer the second time");
                was = js;
            }
            found += was.len();
            let mut h = kante_core::util::Fnv::new();
            h.bytes(format!("{was:?}").as_bytes());
            writeln!(said, "{kind} {i} {} {:016x}", was.len(), h.0)?;
        }
        if only.is_some_and(|k| k != kind) {
            continue;
        }
        let of = took.map(|t| t / n as f64);
        (0..4).for_each(|i| sum[i] += of[i]);
        worst = worst.max(all);
        println!(
            "{name:14} {:>8} {:>8} {:>8} | {:7.1} {:7.1} {:7.1} {:7.1}   {found} journeys",
            line(most),
            line(all),
            line(kept),
            of[0],
            of[1],
            of[2],
            of[3]
        );
        #[cfg(feature = "stats")]
        println!("    {:?}", pool.install(kante_raptor::stats::take));
    }
    let [a, b, c, d] = sum.map(|s| s / if only.is_some() { 1. } else { KINDS.len() as f64 });
    println!(
        "all: at most {} MB; mean {a:.1} {b:.1} {c:.1} {d:.1}; private {} MB",
        line(worst),
        counted().0 / 1_000_000
    );
    if let Some(file) = args.get(2) {
        match std::fs::read_to_string(file) {
            Ok(was) => {
                anyhow::ensure!(was.lines().count() == said.lines().count(), "another number of answers in {file}");
                let other: Vec<_> = was.lines().zip(said.lines()).filter(|(a, b)| a != b).map(|(_, b)| b).collect();
                println!(
                    "{} questions, {} answered other than in {file}: {:?}",
                    said.lines().count(),
                    other.len(),
                    &other[..other.len().min(12)]
                );
            }
            Err(_) => std::fs::write(file, said)?,
        }
    }
    Ok(())
}
