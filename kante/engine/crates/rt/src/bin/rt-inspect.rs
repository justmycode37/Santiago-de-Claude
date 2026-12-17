//! Inspect saved SIRI-ET / GTFS-RT documents offline against a timetable.

use anyhow::{bail, Context, Result};
use kante_core::time::{self, Date};
use kante_core::{LiveView, Precision, Timetable, NONE, TIMETABLE_SCHEMA};
use kante_rt::{parse_gtfs_rt, parse_siri_et_auto, FeedMeta, LiveSnapshotBuilder, MatchMethod, MatchedTrip, Matcher, RtCall, RtJourney, Unmatched};
use std::collections::HashMap;
use std::path::Path;
use std::time::Instant;

struct Args {
    files: Vec<String>,
    timetable: Option<String>,
    stations: Vec<String>,
    examples: usize,
    runs: usize,
    why: Vec<String>,
    unmatched: usize,
}

fn parse_args() -> Result<Args> {
    let (mut a, mut it) = (Args { files: vec![], timetable: None, stations: vec![], examples: 12, runs: 3, why: vec![], unmatched: 0 }, std::env::args().skip(1));
    while let Some(arg) = it.next() {
        let mut val = |name: &str| it.next().with_context(|| format!("{name} needs a value"));
        match arg.as_str() {
            "--timetable" | "-t" => a.timetable = Some(val("--timetable")?),
            "--station" | "-s" => a.stations.push(val("--station")?),
            "--examples" | "-n" => a.examples = val("--examples")?.parse()?,
            "--unmatched" => a.unmatched = val("--unmatched")?.parse()?,
            "--why" => a.why.push(val("--why")?),
            "--runs" => a.runs = val("--runs")?.parse::<usize>()?.max(1),
            "--help" | "-h" => {
                println!("usage: rt-inspect <feed>... [--timetable FILE] [--station NAME]... [--examples N] [--runs N]");
                std::process::exit(0);
            }
            s if s.starts_with("--") => bail!("unknown option {s}"),
            _ => a.files.push(arg),
        }
    }
    if a.files.is_empty() { bail!("usage: rt-inspect <feed>... [--timetable FILE] [--station NAME]..."); }
    if a.stations.is_empty() { a.stations = vec!["Bern".into(), "Bern, Bahnhof".into()]; }
    Ok(a)
}

fn is_siri(data: &[u8]) -> Result<bool> {
    let head = if data.starts_with(&[0x1f, 0x8b]) {
        use std::io::Read;
        let mut h = vec![0u8; 64];
        let n = flate2::read::MultiGzDecoder::new(data).read(&mut h)?;
        h.truncate(n);
        h
    } else {
        data[..data.len().min(64)].to_vec()
    };
    Ok(head.iter().copied().find(|b| !b.is_ascii_whitespace() && !matches!(b, 0xef | 0xbb | 0xbf)) == Some(b'<'))
}

fn parse(data: &[u8], siri: bool, mut sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
    if siri { parse_siri_et_auto(data, &mut sink) } else { parse_gtfs_rt(data, &mut sink) }
}

fn pct(a: usize, b: usize) -> String { if b == 0 { "–".into() } else { format!("{:.1} %", 100.0 * a as f64 / b as f64) } }
fn hm(unix: i64) -> String { time::fmt_iso(unix).get(11..16).unwrap_or("").to_string() }
fn trunc(s: &str, n: usize) -> String { if s.chars().count() <= n { s.to_string() } else { format!("{}…", s.chars().take(n - 1).collect::<String>()) } }

fn quantiles(v: &mut [i64]) -> String {
    if v.is_empty() { return "no data".into(); }
    v.sort_unstable();
    let q = |p: f64| v[((v.len() - 1) as f64 * p).round() as usize];
    let (zero, late3) = (v.iter().filter(|&&x| x == 0).count(), v.iter().filter(|&&x| x >= 180).count());
    format!("n {}  min {}  p10 {}  median {}  p90 {}  p99 {}  max {} s; 0: {}; ≥3m: {}", v.len(), v[0], q(0.10), q(0.50), q(0.90), q(0.99), v[v.len() - 1], pct(zero, v.len()), pct(late3, v.len()))
}

fn operator_key(j: &RtJourney) -> String {
    if !j.operator_ref.is_empty() { return j.operator_ref.clone(); }
    let mut parts = j.journey_ref.split(':');
    match (parts.next(), parts.next()) {
        (Some(a), Some(b)) if a.len() == 2 && a.bytes().all(|c| c.is_ascii_digit()) => format!("agency {b}"),
        (Some("ch"), _) => j.journey_ref.split(':').take(4).collect::<Vec<_>>().join(":"),
        _ => "(no operator)".into(),
    }
}

fn feed_stats(meta: &FeedMeta, js: &[RtJourney], bytes: usize) {
    let calls: usize = js.iter().map(|j| j.calls.len()).sum();
    let cj = |f: fn(&RtJourney) -> bool| js.iter().filter(|j| f(j)).count();
    let cc = |f: fn(&RtCall) -> bool| js.iter().flat_map(|j| &j.calls).filter(|c| f(c)).count();
    println!("  feed timestamp   {} ({})  feed_version {:?}  size {:.1} MB", meta.timestamp, time::fmt_iso(meta.timestamp), meta.feed_version, bytes as f64 / 1e6);
    println!("  journeys         {}   calls {}", js.len(), calls);
    let mut days: HashMap<&str, usize> = HashMap::new();
    for j in js { *days.entry(&j.operating_day).or_default() += 1; }
    let mut days: Vec<_> = days.into_iter().collect();
    days.sort();
    println!("  operating days   {}", days.iter().map(|(d, n)| format!("{d}: {n}")).collect::<Vec<_>>().join(", "));
    println!(
        "  journey flags    cancelled {}  extra {}  monitored {}  unmonitored {}  inaccurate {}",
        cj(|j| j.cancelled), cj(|j| j.extra), cj(|j| j.monitored), cj(|j| !j.monitored), cj(|j| j.prediction_inaccurate)
    );
    fn is_sjy(j: &RtJourney) -> bool {
        j.journey_ref.to_ascii_lowercase().starts_with("ch:1:sjyid:")
    }
    println!(
        "  journey ids      sjyid {}  other {}  none {}  gtfs trip_id {}",
        cj(is_sjy), cj(|j| !j.journey_ref.is_empty() && !is_sjy(j)), cj(|j| j.journey_ref.is_empty()), cj(|j| !j.trip_id.is_empty())
    );
    let split: usize = js.iter().map(|j| j.calls.windows(2).filter(|w| w[0].recorded && !w[1].recorded && w[0].order == w[1].order && w[0].stop_ref == w[1].stop_ref).count()).sum();
    println!(
        "  actual / calls   {} journeys ({} recorded, {} act_arr, {} act_dep)  cancelled {}  extra {}  no_data {}  split {}",
        cj(|j| j.calls.iter().any(|c| c.actual_arr.is_some() || c.actual_dep.is_some())),
        cc(|c| c.recorded), cc(|c| c.actual_arr.is_some()), cc(|c| c.actual_dep.is_some()),
        cc(|c| c.cancelled), cc(|c| c.extra_call), cc(|c| c.no_data), split
    );
    let cur_pf = cc(|c| !c.platform.is_empty());
    println!(
        "  platforms        current {cur_pf} ({})  planned {}  quay_ref {}",
        pct(cur_pf, calls), cc(|c| !c.planned_platform.is_empty()), cc(|c| !c.quay_ref.is_empty())
    );
    let mut lv = [0usize; 4];
    for c in js.iter().flat_map(|j| &j.calls) {
        lv[match c.stop_ref.to_ascii_lowercase().strip_prefix("ch:1:sloid:") { Some(r) if r.contains("_gen") => 3, Some(r) if r.contains(':') => 0, Some(_) => 1, None => 2 }] += 1;
    }
    println!("  stop refs        quay {} ({})  stop {}  gen {}  other {}", lv[0], pct(lv[0], calls), lv[1], lv[3], lv[2]);
    let (mut dep, mut act) = (Vec::new(), Vec::new());
    for c in js.iter().flat_map(|j| &j.calls).filter(|c| !c.cancelled) {
        if let (Some(a), Some(e)) = (c.aimed_dep, c.expected_dep) { dep.push(e - a); } else if let Some(d) = c.dep_delay { dep.push(d as i64); }
        if let (Some(a), Some(e)) = (c.aimed_dep, c.actual_dep) { act.push(e - a); }
    }
    println!("  forecast dep     {}", quantiles(&mut dep));
    if !act.is_empty() { println!("  measured dep     {}", quantiles(&mut act)); }
}

#[derive(Default)]
struct OpStat { total: usize, by_id: usize, fallback: usize, unmatched: usize, agency: HashMap<u32, usize>, example: String }

fn match_stats(tt: &Timetable, m: &Matcher, js: &[RtJourney], results: &[Result<MatchedTrip, Unmatched>]) {
    let n = js.len();
    let by = |method: MatchMethod| results.iter().filter(|r| matches!(r, Ok(x) if x.method == method)).count();
    let reason = |u: Unmatched| results.iter().filter(|r| matches!(r, Err(e) if *e == u)).count();
    let (trip_id, jid, fb) = (by(MatchMethod::TripId), by(MatchMethod::JourneyId), by(MatchMethod::Fallback));
    let matched = trip_id + jid + fb;
    let regular = js.iter().filter(|j| !j.extra).count();
    let reg_m = js.iter().zip(results).filter(|(j, r)| !j.extra && r.is_ok()).count();
    let other_day = js.iter().zip(results).filter(|(j, r)| matches!(r, Ok(x) if time::parse_date(&j.operating_day) != Some(x.date))).count();
    println!("  matched          {matched}/{n} ({})  trip_id {trip_id}  sjyid {jid}  fallback {fb}  regular {}  other_day {other_day}", pct(matched, n), pct(reg_m, regular));
    println!(
        "  unmatched        {} (extra {}, id_no_fit {}, not_found {}, no_stops {}, bad_day {})",
        n - matched, reason(Unmatched::Extra), reason(Unmatched::IdDoesNotFit), reason(Unmatched::NotFound), reason(Unmatched::NoStops), reason(Unmatched::BadDay)
    );
    let (mut calls, mut aligned, mut on_sched, mut all_calls, mut unknown_st) = (0, 0, 0, 0, 0);
    for (j, r) in js.iter().zip(results) {
        all_calls += j.calls.len();
        unknown_st += j.calls.iter().filter(|c| m.station_of_ref(tt, &c.stop_ref).is_none()).count();
        if let Ok(x) = r { (calls, aligned, on_sched) = (calls + x.calls as usize, aligned + x.aligned as usize, on_sched + x.on_schedule as usize); }
    }
    let implausible: usize = results.iter().flatten().map(|x| x.implausible as usize).sum();
    let impl_trips = results.iter().flatten().filter(|x| x.implausible > 0).count();
    println!(
        "  calls            {all_calls} (unknown {unknown_st} {}); matched {calls}: aligned {aligned} ({}), on_sched {on_sched} ({}); implausible {implausible} in {impl_trips} trips",
        pct(unknown_st, all_calls), pct(aligned, calls), pct(on_sched, calls)
    );
    let (mut resolved, mut textual, mut plan_unlab, mut by_ref, mut refined, mut trips_changed) = (0, 0, 0, 0, 0, 0);
    let mut ops: HashMap<String, OpStat> = HashMap::new();
    let (mut d1h, mut d3h, mut neg10, mut backwards, mut big) = (0, 0, 0, 0, Vec::new());
    for (j, r) in js.iter().zip(results) {
        let o = ops.entry(operator_key(j)).or_default();
        o.total += 1;
        match r {
            Ok(x) => {
                if x.method == MatchMethod::Fallback { o.fallback += 1; } else { o.by_id += 1; }
                *o.agency.entry(tt.trip_line(x.trip).agency).or_default() += 1;
                let stops = tt.pattern_stops(tt.trips[x.trip as usize].pattern);
                for (p, planned, _) in &x.platform_changes {
                    if planned.is_empty() { plan_unlab += 1; } else if x.live.quay_at(*p as usize) != NONE { resolved += 1; } else { textual += 1; }
                }
                let mut silent = 0;
                for &(p, _) in x.live.quay_changes() {
                    if !x.platform_changes.iter().any(|c| c.0 == p) {
                        silent += 1;
                        refined += (tt.stops[stops[p as usize] as usize].precision == Precision::Station) as usize;
                    }
                }
                by_ref += silent;
                trips_changed += (!x.platform_changes.is_empty() || silent > 0) as usize;
                if !x.live.cancelled {
                    let (max, min) = (x.live.dep_delays().max().unwrap_or(0), x.live.dep_delays().chain(x.live.arr_delays()).min().unwrap_or(0));
                    (d1h, d3h, neg10) = (d1h + (max >= 3600) as usize, d3h + (max >= 10_800) as usize, neg10 + (min <= -600) as usize);
                    let times = tt.trip_times(x.trip);
                    let at = |e: usize| times.get(e) as i64 + if e.is_multiple_of(2) { x.live.arr_delay_at(e / 2) } else { x.live.dep_delay_at(e / 2) } as i64;
                    backwards += (1..2 * x.live.len()).any(|e| at(e) < at(e - 1)) as usize;
                    if max >= 3600 || min <= -600 {
                        let sample: Vec<_> = x.live.dep_delays().take(6).collect();
                        let line = format!("{} line {} → {} [{}] {sample:?}", j.journey_ref, j.line_name, j.destination, j.operator_ref);
                        big.push((if max >= 3600 { max } else { min }, line));
                    }
                }
            }
            Err(e) if *e != Unmatched::Extra => {
                o.unmatched += 1;
                if o.example.is_empty() { o.example = format!("{} line {} → {} ({e:?})", j.journey_ref, j.line_name, j.destination); }
            }
            Err(_) => {}
        }
    }
    println!("  platforms        resolved {resolved}  text {textual}  unlabelled {plan_unlab}  by_ref {by_ref} (refined {refined})  trips {trips_changed}");
    big.sort_by_key(|b| -b.0.abs());
    println!("  delays           ≥1h: {d1h}  ≥3h: {d3h}  ≤-10m: {neg10}  backwards: {backwards}");
    for (d, text) in big.iter().take(10) { println!("      {d:>7} s  {}", trunc(text, 190)); }
    let name = |o: &OpStat| o.agency.iter().max_by_key(|(_, &n)| n).map(|(&a, _)| tt.agencies[a as usize].name.clone()).unwrap_or_else(|| "?".into());
    let mut v: Vec<_> = ops.iter().collect();
    v.sort_by(|a, b| b.1.total.cmp(&a.1.total).then(a.0.cmp(b.0)));
    println!("  operators        {} distinct (top 15):", v.len());
    for (k, o) in v.iter().take(15) { println!("    {:<28} {:<34} {:>6} {:>6} {:>8} {:>8}", k, trunc(&name(o), 34), o.total, o.by_id, o.fallback, o.unmatched); }
    v.sort_by(|a, b| b.1.unmatched.cmp(&a.1.unmatched).then(a.0.cmp(b.0)));
    println!("  unmatched by operator:");
    for (k, o) in v.iter().filter(|(_, o)| o.unmatched > 0).take(15) {
        println!("    {:<28} {:<28} {:>4}/{:>4}  {}", k, trunc(&name(o), 28), o.unmatched, o.total, trunc(&o.example, 100));
    }
}

fn board(tt: &Timetable, station_name: &str, js: &[RtJourney], results: &[Result<MatchedTrip, Unmatched>], now: i64, limit: usize) {
    let Some(station) = tt.stations.iter().position(|s| s.name == station_name) else {
        println!("  station {station_name:?} not found");
        return;
    };
    let mut rows: Vec<(i64, bool, String)> = Vec::new();
    for (j, r) in js.iter().zip(results) {
        let Ok(x) = r else { continue };
        let stops = tt.pattern_stops(tt.trips[x.trip as usize].pattern);
        for (p, &s) in stops.iter().enumerate() {
            if tt.stops[s as usize].station as usize != station || p + 1 == stops.len() { continue; }
            let sched = time::to_unix(x.date, tt.dep(x.trip, p));
            if sched < now - 300 { continue; }
            let (st, change, quay) = (&tt.stops[s as usize], x.platform_changes.iter().find(|c| c.0 as usize == p), x.live.quay_at(p));
            let planned = format!("{}{}", st.label, st.sectors);
            let platform = match change {
                Some((_, a, b)) => format!("{} → {}{}", if a.is_empty() { "?" } else { a }, b, if quay != NONE { format!(" [{}]", tt.stops[quay as usize].sloid) } else { " [text]".into() }),
                None if quay != NONE => format!("{planned} → [{}]", tt.stops[quay as usize].sloid),
                None => planned,
            };
            let line = tt.trip_line(x.trip);
            let state = if x.live.is_skipped(p) { "CANCELLED".into() } else { format!("{:+} s", x.live.dep_delay_at(p)) };
            let meth = match x.method { MatchMethod::TripId => "trip id", MatchMethod::JourneyId => "sjyid", MatchMethod::Fallback => "fallback" };
            rows.push((sched, change.is_some_and(|c| !c.1.is_empty()), format!(
                "{}  {:<7} {:<28} {:<26} {:<10} {:<9} {}",
                hm(sched), trunc(&line.name, 7), trunc(if j.destination.is_empty() { tt.str(tt.trips[x.trip as usize].headsign) } else { &j.destination }, 28),
                trunc(&platform, 26), state, meth, trunc(&tt.agencies[line.agency as usize].name, 24)
            )));
        }
    }
    rows.sort();
    let changed: Vec<_> = rows.iter().filter(|r| r.1).collect();
    println!("  {station_name:?}: {} departures, {} platform changes", rows.len(), changed.len());
    for r in &changed { println!("  * {}", r.2); }
    for r in rows.iter().filter(|r| !r.1).take(limit) { println!("    {}", r.2); }
}

fn why(tt: &Timetable, m: &Matcher, js: &[RtJourney], needle: &str) {
    let local = |t: Option<i64>| t.map(|t| time::fmt_iso(t)[11..19].to_string()).unwrap_or_else(|| "--:--:--".into());
    for j in js.iter().filter(|j| j.journey_ref.contains(needle) || j.trip_id.contains(needle)).take(3) {
        println!("\n--- {} / {:?} day {} line {} → {} (canc {}, extra {})", j.journey_ref, j.trip_id, j.operating_day, j.line_name, j.destination, j.cancelled, j.extra);
        match m.explain(tt, j) {
            Ok(x) => println!(
                "    MATCHED {:?} trip {} ({}) on {} aligned {}/{} sched {}; dep {:?}; changes {:?}",
                x.method, x.trip, tt.trip_gtfs_id(x.trip), time::fmt_date(x.date), x.aligned, x.calls, x.on_schedule,
                x.live.dep_delays().collect::<Vec<_>>(), x.platform_changes
            ),
            Err(e) => println!("    UNMATCHED: {e:?}"),
        }
        for c in &j.calls {
            let st = m.station_of_ref(tt, &c.stop_ref).map(|s| trunc(&tt.stations[s as usize].name, 24)).unwrap_or_else(|| "?".into());
            println!(
                "    {:>3} {:<28} {:<24} aimed {}/{} exp {}/{} act {}/{} pf {:?}{}{}",
                c.order, c.stop_ref, st, local(c.aimed_arr), local(c.aimed_dep), local(c.expected_arr), local(c.expected_dep),
                local(c.actual_arr), local(c.actual_dep), c.platform, if c.extra_call { " EXTRA" } else { "" }, if c.cancelled { " CANC" } else { "" }
            );
        }
        let Some(day) = time::parse_date(&j.operating_day) else { continue };
        let mut cands: Vec<u32> = m.trips_of_journey(tt, &j.journey_ref).collect();
        cands.extend(m.trip_of_gtfs_id(tt, &j.trip_id));
        println!("    {} static trips with this id", cands.len());
        for t in cands.into_iter().take(6) {
            let act: Vec<String> = (-1..=1).filter(|d| tt.trip_active(t, day + d)).map(|d| time::fmt_date(day + d)).collect();
            println!("    trip {} {} line {} active {:?}", t, tt.trip_gtfs_id(t), tt.trip_line(t).name, act);
            if act.is_empty() { continue; }
            for (p, &s) in tt.pattern_stops(tt.trips[t as usize].pattern).iter().enumerate() {
                let st = &tt.stops[s as usize];
                let f = |x: i32| format!("{:02}:{:02}:{:02}", x / 3600, x / 60 % 60, x % 60);
                println!(
                    "      {:>3} {:<24} {:<34} {:<6} {}/{}",
                    p, trunc(&tt.stations[st.station as usize].name, 24), st.sloid, format!("{}{}", st.label, st.sectors), f(tt.arr(t, p)), f(tt.dep(t, p))
                );
            }
        }
    }
}

fn main() -> Result<()> {
    let a = parse_args()?;
    let tt = match &a.timetable {
        Some(p) => {
            let t = Instant::now();
            let tt: Timetable = kante_core::io::load(Path::new(p), TIMETABLE_SCHEMA)?;
            let load = t.elapsed();
            let t = Instant::now();
            let m = Matcher::new(&tt);
            println!(
                "timetable {p} ({}): {} trips, {} stops, {} stations; load {:.2} s, Matcher {:.0} ms",
                tt.feed_version, tt.trips.len(), tt.stops.len(), tt.stations.len(), load.as_secs_f64(), t.elapsed().as_secs_f64() * 1e3
            );
            Some((tt, m))
        }
        None => None,
    };
    let (mut combined, mut siri_matches) = (LiveSnapshotBuilder::new(), HashMap::<(String, String), (Date, u32, MatchMethod)>::new());
    for file in &a.files {
        let data = std::fs::read(file).with_context(|| format!("read {file}"))?;
        let siri = is_siri(&data)?;
        println!("\n== {file} ({})", if siri { "SIRI-ET" } else { "GTFS-RT" });
        let mut best = f64::MAX;
        for _ in 0..a.runs {
            let (t, mut n) = (Instant::now(), 0usize);
            parse(&data, siri, |j| n += j.calls.len())?;
            best = best.min(t.elapsed().as_secs_f64());
        }
        println!("  parse            {:.1} ms ({:.0} MB/s, best of {})", best * 1e3, data.len() as f64 / 1e6 / best, a.runs);
        let mut js = Vec::new();
        let meta = parse(&data, siri, |j| js.push(j))?;
        if let Some((tt, _)) = &tt {
            if !meta.feed_version.is_empty() && meta.feed_version != tt.feed_version {
                println!("  WARNING: feed_version {:?} ≠ timetable {:?}", meta.feed_version, tt.feed_version);
            }
        }
        feed_stats(&meta, &js, data.len());
        let Some((tt, m)) = &tt else { continue };
        let (mut best, mut results) = (f64::MAX, Vec::new());
        for _ in 0..a.runs {
            let t = Instant::now();
            results = js.iter().map(|j| m.explain(tt, j)).collect();
            best = best.min(t.elapsed().as_secs_f64());
        }
        println!("  match            {:.1} ms ({:.1} µs/journey)", best * 1e3, best * 1e6 / js.len().max(1) as f64);
        let (mut best, mut snap_info) = (f64::MAX, String::new());
        for _ in 0..a.runs {
            let (t, mut b) = (Instant::now(), LiveSnapshotBuilder::with_capacity(8192));
            let counts = if siri { b.add_siri_et(tt, m, &data[..])? } else { b.add_gtfs_rt(tt, m, &data)? };
            let (dup, snap) = (b.duplicates, b.build());
            best = best.min(t.elapsed().as_secs_f64());
            snap_info = format!(
                "{} trips ({} matched, {dup} dup); obs {}, canc {}, skip {}, quays {}, max_delay {} s ({} ≥15m; common {} s)",
                snap.len(), counts.matched(), snap.iter().filter(|(_, _, l)| l.observed_pos >= 0).count(),
                snap.iter().filter(|(_, _, l)| l.cancelled).count(), snap.iter().map(|(_, _, l)| l.skipped_count()).sum::<usize>(),
                snap.iter().map(|(_, _, l)| l.quay_changes().len()).sum::<usize>(), snap.max_delay(), snap.late_trips().len(), snap.common_max_delay()
            );
        }
        println!("  snapshot         {:.1} ms  {snap_info}", best * 1e3);
        match_stats(tt, m, &js, &results);
        if a.unmatched > 0 {
            for (j, r) in js.iter().zip(&results).filter(|(_, r)| matches!(r, Err(e) if *e != Unmatched::Extra)).take(a.unmatched) {
                let first = j.calls.iter().find_map(|c| c.aimed_dep.or(c.aimed_arr)).map(time::fmt_iso).unwrap_or_default();
                println!("    {:?} {} {} {} → {} calls {} first {}", r.as_ref().err().unwrap(), j.journey_ref, j.operating_day, j.line_name, trunc(&j.destination, 24), j.calls.len(), first);
            }
        }
        for needle in &a.why { why(tt, m, &js, needle); }
        println!("  examples (feed time {}):", hm(meta.timestamp));
        for s in &a.stations { board(tt, s, &js, &results, meta.timestamp, a.examples); }
        if siri {
            for (j, r) in js.iter().zip(&results) {
                if let Ok(x) = r { siri_matches.insert((j.journey_ref.to_ascii_lowercase(), j.operating_day.clone()), (x.date, x.trip, x.method)); }
            }
        } else if !siri_matches.is_empty() {
            let (mut stat, mut shown) = (HashMap::<MatchMethod, (usize, usize)>::new(), 0);
            for (j, r) in js.iter().zip(&results) {
                let Ok(x) = r else { continue };
                let key = if j.journey_ref.to_ascii_lowercase().starts_with("ch:") { j.journey_ref.to_ascii_lowercase() }
                    else if let Some((_, rest)) = j.journey_ref.split_once(':') { format!("ch:1:servicejourney:{}", rest.to_ascii_lowercase()) }
                    else { continue };
                let Some(&(date, trip, method)) = siri_matches.get(&(key, j.operating_day.clone())) else { continue };
                let e = stat.entry(method).or_default();
                e.0 += 1;
                if (date, trip) == (x.date, x.trip) { e.1 += 1; } else if shown < 5 {
                    shown += 1;
                    println!("    differs: {} SIRI {:?}→{} vs GTFS→{}", j.journey_ref, method, tt.trip_gtfs_id(trip), tt.trip_gtfs_id(x.trip));
                }
            }
            for (method, (n, same)) in &stat { println!("  cross-check      {method:?}: {same}/{n} ({})", pct(*same, *n)); }
        }
        for r in results.into_iter().flatten() { if siri { combined.push(r); } else { combined.push_if_absent(r); } }
        combined.feed(meta);
    }
    if tt.is_some() && a.files.len() > 1 {
        let (dup, snap) = (combined.duplicates, combined.build());
        println!("\n== combined: {} trips, {dup} overlap, max_delay {} s, newest {}", snap.len(), snap.max_delay(), time::fmt_iso(snap.timestamp()));
        let mut per_day: HashMap<Date, usize> = HashMap::new();
        for (d, _, _) in snap.iter() { *per_day.entry(d).or_default() += 1; }
        let mut v: Vec<_> = per_day.into_iter().collect();
        v.sort();
        println!("   per day: {}", v.iter().map(|(d, n)| format!("{}: {n}", time::fmt_date(*d))).collect::<Vec<_>>().join(", "));
    }
    Ok(())
}
