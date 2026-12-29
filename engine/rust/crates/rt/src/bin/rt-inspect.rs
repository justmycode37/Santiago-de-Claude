//! Inspect saved SIRI-ET / GTFS-RT documents offline against a timetable.

use anyhow::{bail, Context, Result};
use kante_core::time::{self, Date};
use kante_core::{LiveView, Precision, Timetable, NONE, TIMETABLE_SCHEMA};
use kante_rt::{
    parse_gtfs_rt, parse_siri_et_auto, FeedMeta, LiveSnapshotBuilder, MatchMethod, MatchedTrip, Matcher, RtCall,
    RtJourney, Unmatched,
};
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
    let (mut a, mut it) = (
        Args { files: vec![], timetable: None, stations: vec![], examples: 12, runs: 3, why: vec![], unmatched: 0 },
        std::env::args().skip(1),
    );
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
                println!(
                    "usage: rt-inspect <feed>... [--timetable FILE] [--station NAME]... [--examples N] [--runs N]"
                );
                std::process::exit(0);
            }
            s if s.starts_with("--") => bail!("unknown option {s}"),
            _ => a.files.push(arg),
        }
    }
    if a.files.is_empty() {
        bail!("usage: rt-inspect <feed>... [--timetable FILE] [--station NAME]...");
    }
    if a.stations.is_empty() {
        a.stations = vec!["Bern".into(), "Bern, Bahnhof".into()];
    }
    Ok(a)
}
fn is_siri(data: &[u8]) -> Result<bool> {
    let mut head = [0u8; 64];
    let slice = if data.starts_with(&[0x1f, 0x8b]) {
        let n = std::io::Read::read(&mut flate2::read::MultiGzDecoder::new(data), &mut head)?;
        &head[..n]
    } else {
        &data[..data.len().min(64)]
    };
    Ok(slice.iter().copied().find(|b| !b.is_ascii_whitespace() && !matches!(b, 0xef | 0xbb | 0xbf)) == Some(b'<'))
}
fn parse(data: &[u8], siri: bool, mut sink: impl FnMut(RtJourney)) -> Result<FeedMeta> {
    if siri {
        parse_siri_et_auto(data, &mut sink)
    } else {
        parse_gtfs_rt(data, &mut sink)
    }
}
fn pct(a: usize, b: usize) -> String {
    if b == 0 {
        "–".into()
    } else {
        format!("{:.1} %", 100.0 * a as f64 / b as f64)
    }
}
fn hm(unix: i64) -> String {
    time::fmt_iso(unix).get(11..16).unwrap_or("").into()
}
fn trunc(s: &str, n: usize) -> String {
    if s.chars().count() <= n {
        s.into()
    } else {
        format!("{}…", s.chars().take(n - 1).collect::<String>())
    }
}
fn bench_best<T>(runs: usize, mut f: impl FnMut() -> Result<T>) -> Result<(f64, T)> {
    let (mut best, mut last) = (f64::MAX, None);
    for _ in 0..runs {
        let t = Instant::now();
        last = Some(f()?);
        best = best.min(t.elapsed().as_secs_f64());
    }
    Ok((best, last.unwrap()))
}
fn count_sorted<K: Eq + std::hash::Hash + Ord>(it: impl Iterator<Item = K>) -> Vec<(K, usize)> {
    let mut map: HashMap<K, usize> = HashMap::new();
    for k in it {
        *map.entry(k).or_default() += 1;
    }
    let mut v: Vec<_> = map.into_iter().collect();
    v.sort_by(|a, b| a.0.cmp(&b.0));
    v
}
fn quantiles(v: &mut [i64]) -> String {
    if v.is_empty() {
        return "no data".into();
    }
    v.sort_unstable();
    let q = |p: f64| v[((v.len() - 1) as f64 * p).round() as usize];
    let (z, l3) = (v.iter().filter(|&&x| x == 0).count(), v.iter().filter(|&&x| x >= 180).count());
    format!(
        "n {}  min {}  p10 {}  median {}  p90 {}  p99 {}  max {} s; 0: {}; ≥3m: {}",
        v.len(),
        v[0],
        q(0.10),
        q(0.50),
        q(0.90),
        q(0.99),
        v[v.len() - 1],
        pct(z, v.len()),
        pct(l3, v.len())
    )
}
fn operator_key(j: &RtJourney) -> String {
    if !j.operator_ref.is_empty() {
        return j.operator_ref.clone();
    }
    match j.journey_ref.split_once(':') {
        Some((a, b)) if a.len() == 2 && a.bytes().all(|c| c.is_ascii_digit()) => {
            format!("agency {}", b.split(':').next().unwrap_or(""))
        }
        Some(("ch", _)) => j.journey_ref.split(':').take(4).collect::<Vec<_>>().join(":"),
        _ => "(no operator)".into(),
    }
}
fn feed_stats(meta: &FeedMeta, js: &[RtJourney], bytes: usize) {
    let calls: usize = js.iter().map(|j| j.calls.len()).sum();
    let cj = |f: fn(&RtJourney) -> bool| js.iter().filter(|j| f(j)).count();
    let cc = |f: fn(&RtCall) -> bool| js.iter().flat_map(|j| &j.calls).filter(|c| f(c)).count();
    let days: Vec<_> = count_sorted(js.iter().map(|j| j.operating_day.as_str()))
        .into_iter()
        .map(|(d, n)| format!("{d}: {n}"))
        .collect();
    let split =
        |w: &[RtCall]| w[0].recorded && !w[1].recorded && w[0].order == w[1].order && w[0].stop_ref == w[1].stop_ref;
    let splits: usize = js.iter().map(|j| j.calls.windows(2).filter(|w| split(w)).count()).sum();
    let (cur_pf, mut lv, mut dep, mut act) = (cc(|c| !c.platform.is_empty()), [0usize; 4], Vec::new(), Vec::new());
    for c in js.iter().flat_map(|j| &j.calls) {
        lv[match c.stop_ref.to_ascii_lowercase().strip_prefix("ch:1:sloid:") {
            Some(r) if r.contains("_gen") => 3,
            Some(r) if r.contains(':') => 0,
            Some(_) => 1,
            None => 2,
        }] += 1;
        if !c.cancelled {
            if let Some(d) = c.aimed_dep.zip(c.expected_dep).map(|(a, e)| e - a).or_else(|| c.dep_delay.map(i64::from))
            {
                dep.push(d);
            }
            if let Some((a, e)) = c.aimed_dep.zip(c.actual_dep) {
                act.push(e - a);
            }
        }
    }
    let (sjy, none) =
        (cj(|j| j.journey_ref.to_ascii_lowercase().starts_with("ch:1:sjyid:")), cj(|j| j.journey_ref.is_empty()));
    println!(
        "  feed timestamp   {} ({})  feed_version {:?}  size {:.1} MB\n  journeys         {}   calls {calls}\n  operating days   {}\n\
         \x20 journey flags    cancelled {}  extra {}  monitored {}  unmonitored {}  inaccurate {}\n\
         \x20 journey ids      sjyid {sjy}  other {}  none {none}  gtfs trip_id {}\n\
         \x20 actual / calls   {} journeys ({} recorded, {} act_arr, {} act_dep)  cancelled {}  extra {}  no_data {}  split {splits}\n\
         \x20 platforms        current {cur_pf} ({})  planned {}  quay_ref {}\n\
         \x20 stop refs        quay {} ({})  stop {}  gen {}  other {}\n  forecast dep     {}",
        meta.timestamp, time::fmt_iso(meta.timestamp), meta.feed_version, bytes as f64 / 1e6, js.len(), days.join(", "),
        cj(|j| j.cancelled), cj(|j| j.extra), cj(|j| j.monitored), cj(|j| !j.monitored), cj(|j| j.prediction_inaccurate),
        js.len() - sjy - none, cj(|j| !j.trip_id.is_empty()), cj(|j| j.calls.iter().any(|c| c.actual_arr.is_some() || c.actual_dep.is_some())),
        cc(|c| c.recorded), cc(|c| c.actual_arr.is_some()), cc(|c| c.actual_dep.is_some()), cc(|c| c.cancelled), cc(|c| c.extra_call), cc(|c| c.no_data),
        pct(cur_pf, calls), cc(|c| !c.planned_platform.is_empty()), cc(|c| !c.quay_ref.is_empty()), lv[0], pct(lv[0], calls), lv[1], lv[3], lv[2], quantiles(&mut dep)
    );
    if !act.is_empty() {
        println!("  measured dep     {}", quantiles(&mut act));
    }
}
#[derive(Default)]
struct OpStat {
    total: usize,
    by_id: usize,
    fallback: usize,
    unmatched: usize,
    agency: HashMap<u32, usize>,
    example: String,
}
fn match_stats(tt: &Timetable, m: &Matcher, js: &[RtJourney], results: &[Result<MatchedTrip, Unmatched>]) {
    let (mut meth, mut unm, mut c, mut p, mut d) = ([0usize; 3], [0usize; 5], [0usize; 10], [0usize; 6], [0usize; 4]);
    let (mut big, mut ops) = (Vec::new(), HashMap::<String, OpStat>::new());
    for (j, r) in js.iter().zip(results) {
        (c[0], c[3], c[4]) = (
            c[0] + !j.extra as usize,
            c[3] + j.calls.len(),
            c[4] + j.calls.iter().filter(|x| m.station_of_ref(tt, &x.stop_ref).is_none()).count(),
        );
        let o = ops.entry(operator_key(j)).or_default();
        o.total += 1;
        match r {
            Ok(x) => {
                meth[x.method as usize] += 1;
                c[1] += !j.extra as usize;
                c[2] += (time::parse_date(&j.operating_day) != Some(x.date)) as usize;
                (c[5], c[6], c[7]) =
                    (c[5] + x.calls as usize, c[6] + x.aligned as usize, c[7] + x.on_schedule as usize);
                (c[8], c[9]) = (c[8] + x.implausible as usize, c[9] + (x.implausible > 0) as usize);
                (o.fallback, o.by_id) = (
                    o.fallback + (x.method == MatchMethod::Fallback) as usize,
                    o.by_id + (x.method != MatchMethod::Fallback) as usize,
                );
                *o.agency.entry(tt.trip_line(x.trip).agency).or_default() += 1;
                let stops = tt.pattern_stops(tt.trips[x.trip as usize].pattern);
                for (pos, planned, _) in &x.platform_changes {
                    p[if planned.is_empty() {
                        2
                    } else if x.live.quay_at(*pos as usize) != NONE {
                        0
                    } else {
                        1
                    }] += 1;
                }
                let mut silent = 0;
                for &(pos, _) in
                    x.live.quay_changes().iter().filter(|(pos, _)| !x.platform_changes.iter().any(|ch| ch.0 == *pos))
                {
                    (silent, p[4]) = (
                        silent + 1,
                        p[4] + (tt.stops[stops[pos as usize] as usize].precision == Precision::Station) as usize,
                    );
                }
                (p[3], p[5]) = (p[3] + silent, p[5] + (!x.platform_changes.is_empty() || silent > 0) as usize);
                if !x.live.cancelled {
                    let (max, min) = (
                        x.live.dep_delays().max().unwrap_or(0),
                        x.live.dep_delays().chain(x.live.arr_delays()).min().unwrap_or(0),
                    );
                    (d[0], d[1], d[2]) =
                        (d[0] + (max >= 3600) as usize, d[1] + (max >= 10_800) as usize, d[2] + (min <= -600) as usize);
                    let times = tt.trip_times(x.trip);
                    let at = |e: usize| {
                        times.get(e) as i64
                            + if e.is_multiple_of(2) { x.live.arr_delay_at(e / 2) } else { x.live.dep_delay_at(e / 2) }
                                as i64
                    };
                    d[3] += (1..2 * x.live.len()).any(|e| at(e) < at(e - 1)) as usize;
                    if max >= 3600 || min <= -600 {
                        let sample: Vec<_> = x.live.dep_delays().take(6).collect();
                        big.push((
                            if max >= 3600 { max } else { min },
                            format!(
                                "{} line {} → {} [{}] {sample:?}",
                                j.journey_ref, j.line_name, j.destination, j.operator_ref
                            ),
                        ));
                    }
                }
            }
            Err(e) => {
                unm[*e as usize] += 1;
                if *e != Unmatched::Extra {
                    o.unmatched += 1;
                    if o.example.is_empty() {
                        o.example = format!("{} line {} → {} ({e:?})", j.journey_ref, j.line_name, j.destination);
                    }
                }
            }
        }
    }
    let matched = meth[0] + meth[1] + meth[2];
    big.sort_by_key(|b| -b.0.abs());
    println!(
        "  matched          {matched}/{} ({})  trip_id {}  sjyid {}  fallback {}  regular {}  other_day {}\n\
         \x20 unmatched        {} (extra {}, id_no_fit {}, not_found {}, no_stops {}, bad_day {})\n\
         \x20 calls            {} (unknown {} {}); matched {}: aligned {} ({}), on_sched {} ({}); implausible {} in {} trips\n\
         \x20 platforms        resolved {}  text {}  unlabelled {}  by_ref {} (refined {})  trips {}\n\
         \x20 delays           ≥1h: {}  ≥3h: {}  ≤-10m: {}  backwards: {}",
        js.len(), pct(matched, js.len()), meth[0], meth[1], meth[2], pct(c[1], c[0]), c[2], js.len() - matched, unm[1], unm[3], unm[4], unm[2], unm[0],
        c[3], c[4], pct(c[4], c[3]), c[5], c[6], pct(c[6], c[5]), c[7], pct(c[7], c[5]), c[8], c[9], p[0], p[1], p[2], p[3], p[4], p[5], d[0], d[1], d[2], d[3]
    );
    for (val, text) in big.iter().take(10) {
        println!("      {val:>7} s  {}", trunc(text, 190));
    }
    let name = |o: &OpStat| {
        o.agency
            .iter()
            .max_by_key(|(_, &n)| n)
            .map_or_else(|| "?".into(), |(&a, _)| tt.agencies[a as usize].name.clone())
    };
    let mut v: Vec<_> = ops.iter().collect();
    v.sort_by(|a, b| b.1.total.cmp(&a.1.total).then(a.0.cmp(b.0)));
    println!("  operators        {} distinct (top 15):", v.len());
    for (k, o) in v.iter().take(15) {
        println!(
            "    {:<28} {:<34} {:>6} {:>6} {:>8} {:>8}",
            k,
            trunc(&name(o), 34),
            o.total,
            o.by_id,
            o.fallback,
            o.unmatched
        );
    }
    v.sort_by(|a, b| b.1.unmatched.cmp(&a.1.unmatched).then(a.0.cmp(b.0)));
    println!("  unmatched by operator:");
    for (k, o) in v.iter().filter(|(_, o)| o.unmatched > 0).take(15) {
        println!(
            "    {:<28} {:<28} {:>4}/{:>4}  {}",
            k,
            trunc(&name(o), 28),
            o.unmatched,
            o.total,
            trunc(&o.example, 100)
        );
    }
}
fn board(
    tt: &Timetable,
    station_name: &str,
    js: &[RtJourney],
    results: &[Result<MatchedTrip, Unmatched>],
    now: i64,
    limit: usize,
) {
    let Some(station) = tt.stations.iter().position(|s| s.name == station_name) else {
        return println!("  station {station_name:?} not found");
    };
    let mut rows: Vec<(i64, bool, String)> = Vec::new();
    for (j, x) in js.iter().zip(results).filter_map(|(j, r)| Some((j, r.as_ref().ok()?))) {
        let stops = tt.pattern_stops(tt.trips[x.trip as usize].pattern);
        for (p, &s) in stops.iter().enumerate() {
            let sched = time::to_unix(x.date, tt.dep(x.trip, p));
            if tt.stops[s as usize].station as usize != station || p + 1 == stops.len() || sched < now - 300 {
                continue;
            }
            let (st, change, quay) =
                (&tt.stops[s as usize], x.platform_changes.iter().find(|c| c.0 as usize == p), x.live.quay_at(p));
            let (planned, qtag) = (
                format!("{}{}", st.label, st.sectors),
                if quay != NONE { format!(" [{}]", tt.stops[quay as usize].sloid) } else { " [text]".into() },
            );
            let platform = match change {
                Some((_, a, b)) => format!("{} → {b}{qtag}", if a.is_empty() { "?" } else { a }),
                None if quay != NONE => format!("{planned} →{qtag}"),
                None => planned,
            };
            let (line, state) = (
                tt.trip_line(x.trip),
                if x.live.is_skipped(p) { "CANCELLED".into() } else { format!("{:+} s", x.live.dep_delay_at(p)) },
            );
            let dest =
                if j.destination.is_empty() { tt.str(tt.trips[x.trip as usize].headsign) } else { &j.destination };
            rows.push((
                sched,
                change.is_some_and(|c| !c.1.is_empty()),
                format!(
                    "{}  {:<7} {:<28} {:<26} {:<10} {:<9} {}",
                    hm(sched),
                    trunc(&line.name, 7),
                    trunc(dest, 28),
                    trunc(&platform, 26),
                    state,
                    ["trip id", "sjyid", "fallback"][x.method as usize],
                    trunc(&tt.agencies[line.agency as usize].name, 24)
                ),
            ));
        }
    }
    rows.sort();
    let changed: Vec<_> = rows.iter().filter(|r| r.1).collect();
    println!("  {station_name:?}: {} departures, {} platform changes", rows.len(), changed.len());
    for r in &changed {
        println!("  * {}", r.2);
    }
    for r in rows.iter().filter(|r| !r.1).take(limit) {
        println!("    {}", r.2);
    }
}
fn why(tt: &Timetable, m: &Matcher, js: &[RtJourney], needle: &str) {
    let local = |t: Option<i64>| t.map_or_else(|| "--:--:--".into(), |t| time::fmt_iso(t)[11..19].to_string());
    let hms = |x: i32| format!("{:02}:{:02}:{:02}", x / 3600, x / 60 % 60, x % 60);
    for j in js.iter().filter(|j| j.journey_ref.contains(needle) || j.trip_id.contains(needle)).take(3) {
        println!(
            "\n--- {} / {:?} day {} line {} → {} (canc {}, extra {})",
            j.journey_ref, j.trip_id, j.operating_day, j.line_name, j.destination, j.cancelled, j.extra
        );
        match m.explain(tt, j) {
            Ok(x) => println!(
                "    MATCHED {:?} trip {} ({}) on {} aligned {}/{} sched {}; dep {:?}; changes {:?}",
                x.method,
                x.trip,
                tt.trip_gtfs_id(x.trip),
                time::fmt_date(x.date),
                x.aligned,
                x.calls,
                x.on_schedule,
                x.live.dep_delays().collect::<Vec<_>>(),
                x.platform_changes
            ),
            Err(e) => println!("    UNMATCHED: {e:?}"),
        }
        for c in &j.calls {
            let st = m
                .station_of_ref(tt, &c.stop_ref)
                .map_or_else(|| "?".into(), |s| trunc(&tt.stations[s as usize].name, 24));
            println!(
                "    {:>3} {:<28} {:<24} aimed {}/{} exp {}/{} act {}/{} pf {:?}{}{}",
                c.order,
                c.stop_ref,
                st,
                local(c.aimed_arr),
                local(c.aimed_dep),
                local(c.expected_arr),
                local(c.expected_dep),
                local(c.actual_arr),
                local(c.actual_dep),
                c.platform,
                if c.extra_call { " EXTRA" } else { "" },
                if c.cancelled { " CANC" } else { "" }
            );
        }
        let Some(day) = time::parse_date(&j.operating_day) else { continue };
        let cands: Vec<u32> = m.trips_of_journey(tt, &j.journey_ref).chain(m.trip_of_gtfs_id(tt, &j.trip_id)).collect();
        println!("    {} static trips with this id", cands.len());
        for t in cands.into_iter().take(6) {
            let act: Vec<String> =
                (-1..=1).filter(|d| tt.trip_active(t, day + d)).map(|d| time::fmt_date(day + d)).collect();
            println!("    trip {} {} line {} active {:?}", t, tt.trip_gtfs_id(t), tt.trip_line(t).name, act);
            if act.is_empty() {
                continue;
            }
            for (p, &s) in tt.pattern_stops(tt.trips[t as usize].pattern).iter().enumerate() {
                let st = &tt.stops[s as usize];
                println!(
                    "      {:>3} {:<24} {:<34} {:<6} {}/{}",
                    p,
                    trunc(&tt.stations[st.station as usize].name, 24),
                    st.sloid,
                    format!("{}{}", st.label, st.sectors),
                    hms(tt.arr(t, p)),
                    hms(tt.dep(t, p))
                );
            }
        }
    }
}
fn main() -> Result<()> {
    let a = parse_args()?;
    let tt = a
        .timetable
        .as_deref()
        .map(|p| -> Result<_> {
            let t = Instant::now();
            let tt: Timetable = kante_core::io::load(Path::new(p), TIMETABLE_SCHEMA)?;
            let (load, t2) = (t.elapsed(), Instant::now());
            let m = Matcher::new(&tt);
            println!(
                "timetable {p} ({}): {} trips, {} stops, {} stations; load {:.2} s, Matcher {:.0} ms",
                tt.feed_version,
                tt.trips.len(),
                tt.stops.len(),
                tt.stations.len(),
                load.as_secs_f64(),
                t2.elapsed().as_secs_f64() * 1e3
            );
            Ok((tt, m))
        })
        .transpose()?;
    let (mut combined, mut siri_matches) =
        (LiveSnapshotBuilder::new(), HashMap::<(String, String), (Date, u32, MatchMethod)>::new());
    for file in &a.files {
        let data = std::fs::read(file).with_context(|| format!("read {file}"))?;
        let siri = is_siri(&data)?;
        println!("\n== {file} ({})", if siri { "SIRI-ET" } else { "GTFS-RT" });
        let (best, _) = bench_best(a.runs, || {
            let mut n = 0;
            parse(&data, siri, |j| n += j.calls.len())?;
            Ok(n)
        })?;
        println!(
            "  parse            {:.1} ms ({:.0} MB/s, best of {})",
            best * 1e3,
            data.len() as f64 / 1e6 / best,
            a.runs
        );
        let mut js = Vec::new();
        let meta = parse(&data, siri, |j| js.push(j))?;
        if let Some((tt, _)) = &tt {
            if !meta.feed_version.is_empty() && meta.feed_version != tt.feed_version {
                println!("  WARNING: feed_version {:?} ≠ timetable {:?}", meta.feed_version, tt.feed_version);
            }
        }
        feed_stats(&meta, &js, data.len());
        let Some((tt, m)) = &tt else { continue };
        let (best, results) = bench_best(a.runs, || Ok(js.iter().map(|j| m.explain(tt, j)).collect::<Vec<_>>()))?;
        println!("  match            {:.1} ms ({:.1} µs/journey)", best * 1e3, best * 1e6 / js.len().max(1) as f64);
        let (best, snap_info) = bench_best(a.runs, || {
            let mut b = LiveSnapshotBuilder::with_capacity(8192);
            let counts = if siri { b.add_siri_et(tt, m, &data[..])? } else { b.add_gtfs_rt(tt, m, &data)? };
            let (dup, snap) = (b.duplicates, b.build());
            Ok(format!("{} trips ({} matched, {dup} dup); obs {}, canc {}, skip {}, quays {}, max_delay {} s ({} ≥15m; common {} s)",
                snap.len(), counts.matched(), snap.iter().filter(|(_, _, l)| l.observed_pos >= 0).count(),
                snap.iter().filter(|(_, _, l)| l.cancelled).count(), snap.iter().map(|(_, _, l)| l.skipped_count()).sum::<usize>(),
                snap.iter().map(|(_, _, l)| l.quay_changes().len()).sum::<usize>(), snap.max_delay(), snap.late_trips().len(), snap.common_max_delay()))
        })?;
        println!("  snapshot         {:.1} ms  {snap_info}", best * 1e3);
        match_stats(tt, m, &js, &results);
        for (j, e) in js
            .iter()
            .zip(&results)
            .filter_map(|(j, r)| r.as_ref().err().filter(|e| **e != Unmatched::Extra).map(|e| (j, e)))
            .take(a.unmatched)
        {
            let first = j.calls.iter().find_map(|c| c.aimed_dep.or(c.aimed_arr)).map(time::fmt_iso).unwrap_or_default();
            println!(
                "    {e:?} {} {} {} → {} calls {} first {first}",
                j.journey_ref,
                j.operating_day,
                j.line_name,
                trunc(&j.destination, 24),
                j.calls.len()
            );
        }
        for needle in &a.why {
            why(tt, m, &js, needle);
        }
        println!("  examples (feed time {}):", hm(meta.timestamp));
        for s in &a.stations {
            board(tt, s, &js, &results, meta.timestamp, a.examples);
        }
        if siri {
            for (j, x) in js.iter().zip(&results).filter_map(|(j, r)| Some((j, r.as_ref().ok()?))) {
                siri_matches
                    .insert((j.journey_ref.to_ascii_lowercase(), j.operating_day.clone()), (x.date, x.trip, x.method));
            }
        } else if !siri_matches.is_empty() {
            let (mut stat, mut shown) = (HashMap::<MatchMethod, (usize, usize)>::new(), 0);
            for (j, x) in js.iter().zip(&results).filter_map(|(j, r)| Some((j, r.as_ref().ok()?))) {
                let lower = j.journey_ref.to_ascii_lowercase();
                let key = if lower.starts_with("ch:") {
                    lower
                } else if let Some((_, rest)) = lower.split_once(':') {
                    format!("ch:1:servicejourney:{rest}")
                } else {
                    continue;
                };
                let Some(&(date, trip, method)) = siri_matches.get(&(key, j.operating_day.clone())) else { continue };
                let e = stat.entry(method).or_default();
                e.0 += 1;
                if (date, trip) == (x.date, x.trip) {
                    e.1 += 1;
                } else if shown < 5 {
                    shown += 1;
                    println!(
                        "    differs: {} SIRI {:?}→{} vs GTFS→{}",
                        j.journey_ref,
                        method,
                        tt.trip_gtfs_id(trip),
                        tt.trip_gtfs_id(x.trip)
                    );
                }
            }
            for (method, (n, same)) in &stat {
                println!("  cross-check      {method:?}: {same}/{n} ({})", pct(*same, *n));
            }
        }
        for r in results.into_iter().flatten() {
            if siri {
                combined.push(r);
            } else {
                combined.push_if_absent(r);
            }
        }
        combined.feed(meta);
    }
    if tt.is_some() && a.files.len() > 1 {
        let (dup, snap) = (combined.duplicates, combined.build());
        println!(
            "\n== combined: {} trips, {dup} overlap, max_delay {} s, newest {}",
            snap.len(),
            snap.max_delay(),
            time::fmt_iso(snap.timestamp())
        );
        let per_day: Vec<_> = count_sorted(snap.iter().map(|(d, _, _)| d))
            .into_iter()
            .map(|(d, n)| format!("{}: {n}", time::fmt_date(d)))
            .collect();
        println!("   per day: {}", per_day.join(", "));
    }
    Ok(())
}
