//! Developer CLI for kante-raptor on the built national timetable.
//! Subcommands: plan, onboard, departures, vehicles, bench, bounds-check, stats, continuations.

use anyhow::{anyhow, bail, Context, Result};
use kante_core::geo::BBox;
use kante_core::time::{self, Date, Secs};
use kante_core::*;
use kante_raptor::{crowfly_footpaths, Journey, Leg, Onboard, Query, Router};
use rustc_hash::FxHashMap;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Instant;

fn hhmm(s: Secs) -> String {
    let (day, r) = (s.div_euclid(86_400), s.rem_euclid(86_400));
    let base = if r % 60 != 0 { format!("{:02}:{:02}:{:02}", r / 3600, r % 3600 / 60, r % 60) } else { format!("{:02}:{:02}", r / 3600, r % 3600 / 60) };
    if day == 0 { base } else { format!("{base}{day:+}d") }
}

fn parse_time(s: &str) -> Result<Secs> {
    let full = if s.matches(':').count() == 1 { format!("{s}:00") } else { s.to_string() };
    time::parse_hms(&full).ok_or_else(|| anyhow!("bad time {s:?}"))
}

struct Ctx {
    rt: Router,
    fp: Footpaths,
}

impl Ctx {
    fn tt(&self) -> &Timetable { self.rt.timetable() }

    fn station(&self, name: &str) -> Result<StationIdx> {
        let tt = self.tt();
        if let Some((i, _)) = tt.stations.iter().enumerate().filter(|(_, s)| s.name == name).max_by_key(|(_, s)| s.weight) {
            return Ok(i as StationIdx);
        }
        let lower = name.to_lowercase();
        let mut near: Vec<_> = tt.stations.iter().filter(|s| s.name.to_lowercase().contains(&lower)).collect();
        near.sort_by_key(|s| std::cmp::Reverse(s.weight));
        bail!("no station named {name:?}; similar: {:?}", near.iter().take(8).map(|s| s.name.as_str()).collect::<Vec<_>>())
    }

    fn stop_name(&self, s: StopIdx) -> String {
        let st = &self.tt().stops[s as usize];
        let name = &self.tt().stations[st.station as usize].name;
        match (st.label.is_empty(), st.sectors.is_empty()) {
            (true, _) => name.clone(),
            (false, true) => format!("{name} [{}]", st.label),
            (false, false) => format!("{name} [{} {}]", st.label, st.sectors),
        }
    }

    fn trip_name(&self, t: TripIdx) -> String {
        let (tt, line, tr) = (self.tt(), self.tt().trip_line(t), &self.tt().trips[t as usize]);
        let nr = tt.str(tr.short_name);
        let cat = if line.category.is_empty() || line.name.starts_with(&line.category) { String::new() } else { format!("{} ", line.category) };
        format!("{cat}{}{} → {}", line.name, if nr.is_empty() { String::new() } else { format!(" ({nr})") }, tt.str(tr.headsign))
    }

    fn ends(&self, station: StationIdx, near: usize) -> Vec<(StopIdx, Secs)> {
        let (tt, st) = (self.tt(), &self.tt().stations[station as usize]);
        if near == 0 {
            return st.stops.iter().map(|&s| (s, 0)).collect();
        }
        let b = BBox::around(st.pos, 1500.0);
        let mut v: Vec<_> = tt.stops.iter().enumerate().filter(|(_, s)| b.contains(&s.pos)).map(|(i, s)| (s.pos.dist_m(&st.pos), i as StopIdx)).collect();
        v.sort_by(|a, b| a.0.total_cmp(&b.0));
        v.truncate(near);
        v.into_iter().map(|(d, s)| (s, (d * 1.35 / 1.3) as Secs + 30)).collect()
    }

    fn print_journey(&self, j: &Journey, qdate: Date) {
        let (tt, d) = (self.tt(), j.arr - j.dep);
        println!("{} → {}   {}:{:02}   {} change{}", hhmm(j.dep), hhmm(j.arr), d / 3600, d % 3600 / 60, j.transfers, if j.transfers == 1 { "" } else { "s" });
        for &leg in &j.legs {
            match leg {
                Leg::Access { to, dep, arr } if arr > dep => println!("    {}  walk {} s to {}", hhmm(dep), arr - dep, self.stop_name(to)),
                Leg::Ride { trip, date, from_pos, to_pos, dep, arr, stay_seated, onboard } => {
                    let stops = tt.pattern_stops(tt.trips[trip as usize].pattern);
                    let tag = if onboard { "  (on board)" } else if stay_seated { "  (stay seated)" } else { "" };
                    let day = if date == qdate { String::new() } else { format!("  [service day {}]", time::fmt_date(date)) };
                    println!("    {}  {:<34} {}{tag}{day}", hhmm(dep), self.stop_name(stops[from_pos as usize]), self.trip_name(trip));
                    println!("    {}  {:<34} ({} stops)", hhmm(arr), self.stop_name(stops[to_pos as usize]), to_pos - from_pos);
                }
                Leg::Transfer { from, to, .. } if from == to => println!("           change at the same point"),
                Leg::Transfer { to, dep, arr, var_m, .. } => println!("    {}  walk {} s ({} m) to {}", hhmm(dep), arr - dep, var_m, self.stop_name(to)),
                Leg::Egress { arr, dep, .. } if arr > dep => println!("    {}  walk {} s to the destination", hhmm(dep), arr - dep),
                _ => {}
            }
        }
        println!();
    }
}

struct CliArgs {
    pos: Vec<String>,
    opt: FxHashMap<String, String>,
}

impl CliArgs {
    fn parse() -> Self {
        let (mut pos, mut opt, mut it) = (Vec::new(), FxHashMap::default(), std::env::args().skip(1));
        while let Some(a) = it.next() {
            match a.strip_prefix("--") {
                Some(k) => { opt.insert(k.to_string(), it.next().unwrap_or_default()); }
                None => pos.push(a),
            }
        }
        CliArgs { pos, opt }
    }
    fn get<T: std::str::FromStr>(&self, key: &str, default: T) -> T { self.opt.get(key).and_then(|v| v.parse().ok()).unwrap_or(default) }
    fn at(&self, i: usize) -> Result<&str> { self.pos.get(i).map(String::as_str).ok_or_else(|| anyhow!("missing argument {i}")) }
}

fn main() -> Result<()> {
    let args = CliArgs::parse();
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../data/built");
    let tt_path = args.opt.get("tt").map(PathBuf::from).unwrap_or_else(|| root.join("timetable.bin"));
    let t0 = Instant::now();
    let tt = Arc::new(io::load::<Timetable>(&tt_path, TIMETABLE_SCHEMA)?);
    let t_load = t0.elapsed();
    let t0 = Instant::now();
    let rt = Router::new(tt.clone());
    let t_new = t0.elapsed();
    let t0 = Instant::now();
    let links = args.opt.get("links").map(PathBuf::from).unwrap_or_else(|| root.join("links.bin"));
    let (fp, fp_src) = match io::load::<LinkData>(&links, LINKS_SCHEMA) {
        Ok(l) if l.normal.off.len() == tt.stops.len() + 1 => (l.normal, "links.bin"),
        _ => (crowfly_footpaths(&tt, 400.0, 1.35), "crow-fly 400 m × 1.35"),
    };
    eprintln!(
        "timetable {}: {} stops, {} patterns, {} trips, {} → {} | load {:.1?}, Router::new {:.1?}, footpaths ({fp_src}, {}) {:.1?}",
        tt.feed_version, tt.stops.len(), tt.patterns.len(), tt.trips.len(),
        time::fmt_date(tt.start_date), time::fmt_date(tt.end_date()), t_load, t_new, fp.len(), t0.elapsed()
    );
    if args.opt.contains_key("no-bounds") {
        rt.set_target_bounds(false);
    }
    let cx = Ctx { rt, fp };
    match args.at(0)? {
        "plan" => cmd_plan(&cx, &args),
        "onboard" => cmd_onboard(&cx, &args),
        "departures" => cmd_departures(&cx, &args),
        "vehicles" => cmd_vehicles(&cx, &args),
        "bench" => bench::run(&cx, args.pos.get(1).and_then(|s| s.parse().ok()).unwrap_or(300)),
        "bounds-check" => bench::bounds_check(&cx, args.pos.get(1).and_then(|s| s.parse().ok()).unwrap_or(300)),
        "stats" => cmd_stats(&cx),
        "continuations" => cmd_continuations(&cx, &args),
        other => bail!("unknown command {other:?}"),
    }
}

fn base_query<'a>(cx: &'a Ctx, args: &CliArgs, date: Date, from: Secs, acc: &'a [(StopIdx, Secs)], egr: &'a [(StopIdx, Secs)]) -> Result<Query<'a>> {
    let mut q = Query::new(date, from, acc, egr, &cx.fp);
    q.walk_speed = args.get("speed", q.walk_speed);
    q.transfer_margin = args.get("margin", q.transfer_margin);
    q.max_transfers = args.get("transfers", q.max_transfers);
    q.max_walk = args.get("max-walk", q.max_walk);
    if let Some(m) = args.opt.get("modes") {
        q.modes = m.split(',').try_fold(0u16, |acc, part| Ok::<_, anyhow::Error>(acc | Mode::ALL.iter().find(|x| x.as_str() == part).ok_or_else(|| anyhow!("unknown mode {part:?}"))?.bit()))?;
    }
    q.max_arr = args.opt.get("arrive-by").map(|t| parse_time(t)).transpose()?;
    Ok(q)
}

fn cmd_plan(cx: &Ctx, args: &CliArgs) -> Result<()> {
    let (from, to) = (cx.station(args.at(1)?)?, cx.station(args.at(2)?)?);
    let (date, t, near) = (time::parse_date(args.at(3)?).context("bad date")?, parse_time(args.at(4)?)?, args.get("near", 0usize));
    let (acc, egr) = (cx.ends(from, near), cx.ends(to, near));
    let mut q = base_query(cx, args, date, t, &acc, &egr)?;
    q.window = args.pos.get(5).map(|w| w.parse::<Secs>()).transpose()?.unwrap_or(0) * 60;
    let fake = args.opt.contains_key("live").then(|| bench::fake_live(cx.tt(), time::parse_date("2026-11-23").unwrap(), &mut bench::Rng(0x9E3779B97F4A7C15)).0);
    q.live = fake.as_ref().map(|l| l as &dyn LiveView);
    let t0 = Instant::now();
    let js = cx.rt.plan(&q);
    let first = t0.elapsed();
    #[cfg(feature = "stats")]
    eprintln!("counters: {:?}", kante_raptor::stats::take());
    let mut runs: Vec<_> = (0..25)
        .map(|_| {
            let t0 = Instant::now();
            std::hint::black_box(cx.rt.plan(&q));
            t0.elapsed()
        })
        .collect();
    runs.sort();
    #[cfg(feature = "stats")]
    eprintln!("counters over 25 runs: {:?}", kante_raptor::stats::take());
    println!("{} → {}   {} {}  window {} min   {} access / {} egress stops", args.at(1)?, args.at(2)?, time::fmt_date(date), hhmm(t), q.window / 60, acc.len(), egr.len());
    println!("{} journeys   first call {:.2?}, median {:.2?}, best {:.2?}\n", js.len(), first, runs[runs.len() / 2], runs[0]);
    for j in &js {
        cx.print_journey(j, date);
    }
    Ok(())
}

fn cmd_onboard(cx: &Ctx, args: &CliArgs) -> Result<()> {
    let tt = cx.tt();
    let (at, next, dest) = (cx.station(args.at(1)?)?, cx.station(args.at(2)?)?, cx.station(args.at(3)?)?);
    let (date, t, cat) = (time::parse_date(args.at(4)?).context("bad date")?, parse_time(args.at(5)?)?, args.pos.get(6));
    let evs = cx.rt.departures(&tt.stations[at as usize].stops, date, t, 400, None);
    let (ev, next_pos) = evs
        .iter()
        .find_map(|e| {
            let stops = tt.pattern_stops(tt.trips[e.trip as usize].pattern);
            let np = (e.pos as usize + 1..stops.len()).find(|&i| tt.stops[stops[i] as usize].station == next)?;
            cat.is_none_or(|c| &tt.trip_line(e.trip).category == c).then_some((*e, np))
        })
        .ok_or_else(|| anyhow!("no trip from {} towards {}", args.at(1).unwrap(), args.at(2).unwrap()))?;
    let shift = (time::service_day_start_unix(ev.date) - time::service_day_start_unix(date)) as Secs;
    let arr_next = tt.arr(ev.trip, next_pos) + shift;
    let now = (ev.dep + arr_next) / 2;
    println!("on board {} (left {} {}, next {} at {}), now {} → {}", cx.trip_name(ev.trip), cx.stop_name(ev.stop), hhmm(ev.dep), args.at(2)?, hhmm(arr_next), hhmm(now), args.at(3)?);
    let egr = cx.ends(dest, 0);
    let mut q = base_query(cx, args, date, now, &[], &egr)?;
    q.onboard = Some(Onboard { trip: ev.trip, date: ev.date, next_pos: next_pos as u16 });
    let t0 = Instant::now();
    let js = cx.rt.plan(&q);
    println!("{} journeys in {:.2?}\n", js.len(), t0.elapsed());
    for j in &js {
        cx.print_journey(j, date);
    }
    Ok(())
}

fn cmd_departures(cx: &Ctx, args: &CliArgs) -> Result<()> {
    let (tt, st) = (cx.tt(), cx.station(args.at(1)?)?);
    let (date, t) = (time::parse_date(args.at(2)?).context("bad date")?, parse_time(args.at(3)?)?);
    let n = args.pos.get(4).and_then(|s| s.parse().ok()).unwrap_or(15);
    let stops = &tt.stations[st as usize].stops;
    cx.rt.departures(stops, date, t, n, None);
    let t0 = Instant::now();
    for _ in 0..200 {
        std::hint::black_box(cx.rt.departures(stops, date, t, n, None));
    }
    let evs = cx.rt.departures(stops, date, t, n, None);
    println!("{} — {} stops, {} departures from {} in {:.1?} per call", args.at(1)?, stops.len(), evs.len(), hhmm(t), t0.elapsed() / 200);
    for e in &evs {
        println!("  {}  {:<6} {}", hhmm(e.dep), tt.stops[e.stop as usize].label, cx.trip_name(e.trip));
    }
    Ok(())
}

fn cmd_vehicles(cx: &Ctx, args: &CliArgs) -> Result<()> {
    let tt = cx.tt();
    let bbox = BBox::around(LatLon::from_deg(args.at(1)?.parse()?, args.at(2)?.parse()?), args.at(3)?.parse()?);
    let (date, t) = (time::parse_date(args.at(4)?).context("bad date")?, parse_time(args.at(5)?)?);
    let t0 = Instant::now();
    let v = cx.rt.vehicles(&bbox, date, t, None);
    let first = t0.elapsed();
    let t0 = Instant::now();
    for _ in 0..100 {
        std::hint::black_box(cx.rt.vehicles(&bbox, date, t, None));
    }
    println!("{} vehicles; first call {:.2?}, then {:.1?} per call", v.len(), first, t0.elapsed() / 100);
    let mut by_mode: FxHashMap<&str, usize> = FxHashMap::default();
    for s in &v {
        *by_mode.entry(tt.trip_line(s.trip).mode.as_str()).or_default() += 1;
    }
    println!("by mode: {by_mode:?}");
    for s in v.iter().take(args.get("show", 12)) {
        let stops = tt.pattern_stops(tt.trips[s.trip as usize].pattern);
        let a = cx.stop_name(stops[s.pos as usize]);
        if s.dwell {
            println!("  {:<40} at {a} until {}", cx.trip_name(s.trip), hhmm(s.dep));
        } else {
            println!("  {:<40} {a} {} → {} {}", cx.trip_name(s.trip), hhmm(s.dep), cx.stop_name(stops[s.pos as usize + 1]), hhmm(s.arr));
        }
    }
    Ok(())
}

fn cmd_continuations(cx: &Ctx, args: &CliArgs) -> Result<()> {
    let (tt, date, samples) = (cx.tt(), time::parse_date(args.at(1)?).context("bad date")?, args.pos.get(2).and_then(|s| s.parse().ok()).unwrap_or(2000));
    let active: Vec<_> = tt.continuations.iter().filter(|c| tt.trip_active(c.from, date) && tt.trip_active(c.to, date) && (c.service == NONE || tt.service_active(c.service, date))).collect();
    println!("{} continuations in feed, {} active on {}", tt.continuations.len(), active.len(), time::fmt_date(date));
    let (mut tried, mut seated, mut as_good, mut worse, mut none, mut unusable, mut shown) = (0, 0, 0, 0, 0, 0, 0);
    for c in active.iter().step_by((active.len() / samples).max(1)) {
        let (pa, pb) = (tt.trips[c.from as usize].pattern, tt.trips[c.to as usize].pattern);
        let ((sa, sb), (fa, fb)) = ((tt.pattern_stops(pa), tt.pattern_stops(pb)), (tt.pattern_flags(pa), tt.pattern_flags(pb)));
        let (i, gap) = (sa.len() - 2, tt.dep(c.to, 0) - tt.arr(c.from, sa.len() - 1));
        if sb.len() < 2 || fa[i] & FLAG_NO_PICKUP != 0 || fb[1] & FLAG_NO_DROPOFF != 0 || !(0..=3 * 3600).contains(&gap) || sa[i] == sb[1] {
            unusable += 1;
            continue;
        }
        tried += 1;
        let (acc, egr) = ([(sa[i], 0)], [(sb[1], 0)]);
        let mut q = Query::new(date, tt.dep(c.from, i), &acc, &egr, &cx.fp);
        q.max_transfers = 0;
        let (js, want) = (cx.rt.plan(&q), tt.arr(c.to, 1));
        match js.first() {
            None => none += 1,
            Some(j) if j.legs.iter().any(|l| matches!(l, Leg::Ride { stay_seated: true, .. })) && j.arr <= want => {
                seated += 1;
                if shown < 2 {
                    shown += 1;
                    cx.print_journey(j, date);
                }
            }
            Some(j) if j.arr <= want => as_good += 1,
            Some(_) => worse += 1,
        }
    }
    println!("{tried} sampled ({unusable} skipped)\n  stay-seated: {seated}\n  other direct: {as_good}\n  slower: {worse}\n  none: {none}");
    Ok(())
}

fn cmd_stats(cx: &Ctx) -> Result<()> {
    let tt = cx.tt();
    println!("stations {}  stops {}  lines {}  patterns {}  trips {}  stop times {}", tt.stations.len(), tt.stops.len(), tt.lines.len(), tt.patterns.len(), tt.trips.len(), tt.times.len() / 2);
    println!("continuations {}  official transfers {}  footpaths {}  lb {:.1} MB", tt.continuations.len(), tt.official_transfers.len(), cx.fp.len(), cx.rt.target_bounds_bytes() as f64 / 1e6);
    let with_fp = (0..tt.stops.len()).filter(|&s| cx.fp.off[s] != cx.fp.off[s + 1]).count();
    let (mut pairs, mut missing, mut stations_missing, mut example) = (0u64, 0u64, 0, None);
    for st in &tt.stations {
        let mut miss = 0;
        for &a in &st.stops {
            for &b in &st.stops {
                if a != b {
                    pairs += 1;
                    miss += cx.fp.get(a, b).is_none() as u64;
                }
            }
        }
        if miss > 0 {
            stations_missing += 1;
            if example.is_none_or(|(w, _)| st.weight > w) {
                example = Some((st.weight, st.name.as_str()));
            }
        }
        missing += miss;
    }
    println!("footpaths: {with_fp}/{} stops; {missing}/{pairs} same-station pairs missing ({stations_missing} stations, busiest: {:?})", tt.stops.len(), example.map(|e| e.1));
    let max_sp = (0..tt.stops.len() as StopIdx).map(|s| tt.stop_patterns(s).len()).max().unwrap_or(0);
    println!("patterns/stop: mean {:.1}, max {max_sp}", tt.stop_patterns.len() as f64 / tt.stops.len() as f64);
    let date = time::parse_date("2026-11-23").unwrap();
    let t0 = Instant::now();
    let day = tt.day_index(date);
    let active = (0..tt.patterns.len()).filter(|&p| day.pat_off[p] != day.pat_off[p + 1]).count();
    println!("2026-11-23: {} trips on {active} patterns; day_index {:.1?}", day.trips.len(), t0.elapsed());
    for d in ["2026-11-23", "2026-11-25", "2026-11-27", "2026-11-29"] {
        let t0 = Instant::now();
        cx.rt.plan(&Query::new(time::parse_date(d).unwrap(), 8 * 3600, &[(0, 0)], &[(1, 0)], &cx.fp));
        println!("first plan({d}): {:.1?}", t0.elapsed());
    }
    let t0 = Instant::now();
    cx.rt.warm_up(time::parse_date("2026-12-01").unwrap());
    println!("warm_up: {:.1?}", t0.elapsed());
    let t0 = Instant::now();
    let mid = tt.trips.len() as TripIdx / 2;
    println!("id maps in {:.1?}; find_trip ok: {}", t0.elapsed(), cx.rt.find_trip(tt.trip_gtfs_id(mid)) == Some(mid));
    let (t0, mut n) = (Instant::now(), 0);
    for t in (0..tt.trips.len() as TripIdx).step_by(97) {
        n += (cx.rt.find_trip(tt.trip_gtfs_id(t)) == Some(t)) as usize;
        let sj = tt.str(tt.trips[t as usize].sjyid);
        assert!(sj.is_empty() || cx.rt.find_sjyid(sj).contains(&t));
    }
    let k = tt.trips.len().div_ceil(97);
    println!("find_trip + find_sjyid: {n}/{k} ok, {:.0?}/pair", t0.elapsed() / k as u32);
    Ok(())
}

mod bench {
    use super::*;

    pub(crate) struct Rng(pub u64);
    impl Rng {
        fn next(&mut self) -> u64 {
            self.0 ^= self.0 << 13;
            self.0 ^= self.0 >> 7;
            self.0 ^= self.0 << 17;
            self.0
        }
        fn below(&mut self, n: usize) -> usize { (self.next() % n as u64) as usize }
    }

    pub(crate) struct FakeLive {
        pub date: Date,
        pub trips: Vec<Option<TripLive>>,
        pub max: Secs,
        pub derived: DerivedSlot,
    }
    impl LiveView for FakeLive {
        fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> { (date == self.date).then(|| self.trips[trip as usize].as_ref()).flatten() }
        fn max_delay(&self) -> Secs { self.max }
        fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
            for (t, l) in self.trips.iter().enumerate() {
                if let Some(l) = l {
                    f(self.date, t as TripIdx, l);
                }
            }
            true
        }
        fn derived(&self) -> Option<&DerivedSlot> { Some(&self.derived) }
    }

    pub(crate) fn fake_live(tt: &Timetable, date: Date, rng: &mut Rng) -> (FakeLive, Option<usize>) {
        let mut trips: Vec<Option<TripLive>> = vec![None; tt.trips.len()];
        for t in 0..tt.trips.len() as TripIdx {
            if !tt.trip_active(t, date) {
                continue;
            }
            let r = rng.below(100);
            if r < 31 {
                let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
                let d = if r < 28 { 60 + rng.below(540) as i32 } else { 600 + rng.below(300) as i32 };
                let mut l = TripLive::uniform(n, d);
                l.cancelled = r == 30;
                trips[t as usize] = Some(l);
            }
        }
        let outlier = (0..tt.trips.len()).find(|&t| trips[t].as_ref().is_some_and(|l| !l.cancelled) && tt.trip_line(t as TripIdx).mode == Mode::Rail);
        let mut max = 900;
        if let Some(t) = outlier {
            let l = trips[t].as_mut().unwrap();
            for p in 0..l.len() {
                l.set_arr_delay(p, 10_478);
                l.set_dep_delay(p, 10_478);
            }
            max = 10_478;
        }
        (FakeLive { date, trips, max, derived: DerivedSlot::default() }, outlier)
    }

    struct Sparse<'a>(&'a FakeLive, usize, DerivedSlot);
    impl LiveView for Sparse<'_> {
        fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> { (trip.is_multiple_of(4) || trip as usize == self.1).then(|| self.0.trip(date, trip)).flatten() }
        fn max_delay(&self) -> Secs { self.0.max }
        fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
            self.0.for_each_trip(&mut |d, t, l| if t % 4 == 0 || t as usize == self.1 { f(d, t, l) })
        }
        fn derived(&self) -> Option<&DerivedSlot> { Some(&self.2) }
    }

    struct Indexed<'a>(&'a dyn LiveView, DelayIndex);
    impl Indexed<'_> {
        fn new<'a>(tt: &Timetable, date: Date, live: &'a dyn LiveView) -> Indexed<'a> {
            Indexed(live, DelayIndex::build(Some(tt), (0..tt.trips.len() as TripIdx).filter_map(|t| live.trip(date, t).map(|l| (date, t, l)))))
        }
    }
    impl LiveView for Indexed<'_> {
        fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> { self.0.trip(date, trip) }
        fn max_delay(&self) -> Secs { self.0.max_delay() }
        fn delay_bounds(&self, date: Date) -> DelayBounds<'_> { self.1.get(date) }
        fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool { self.0.for_each_trip(f) }
        fn derived(&self) -> Option<&DerivedSlot> { self.0.derived() }
    }

    fn served_cdf(tt: &Timetable) -> (Vec<StationIdx>, Vec<u64>, u64) {
        let served: Vec<StationIdx> = (0..tt.stations.len() as StationIdx).filter(|&s| tt.stations[s as usize].weight > 0 && !tt.stations[s as usize].stops.is_empty()).collect();
        let mut total = 0u64;
        let cum = served
            .iter()
            .map(|&s| {
                total += tt.stations[s as usize].weight as u64;
                total
            })
            .collect();
        (served, cum, total)
    }

    fn report(name: &str, ms: &mut [f64], journeys: usize) {
        if ms.is_empty() {
            return;
        }
        ms.sort_by(|a, b| a.total_cmp(b));
        let pct = |p: f64| ms[((ms.len() - 1) as f64 * p).round() as usize];
        let mean = ms.iter().sum::<f64>() / ms.len() as f64;
        println!("{name:<58} median {:>7.2} ms  p95 {:>7.2}  max {:>7.2}  mean {:>7.2}   {:.1} j/q", pct(0.5), pct(0.95), pct(1.0), mean, journeys as f64 / ms.len() as f64);
    }

    pub fn bounds_check(cx: &Ctx, pairs: usize) -> Result<()> {
        let (tt, date, mut rng) = (cx.tt(), time::parse_date("2026-11-23").unwrap(), Rng(0x2545F4914F6CDD1D));
        let (served, cum, total) = served_cdf(tt);
        let mut set = Vec::new();
        while set.len() < pairs {
            let (a, b) = if set.len() % 2 == 0 {
                (served[rng.below(served.len())], served[rng.below(served.len())])
            } else {
                let mut pick = || served[cum.partition_point(|&c| c <= rng.next() % total)];
                (pick(), pick())
            };
            if a != b {
                set.push((a, b, (5 + rng.below(17)) as Secs * 3600 + rng.below(60) as Secs * 60, [0, 0, 1800, 7200][rng.below(4)], [0, 0, 40][rng.below(3)]));
            }
        }
        let (live, _) = fake_live(tt, date, &mut rng);
        let key = |q: &Query, v: &[Journey]| v.iter().map(|j| (if q.window == 0 { 0 } else { j.dep }, j.arr, j.transfers)).collect::<Vec<_>>();
        for (name, lv) in [("static", None), ("live", Some(&live as &dyn LiveView))] {
            let (mut diff, mut legs, mut n_j, mut t_off, mut t_on) = (0, 0, 0, 0.0, 0.0);
            for &(a, b, t, window, near) in &set {
                let (acc, egr) = (cx.ends(a, near), cx.ends(b, near));
                let mut q = Query::new(date, t, &acc, &egr, &cx.fp);
                (q.window, q.live) = (window, lv);
                cx.rt.set_target_bounds(false);
                let t0 = Instant::now();
                let off = cx.rt.plan(&q);
                t_off += t0.elapsed().as_secs_f64() * 1e3;
                cx.rt.set_target_bounds(true);
                let t0 = Instant::now();
                let on = cx.rt.plan(&q);
                t_on += t0.elapsed().as_secs_f64() * 1e3;
                n_j += on.len();
                legs += (on != off) as usize;
                if key(&q, &on) != key(&q, &off) {
                    diff += 1;
                    if diff <= 3 {
                        println!("DIFFERENT: {} → {} {} window {} near {near}", tt.stations[a as usize].name, tt.stations[b as usize].name, hhmm(t), window / 60);
                    }
                }
            }
            println!("{name}: {} queries, {n_j} journeys, {diff} diff ({legs} legs diff); {t_off:.0} ms off, {t_on:.0} ms on", set.len());
        }
        Ok(())
    }

    pub fn run(cx: &Ctx, pairs: usize) -> Result<()> {
        let (tt, date, mut rng) = (cx.tt(), time::parse_date("2026-11-23").unwrap(), Rng(0x9E3779B97F4A7C15));
        let t0 = Instant::now();
        cx.rt.plan(&Query::new(date, 8 * 3600, &[(0, 0)], &[(1, 0)], &cx.fp));
        println!("first plan(): {:.1?}", t0.elapsed());
        let (served, cum, total) = served_cdf(tt);
        let mut sample = |weighted: bool| {
            let mut out = Vec::new();
            while out.len() < pairs {
                let mut pick = || if weighted { served[cum.partition_point(|&c| c <= rng.next() % total)] } else { served[rng.below(served.len())] };
                let (a, b) = (pick(), pick());
                if a != b {
                    out.push((a, b, (6 + rng.below(14)) as Secs * 3600 + rng.below(60) as Secs * 60));
                }
            }
            out
        };
        let (uniform, busy) = (sample(false), sample(true));
        let run_on = |date: Date, name: &str, set: &[(StationIdx, StationIdx, Secs)], window: Secs, near: usize, live: Option<&dyn LiveView>| {
            #[cfg(feature = "stats")]
            kante_raptor::stats::take();
            let (mut ms, mut journeys, mut na, mut ne) = (Vec::with_capacity(set.len()), 0, 0, 0);
            for &(a, b, t) in set {
                let (acc, egr) = (cx.ends(a, near), cx.ends(b, near));
                (na, ne) = (na + acc.len(), ne + egr.len());
                let mut q = Query::new(date, t, &acc, &egr, &cx.fp);
                (q.window, q.live) = (window, live);
                let t0 = Instant::now();
                journeys += cx.rt.plan(&q).len();
                ms.push(t0.elapsed().as_secs_f64() * 1e3);
            }
            report(&format!("{name} [{:.0} acc / {:.0} egr]", na as f64 / set.len() as f64, ne as f64 / set.len() as f64), &mut ms, journeys);
            #[cfg(feature = "stats")]
            {
                let c = kante_raptor::stats::take();
                let per = |k: &str| c.iter().find(|x| x.0 == k).map_or(0, |x| x.1) / set.len().max(1) as u64;
                println!(
                    "    per query: queue_pairs {}  pattern_scans {}  scan_steps {}  lookups {}  boardings {}",
                    per("queue_pairs"), per("pattern_scans"), per("scan_steps"), per("lookups"), per("boardings")
                );
            }
        };
        println!("\n{pairs} random station pairs, 2026-11-23");
        for (name, set, win, near) in [
            ("uniform, earliest", &uniform, 0, 0), ("uniform, 2 h", &uniform, 7200, 0),
            ("busy, earliest", &busy, 0, 0), ("busy, 2 h", &busy, 7200, 0),
            ("busy, 40 stops, earliest", &busy, 0, 40), ("busy, 40 stops, 2 h", &busy, 7200, 40), ("uniform, 40 stops, 2 h", &uniform, 7200, 40),
        ] {
            run_on(date, name, set, win, near, None);
        }
        let (live, outlier) = fake_live(tt, date, &mut rng);
        let t0 = Instant::now();
        let indexed = Indexed::new(tt, date, &live);
        println!("\nlive ({} trips, max {} s; index {:.1?})", live.trips.iter().flatten().count(), live.max, t0.elapsed());
        let sparse = Sparse(&live, outlier.unwrap_or(usize::MAX), DerivedSlot::default());
        let sparse_indexed = Indexed::new(tt, date, &sparse);
        for (tag, lv) in [
            ("global", &live as &dyn LiveView), ("per-pattern", &indexed),
            ("sparse global", &sparse), ("sparse per-pattern", &sparse_indexed),
        ] {
            println!("  {tag}:");
            run_on(date, "busy, earliest, live", &busy, 0, 0, Some(lv));
            run_on(date, "busy, 2 h, live", &busy, 7200, 0, Some(lv));
            run_on(date, "busy, 40 stops, 2 h, live", &busy, 7200, 40, Some(lv));
            run_on(date + 7, "busy, 2 h, next week, live", &busy, 7200, 0, Some(lv));
        }
        run_on(date + 7, "busy, 2 h, next week, static", &busy, 7200, 0, None);
        println!("\nreference queries (50 warm runs)");
        for (a, b, win) in [("Bern", "Zürich HB", 0), ("Bern", "Zürich HB", 120), ("Bern", "Zermatt", 0), ("Zürich HB", "Lugano", 120), ("Genève", "St. Gallen", 120)] {
            let (Ok(sa), Ok(sb)) = (cx.station(a), cx.station(b)) else { continue };
            let (acc, egr) = (cx.ends(sa, 0), cx.ends(sb, 0));
            let mut q = Query::new(date, 8 * 3600, &acc, &egr, &cx.fp);
            q.window = win * 60;
            let (mut ms, mut n) = (Vec::new(), 0);
            for _ in 0..50 {
                let t0 = Instant::now();
                n += cx.rt.plan(&q).len();
                ms.push(t0.elapsed().as_secs_f64() * 1e3);
            }
            report(&format!("{a} → {b} 08:00, {win} min"), &mut ms, n);
        }
        let (mut us, mut n) = (Vec::new(), 0);
        for &(a, _, t) in busy.iter().chain(&uniform) {
            let t0 = Instant::now();
            n += cx.rt.departures(&tt.stations[a as usize].stops, date, t, 30, None).len();
            us.push(t0.elapsed().as_secs_f64() * 1e3);
        }
        report("\ndepartures(station, 30)", &mut us, n);
        for name in ["Bern", "Zürich HB", "Bern, Bahnhof"] {
            if let Ok(s) = cx.station(name) {
                let stops = &tt.stations[s as usize].stops;
                for (tag, lv) in [("global", &live as &dyn LiveView), ("per-pattern", &indexed)] {
                    let (mut ms, mut n) = (Vec::new(), 0);
                    for i in 0..200 {
                        let t0 = Instant::now();
                        n += cx.rt.departures(stops, date, 6 * 3600 + i * 240, 30, Some(lv)).len();
                        ms.push(t0.elapsed().as_secs_f64() * 1e3);
                    }
                    report(&format!("departures({name}, live, {tag}) [{}]", stops.len()), &mut ms, n);
                }
            }
        }
        let t0 = Instant::now();
        cx.rt.vehicles(&BBox::around(LatLon::from_deg(46.948, 7.44), 100.0), date, 8 * 3600, None);
        println!("\nfirst vehicles(): {:.1?}", t0.elapsed());
        for (name, lat, lon, r) in [("Bern 4 km", 46.948, 7.44, 4000.0), ("Zürich 6 km", 47.378, 8.54, 6000.0), ("canton 40 km", 46.948, 7.44, 40_000.0), ("Switzerland", 46.8, 8.2, 250_000.0)] {
            let bbox = BBox::around(LatLon::from_deg(lat, lon), r);
            for (tag, lv) in [("", None), (", live", Some(&live as &dyn LiveView))] {
                let (mut ms, mut n) = (Vec::new(), 0);
                for i in 0..100 {
                    let t0 = Instant::now();
                    n += cx.rt.vehicles(&bbox, date, 6 * 3600 + i * 500, lv).len();
                    ms.push(t0.elapsed().as_secs_f64() * 1e3);
                }
                report(&format!("vehicles({name}{tag})"), &mut ms, n);
            }
        }
        Ok(())
    }
}
