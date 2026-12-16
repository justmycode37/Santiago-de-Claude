//! Dev tool: run the GTFS import, print statistics, check the result against
//! known facts of the national feed and write `data/built/timetable.bin`.
//!
//! ```text
//! gtfs-import [--gtfs ZIP] [--atlas DIR | --no-atlas] [--out FILE | --no-save]
//!             [--min-headway SECS] [--date YYYY-MM-DD] [--check FILE]
//!             [--dump-sample N FILE] [--station DIDOK|NAME]... [--names TEXT|~N|=ID-PREFIX]...
//! gtfs-import --data DIR --regions ch,de,at [--today YYYY-MM-DD] [--join-report FILE]
//!             [--train NUMBER]... [--inland OPERATOR|all]... [--numbers FILE] [--out FILE | --no-save] [--date YYYY-MM-DD]
//! ```
//! The second form imports the feeds of several regions (`kante_core::region`) from a data directory into one
//! timetable, as `kante build --regions` does, and prints the join's report; `--train` prints every trip with
//! that train number on `--date`: its calls with platforms, its aliases and what it continues as; `--inland`
//! the patterns of an operator (part of its name, or `all`) that call inside a region which keeps the rides
//! inside it for its own feeds, the calls inside in brackets; `--numbers` writes every station trains call at, of a
//! country that has station numbers, as TSV (key, name, number: 0 where none), to check them.
//! Paths default to `data/raw/gtfs/gtfs.zip`, `data/raw/atlas` and
//! `data/built/timetable.bin` under the project root (found from the current
//! directory or its parents). `--check FILE` loads an existing cache instead
//! of importing. `--dump-sample N FILE` writes N evenly spaced trips (stops,
//! times, flags, running days) as TSV for an independent comparison with the
//! raw feed. `--station` prints the stops of a station (DiDok number or exact name).

use anyhow::{anyhow, bail, Context, Result};
use kante_core::time::{self, Date};
use kante_core::*;
use kante_gtfs::{feed_inputs, import_feeds, number_sources, station_numbers, verify, FeedInput, ImportReport, RegistryInput};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::Instant;

fn project_root() -> PathBuf {
    let mut dir = std::env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
    loop {
        if dir.join("data/raw").is_dir() {
            return dir;
        }
        if !dir.pop() {
            return PathBuf::from(".");
        }
    }
}

fn peak_rss_mb() -> Option<u64> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    let line = status.lines().find(|l| l.starts_with("VmHWM:"))?;
    line.split_whitespace().nth(1)?.parse::<u64>().ok().map(|kb| kb / 1024)
}

fn hms(s: i32) -> String {
    format!("{:02}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60)
}

fn main() -> Result<()> {
    let root = project_root();
    let mut gtfs = root.join("data/raw/gtfs/gtfs.zip");
    let mut atlas = Some(root.join("data/raw/atlas"));
    let mut out = Some(root.join("data/built/timetable.bin"));
    let mut min_headway = 300u32;
    let mut date = time::parse_date("2026-11-20").unwrap();
    let mut check: Option<PathBuf> = None;
    let mut dump: Option<(usize, PathBuf)> = None;
    let mut extra_stations: Vec<String> = Vec::new();
    let mut data: Option<PathBuf> = None;
    let mut regions = String::from("ch");
    let mut today: Option<Date> = None;
    let mut join_report: Option<PathBuf> = None;
    let mut trains: Vec<u64> = Vec::new();
    let mut names: Vec<String> = Vec::new();
    let mut inland: Vec<String> = Vec::new();
    let mut numbers_out: Option<PathBuf> = None;
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        let mut val = |name: &str| args.next().ok_or_else(|| anyhow!("{name} needs a value"));
        match a.as_str() {
            "--gtfs" => gtfs = val("--gtfs")?.into(),
            "--atlas" => atlas = Some(val("--atlas")?.into()),
            "--no-atlas" => atlas = None,
            "--out" => out = Some(val("--out")?.into()),
            "--no-save" => out = None,
            "--min-headway" => min_headway = val("--min-headway")?.parse().context("--min-headway")?,
            "--date" => date = time::parse_date(&val("--date")?).ok_or_else(|| anyhow!("--date: expected YYYY-MM-DD"))?,
            "--check" => check = Some(val("--check")?.into()),
            "--station" => extra_stations.push(val("--station")?),
            "--data" => data = Some(val("--data")?.into()),
            "--regions" => regions = val("--regions")?,
            "--today" => today = Some(time::parse_date(&val("--today")?).ok_or_else(|| anyhow!("--today: expected YYYY-MM-DD"))?),
            "--join-report" => join_report = Some(val("--join-report")?.into()),
            "--train" => trains.push(val("--train")?.parse().context("--train NUMBER")?),
            "--names" => names.push(val("--names")?),
            "--inland" => inland.push(val("--inland")?),
            "--numbers" => numbers_out = Some(val("--numbers")?.into()),
            "--dump-sample" => {
                let n = val("--dump-sample")?.parse().context("--dump-sample N FILE")?;
                dump = Some((n, val("--dump-sample")?.into()));
            }
            "-h" | "--help" => {
                println!("gtfs-import [--gtfs ZIP] [--atlas DIR | --no-atlas] [--out FILE | --no-save] [--min-headway SECS] [--date YYYY-MM-DD] [--check FILE] [--dump-sample N FILE] [--station DIDOK|NAME]... [--names TEXT|~N|=ID-PREFIX]...");
                return Ok(());
            }
            other => bail!("unknown argument {other}"),
        }
    }

    let (tt, report) = match &check {
        Some(path) => {
            let t = Instant::now();
            let tt: Timetable = io::load(path, TIMETABLE_SCHEMA)?;
            println!("loaded {} in {:.2} s", path.display(), t.elapsed().as_secs_f64());
            (tt, None)
        }
        None if data.is_some() => {
            let dir = data.as_ref().expect("checked");
            let regions = kante_core::region::parse(&regions).map_err(|e| anyhow!("--regions: {e}"))?;
            let (inputs, missing) = feed_inputs(dir, &regions, min_headway)?;
            for m in &missing {
                println!("WARNING: {m}");
            }
            for i in &inputs {
                println!("feed {}: {}{}", i.id, i.zip.display(), i.registries.iter().map(|r| format!("  registry {}", r.path.display())).collect::<String>());
            }
            let t = Instant::now();
            let mut imported = import_feeds(&inputs, today)?;
            println!("imported {} feeds in {:.1} s; peak RSS after import: {} MB", inputs.len(), t.elapsed().as_secs_f64(), peak_rss_mb().unwrap_or(0));
            for (i, rep) in inputs.iter().zip(&imported.reports) {
                println!("\n==== feed {} ====\n{rep}", i.id);
            }
            println!("\n{}", imported.join);
            if let Some(path) = &join_report {
                std::fs::write(path, imported.join.to_string()).with_context(|| format!("write {}", path.display()))?;
            }
            if let Err(e) = imported.join.check() {
                println!("JOIN CHECK FAILED: {e:#}");
            }
            let (sources, missing) = number_sources(dir, &regions);
            for m in &missing {
                println!("WARNING: {m}");
            }
            let mut tt = imported.timetable;
            println!("{}", station_numbers(&mut tt, &sources)?);
            (tt, Some(imported.reports.remove(0)))
        }
        None => {
            println!("importing {}\n  atlas: {}", gtfs.display(), atlas.as_ref().map(|p| p.display().to_string()).unwrap_or_else(|| "(none)".into()));
            let mut input = FeedInput::of(&kante_core::region::CH.feeds[0], gtfs, min_headway)?;
            input.registries.extend(atlas.map(|path| RegistryInput { id: "atlas".into(), format: "atlas".into(), path }));
            let mut imported = import_feeds(&[input], today)?;
            let (tt, rep) = (imported.timetable, imported.reports.remove(0));
            println!("{rep}");
            println!("peak RSS after import: {} MB", peak_rss_mb().unwrap_or(0));
            (tt, Some(rep))
        }
    };

    let t = Instant::now();
    let verified = verify(&tt);
    match &verified {
        Ok(()) => println!("\nverify: OK ({:.2} s)", t.elapsed().as_secs_f64()),
        Err(e) => println!("\nverify: FAILED: {e:#}"),
    }

    summary(&tt, report.as_ref(), date);
    if tt.feeds.first().is_none_or(|f| f.id == "ch") {
        bern(&tt);
        gornergrat(&tt, date);
        frequency_example(&tt, date);
    }
    ranking(&tt);
    if tt.feeds.len() > 1 {
        feeds(&tt, date);
    }
    for q in &names {
        print_names(&tt, q);
    }
    for &n in &trains {
        train(&tt, n, date);
    }
    for q in &inland {
        print_inland(&tt, q);
    }
    for q in &extra_stations {
        let didok = q.parse::<u32>().ok().or_else(|| tt.stations.iter().enumerate().find(|(i, _)| tt.station_name(*i as u32) == q).map(|(_, s)| s.didok));
        match didok {
            Some(d) if d != 0 => print_station(&tt, d),
            _ => println!("\nstation {q}: NOT FOUND (or it has no DiDok number)"),
        }
    }

    if let Some(path) = &numbers_out {
        write_numbers(&tt, path)?;
        println!("\nwrote the station numbers to {}", path.display());
    }
    verified?;
    if let Some((n, path)) = &dump {
        dump_sample(&tt, *n, path)?;
        println!("\nwrote sample of {n} trips to {}", path.display());
    }
    if let (Some(path), None) = (&out, &check) {
        let t = Instant::now();
        io::save(path, TIMETABLE_SCHEMA, &tt)?;
        let size = std::fs::metadata(path)?.len();
        println!("\nwrote {} ({:.1} MB) in {:.2} s", path.display(), size as f64 / (1 << 20) as f64, t.elapsed().as_secs_f64());
    }
    println!("peak RSS overall: {} MB", peak_rss_mb().unwrap_or(0));
    Ok(())
}

/// `--numbers`: every station trains call at, of a country some station has a number in, as TSV: its key, its
/// name and its number (0 where none).
fn write_numbers(tt: &Timetable, path: &Path) -> Result<()> {
    use std::fmt::Write as _;
    let n = tt.stations.len() as StationIdx;
    let countries: Vec<&str> = (0..n).filter(|&s| tt.station_number(s) != 0).map(|s| tt.station_country(s)).collect::<std::collections::BTreeSet<_>>().into_iter().collect();
    let rail = Mode::Rail.bit() | Mode::RackRail.bit();
    let mut out = String::from("key\tname\tnumber\n");
    for s in (0..n).filter(|&s| tt.stations[s as usize].modes & rail != 0 && countries.contains(&tt.station_country(s))) {
        let _ = writeln!(out, "{}\t{}\t{}", tt.station_key(s), tt.station_name(s), tt.station_number(s));
    }
    std::fs::write(path, out).with_context(|| format!("write {}", path.display()))
}

/// The patterns of the operators named `query` (part of the name; "all": every one) that carry the inland mark:
/// each with its trips, one trip's id and its calls, those with an inland number in brackets.
fn print_inland(tt: &Timetable, query: &str) {
    println!("\n== patterns with calls inside a region that keeps its inland rides: operator {query} ==");
    let (mut patterns, mut trips) = (0u64, 0u64);
    for (p, pat) in tt.patterns.iter().enumerate() {
        let operator = tt.agency_name(tt.lines[pat.line as usize].agency);
        if pat.marks & PATTERN_INLAND == 0 || pat.n_trips == 0 || !(query == "all" || operator.contains(query)) {
            continue;
        }
        patterns += 1;
        trips += pat.n_trips as u64;
        let (stops, flags) = (tt.pattern_stops(p as u32), tt.pattern_flags(p as u32));
        let t = pat.trips_off;
        let calls: Vec<String> = stops
            .iter()
            .zip(flags)
            .map(|(&s, &f)| {
                let name = tt.station_name(tt.stops[s as usize].station);
                if inland_of(f) != 0 { format!("[{name}]") } else { name.to_string() }
            })
            .collect();
        let line = &tt.lines[pat.line as usize];
        println!(
            "{} · {} {} · {} trips · {}{} {} · {}",
            tt.feeds.get(tt.trip_feed(t) as usize).map_or("?", |f| f.id.as_str()),
            operator,
            tt.meta_str(line.name),
            pat.n_trips,
            tt.trip_gtfs_id(t),
            if tt.trips[t as usize].flags & TRIP_PIECE != 0 { " (piece)" } else { "" },
            hms(tt.dep(t, 0)),
            calls.join(" – ")
        );
    }
    println!("{patterns} patterns, {trips} trips");
}

/// What each feed brought, and what runs of it on `date`.
fn feeds(tt: &Timetable, date: Date) {
    println!("\n== feeds ==");
    for (f, feed) in tt.feeds.iter().enumerate() {
        let f = f as FeedIdx;
        let trips = (0..tt.trips.len() as u32).filter(|&t| tt.trip_feed(t) == f).count();
        let active = (0..tt.trips.len() as u32).filter(|&t| tt.trip_feed(t) == f && tt.trip_active(t, date)).count();
        let stations = (0..tt.stations.len() as u32).filter(|&s| tt.station_feed(s) == f).count();
        let stops = (0..tt.stops.len() as u32).filter(|&s| tt.stop_feed(s) == f).count();
        let patterns = tt.patterns.iter().filter(|p| p.n_trips > 0 && tt.trip_feed(p.trips_off) == f).count();
        println!(
            "{} ({}): {} .. {}  stations {}  stops {}  patterns {}  trips {} ({} on {})",
            feed.id,
            feed.name,
            time::fmt_date(feed.start_date),
            time::fmt_date(feed.end_date),
            stations,
            stops,
            patterns,
            trips,
            active,
            time::fmt_date(date)
        );
    }
    let mut src = [0usize; 6];
    for s in 0..tt.stops.len() as u32 {
        src[tt.stop_source(s) as usize] += 1;
    }
    println!("positions from: feed {}  atlas {}  zhv {}  osm {}  override {}", src[1], src[2], src[3], src[4], src[5]);
    println!("trip aliases {}  station aliases {}  continuations {}", tt.trip_aliases.len(), tt.station_aliases.len(), tt.continuations.len());
    let floors = (0..tt.stops.len() as u32).filter_map(|s| tt.stop_level(s)).collect::<Vec<_>>();
    println!(
        "lines with a colour {} of {}  stops with a floor from the feed {} ({} not the street)  sector signs {}",
        tt.line_colors.iter().filter(|c| c[0] != 0).count(),
        tt.lines.len(),
        floors.len(),
        floors.iter().filter(|l| **l != 0.0).count(),
        tt.sector_points.len()
    );
    fast_hops(tt);
}

/// Hops no vehicle makes: more than 20 km at more than 400 km/h, by the first trip of each pattern. Each is a stop
/// in the wrong place (or a stop time at something that is not the stop the feed means), and the planner would
/// ride it.
fn fast_hops(tt: &Timetable) {
    let mut per_feed = vec![0usize; tt.feeds.len().max(1)];
    // (and what is not a train: more than 5 km at more than 200 km/h)
    let mut slow = vec![0usize; tt.feeds.len().max(1)];
    let mut slow_found: Vec<(f32, i32, TripIdx, usize)> = Vec::new();
    let mut found: Vec<(f32, i32, TripIdx, usize)> = Vec::new();
    for p in tt.patterns.iter().filter(|p| p.n_trips > 0) {
        let t = p.trips_off;
        let (stops, times) = (tt.pattern_stops(tt.trips[t as usize].pattern), tt.trip_times(t));
        for i in 0..stops.len().saturating_sub(1) {
            let (a, b) = (&tt.stops[stops[i] as usize], &tt.stops[stops[i + 1] as usize]);
            let (d, dt) = (a.pos.dist_m(&b.pos), times.arr(i + 1) - times.dep(i));
            if d > 20_000.0 && d > dt.max(0) as f32 * (400.0 / 3.6) {
                per_feed[tt.trip_feed(t) as usize] += 1;
                found.push((d, dt, t, i));
            } else if tt.trip_line(t).mode != Mode::Rail && d > 5_000.0 && d > dt.max(0) as f32 * (200.0 / 3.6) {
                slow[tt.trip_feed(t) as usize] += 1;
                slow_found.push((d, dt, t, i));
            }
        }
    }
    let per_feed: Vec<String> = per_feed.iter().enumerate().map(|(f, n)| format!("{} {n}", tt.feed(f as FeedIdx).map_or("?", |f| f.id.as_str()))).collect();
    println!("hops of more than 20 km at more than 400 km/h (first trip of each pattern): {}", per_feed.join("  "));
    println!("  not trains, more than 5 km at more than 200 km/h: {slow:?}");
    slow_found.sort_by(|a, b| b.0.total_cmp(&a.0));
    for &(d, dt, t, i) in slow_found.iter().step_by((slow_found.len() / 5).max(1)) {
        let stops = tt.pattern_stops(tt.trips[t as usize].pattern);
        let name = |s: u32| format!("{} [{}]", tt.station_name(tt.stops[s as usize].station), tt.stop_gtfs_id(s));
        println!("    {:.1} km in {dt} s: {} -> {}  ({} {}, trip {})", d / 1000.0, name(stops[i]), name(stops[i + 1]), tt.line_category(tt.trip_line_idx(t)), tt.line_name(tt.trip_line_idx(t)), tt.trip_gtfs_id(t));
    }
    found.sort_by(|a, b| b.0.total_cmp(&a.0));
    let far = found.iter().filter(|x| x.0 > 2_500_000.0).count();
    println!("  {far} of them longer than 2500 km; the longest, and the longest of the others:");
    for &(d, dt, t, i) in found.iter().take(4).chain(found.iter().skip(far).step_by(((found.len() - far) / 40).max(1))) {
        let stops = tt.pattern_stops(tt.trips[t as usize].pattern);
        let name = |s: u32| format!("{} [{}]", tt.station_name(tt.stops[s as usize].station), tt.stop_gtfs_id(s));
        println!("  {:.0} km in {dt} s: {} -> {}  ({} {}, trip {})", d / 1000.0, name(stops[i]), name(stops[i + 1]), tt.line_category(tt.trip_line_idx(t)), tt.line_name(tt.trip_line_idx(t)), tt.trip_gtfs_id(t));
    }
}

fn digits(s: &str) -> u64 {
    s.bytes().filter(u8::is_ascii_digit).fold(0u64, |n, c| n.saturating_mul(10).saturating_add((c - b'0') as u64))
}

/// Every trip with train number `n` on `date` (and the day before, for runs past midnight): for checking by hand
/// that a train two feeds have is in the timetable once, whole.
fn train(tt: &Timetable, n: u64, date: Date) {
    println!("\n== train {n} on {} ==", time::fmt_date(date));
    let (mut found, mut other, mut alone) = (0, 0, 0);
    // of the trips that do not run on the day: per feed, the nearest day one does
    let mut nearest: Vec<Option<Date>> = vec![None; tt.feeds.len().max(1)];
    for t in 0..tt.trips.len() as u32 {
        let trip = &tt.trips[t as usize];
        let line = tt.trip_line(t);
        if line.mode != Mode::Rail || digits(tt.str(trip.short_name)) != n || tt.str(trip.short_name).is_empty() {
            continue;
        }
        if !tt.trip_active(t, date) {
            other += 1;
            let near = (1..=60).flat_map(|d| [date - d, date + d]).find(|&d| tt.trip_active(t, d));
            let slot = &mut nearest[tt.trip_feed(t) as usize];
            if let Some(d) = near.filter(|d| slot.map_or(true, |s| (d - date).abs() < (s - date).abs())) {
                *slot = Some(d);
            }
            continue;
        }
        found += 1;
        // (the Swiss feed has the number on many small railways: only what touches another feed is shown)
        let tied = |a: TripIdx, b: TripIdx| tt.trip_feed(a) != tt.trip_feed(b);
        if tt.feeds.len() > 1 && tt.trip_feed(t) == 0 && tt.aliases_of_trip(t).is_empty() && !tt.continuations.iter().any(|c| (c.from == t && tied(t, c.to)) || (c.to == t && tied(t, c.from))) {
            alone += 1;
            continue;
        }
        let feed = tt.feed(tt.trip_feed(t)).map_or("?", |f| f.id.as_str());
        let l = tt.trip_line_idx(t);
        println!("-- [{feed}] {} \"{}\" {} {} -> {}", tt.trip_gtfs_id(t), tt.str(trip.short_name), tt.line_category(l), tt.line_name(l), tt.str(trip.headsign));
        let times = tt.trip_times(t);
        let stops = tt.pattern_stops(trip.pattern);
        for (i, &s) in stops.iter().enumerate() {
            let stop = &tt.stops[s as usize];
            // (the platform another feed's copy of the train names, where this one names none)
            let theirs = tt.call_stop_on(t, i, date).map(|c| format!("  pl. {} says {}", tt.stop_label(c.stop), tt.feed(c.feed).map_or("?", |f| f.id.as_str()))).unwrap_or_default();
            println!(
                "   {:>2} {} {}  {:<34} pl. {:<5} {:<8} {}  [{}]{theirs}",
                i,
                hms(times.arr(i)),
                hms(times.dep(i)),
                tt.station_name(stop.station),
                tt.stop_label(s),
                format!("{:?}", stop.precision).to_lowercase(),
                tt.feed(tt.stop_feed(s)).map_or("?", |f| f.id.as_str()),
                tt.stop_gtfs_id(s)
            );
        }
        for a in tt.aliases_of_trip(t) {
            let on = a.service == NONE || tt.service_active(a.service, date);
            println!(
                "   alias [{}] {} calls {}..{}{}",
                tt.feed(a.feed).map_or("?", |f| f.id.as_str()),
                tt.str(a.id),
                a.from,
                if a.to == TripAlias::WHOLE { "end".to_string() } else { a.to.to_string() },
                if on { "" } else { " (not on this day)" }
            );
        }
        for c in tt.continuations_from(t) {
            if c.service == NONE || tt.service_active(c.service, date) {
                println!("   continues as [{}] {}", tt.feed(tt.trip_feed(c.to)).map_or("?", |f| f.id.as_str()), tt.trip_gtfs_id(c.to));
            }
        }
        for c in tt.continuations.iter().filter(|c| c.to == t) {
            if c.service == NONE || tt.service_active(c.service, date) {
                println!("   continued from [{}] {}", tt.feed(tt.trip_feed(c.from)).map_or("?", |f| f.id.as_str()), tt.trip_gtfs_id(c.from));
            }
        }
    }
    println!("   {found} trips on the day ({alone} of the first feed alone, not shown), {other} more with the number on other days");
    for (f, d) in nearest.iter().enumerate() {
        if let Some(d) = d {
            println!("   nearest other day in feed {}: {}", tt.feed(f as FeedIdx).map_or("?", |f| f.id.as_str()), time::fmt_date(*d));
        }
    }
}

fn summary(tt: &Timetable, rep: Option<&ImportReport>, date: Date) {
    println!("\n== timetable ==");
    println!("feed version {}  valid {} .. {} ({} days)", tt.feed_version, time::fmt_date(tt.start_date), time::fmt_date(tt.end_date()), tt.n_days);
    println!(
        "agencies {}  lines {}  stations {}  stops {}  patterns {}  trips {}  times {}  strings {}",
        tt.agencies.len(),
        tt.lines.len(),
        tt.stations.len(),
        tt.stops.len(),
        tt.patterns.len(),
        tt.trips.len(),
        tt.times.len(),
        tt.strings.len()
    );
    println!(
        "services {}  continuations {}  official transfers {}  pattern stops {}",
        tt.service_bits.len() / tt.service_words.max(1) as usize,
        tt.continuations.len(),
        tt.official_transfers.len(),
        tt.pattern_stops.len()
    );
    if !tt.station_names.is_empty() || !tt.station_towns.is_empty() {
        let written = tt.station_names.iter().filter(|n| n.kind == NAME_AS_WRITTEN).count();
        let mut named: Vec<StationIdx> = tt.station_names.iter().filter(|n| n.kind == NAME_OTHER_FEED).map(|n| n.station).collect();
        named.dedup();
        println!(
            "station names: {} stations with a town, {} shown with the town in front; {} names of other feeds at {} stations",
            tt.station_towns.iter().filter(|t| !t.is_empty()).count(),
            written,
            tt.station_names.len() - written,
            named.len()
        );
    }
    let max_trips = tt.patterns.iter().map(|p| p.n_trips).max().unwrap_or(0);
    let single = tt.patterns.iter().filter(|p| p.n_trips == 1).count();
    println!(
        "trips per pattern: mean {:.1}, max {}, patterns with one trip {}",
        tt.trips.len() as f64 / tt.patterns.len().max(1) as f64,
        max_trips,
        single
    );
    let mut prec = [0usize; 3];
    let (mut labelled, mut sectors, mut compass, mut access) = (0, 0, 0, 0);
    for (i, s) in tt.stops.iter().enumerate() {
        prec[s.precision as usize] += 1;
        labelled += !tt.stop_label(i as u32).is_empty() as usize;
        sectors += !tt.stop_sectors(i as u32).is_empty() as usize;
        compass += (s.compass >= 0) as usize;
        access += (s.access != QuayAccess::Unknown) as usize;
    }
    println!(
        "stops: edge {} / edge-at-station {} / station {};  labelled {}  with sectors {}  compass {}  access known {}",
        prec[0], prec[1], prec[2], labelled, sectors, compass, access
    );
    let mut by_mode: BTreeMap<&str, (usize, usize)> = BTreeMap::new();
    for p in &tt.patterns {
        let e = by_mode.entry(tt.lines[p.line as usize].mode.as_str()).or_default();
        e.0 += 1;
        e.1 += p.n_trips as usize;
    }
    println!("patterns / trips by mode: {}", by_mode.iter().map(|(m, (p, t))| format!("{m} {p}/{t}")).collect::<Vec<_>>().join("  "));
    let freq = tt.trips.iter().filter(|t| t.flags & TRIP_FREQUENCY != 0).count();
    println!("frequency trips {}", freq);

    let day = tt.day_index(date);
    println!("{}: {} trips active after frequency expansion", time::fmt_date(date), day.trips.len());
    if let Some(rep) = rep {
        println!("{}: {} trips.txt rows active before frequency expansion", time::fmt_date(date), rep.trip_rows_active(tt, date));
    }
}

/// The stations whose name, or one of whose other names, has `query` in it (`--names`; "~17" for a sample of
/// every 17th station that has a town or another name; "=at:" for the stations whose id begins so and whose name
/// has the town put in front): id, name, town, other names.
fn print_names(tt: &Timetable, query: &str) {
    let q = kante_core::text::normalize(query);
    let every: Option<usize> = query.strip_prefix('~').and_then(|n| n.parse().ok());
    println!("\n== station names: {query} ==");
    let (mut shown, mut seen) = (0, 0);
    for st in 0..tt.stations.len() as StationIdx {
        let other = tt.station_alt_names(st);
        let hit = match (every, query.strip_prefix('=')) {
            (_, Some(p)) => tt.station_gtfs_id(st).starts_with(p) && other.iter().any(|n| n.kind == NAME_AS_WRITTEN),
            (Some(_), _) => !other.is_empty() || !tt.station_town(st).is_empty(),
            (None, None) => kante_core::text::normalize(tt.station_name(st)).contains(&q) || other.iter().any(|n| kante_core::text::normalize(tt.str(n.name)).contains(&q)),
        };
        if !hit {
            continue;
        }
        seen += 1;
        if every.is_some_and(|n| seen % n.max(1) != 0) || shown >= 400 {
            continue;
        }
        shown += 1;
        let other: Vec<String> = other.iter().map(|n| format!("{}{}[{}]", if n.kind == NAME_AS_WRITTEN { "written " } else { "" }, tt.str(n.name), tt.feed(n.feed).map_or("?", |f| f.id.as_str()))).collect();
        println!("  {:<28} {:<44} town {:<24} weight {:>6}  {}", tt.station_gtfs_id(st), tt.station_name(st), tt.station_town(st), tt.stations[st as usize].weight, other.join(" | "));
    }
    println!("  ({seen} stations, {shown} shown)");
}

fn station_by_didok(tt: &Timetable, didok: u32) -> Option<(StationIdx, &Station)> {
    tt.stations.iter().enumerate().find(|(_, s)| s.didok == didok).map(|(i, s)| (i as u32, s))
}

fn print_station(tt: &Timetable, didok: u32) {
    let Some((idx, st)) = station_by_didok(tt, didok) else {
        println!("station with didok {didok}: NOT FOUND");
        return;
    };
    let st_stops = tt.station_stops(idx);
    println!(
        "\n== {} (didok {}, station {}, {}) at {:.6}, {:.6}; weight {}; {} stops ==",
        tt.station_name(idx),
        st.didok,
        idx,
        tt.station_gtfs_id(idx),
        st.pos.lat_deg(),
        st.pos.lon_deg(),
        st.weight,
        st_stops.len()
    );
    let mut stops: Vec<StopIdx> = st_stops.to_vec();
    stops.sort_by(|&a, &b| {
        let (la, lb) = (tt.stop_label(a), tt.stop_label(b));
        let num = |l: &str| l.parse::<u32>().unwrap_or(u32::MAX);
        (la.is_empty(), num(la), la, tt.stop_sectors(a), tt.stop_sloid(a)).cmp(&(lb.is_empty(), num(lb), lb, tt.stop_sectors(b), tt.stop_sloid(b)))
    });
    println!("  {:<6} {:<7} {:<11} {:<10} {:<16} {:>7} {:>4} {:>7} {:>8}  sloid", "label", "sectors", "lat", "lon", "precision", "compass", "acc", "dist m", "patterns");
    for i in stops {
        let s = &tt.stops[i as usize];
        let (label, sectors, sloid, gtfs_id) = (tt.stop_label(i), tt.stop_sectors(i), tt.stop_sloid(i), tt.stop_gtfs_id(i));
        println!(
            "  {:<6} {:<7} {:<11.6} {:<10.6} {:<16} {:>7} {:>4} {:>7.1} {:>8}  {}",
            if label.is_empty() { "-" } else { label },
            if sectors.is_empty() { "-" } else { sectors },
            s.pos.lat_deg(),
            s.pos.lon_deg(),
            format!("{:?}", s.precision),
            s.compass,
            s.access as u8,
            s.pos.dist_m(&st.pos),
            tt.stop_patterns(i).len(),
            if gtfs_id == sloid { sloid.to_string() } else { format!("{sloid}  [gtfs {gtfs_id}]") }
        );
    }
}

fn bern(tt: &Timetable) {
    print_station(tt, 8576646);
    if let Some((idx, _)) = station_by_didok(tt, 8576646) {
        // Expected coordinates from the research report (atlas registry).
        let expect = [
            ("A", 46.947568, 7.440602),
            ("B", 46.947666, 7.440629),
            ("C", 46.947580, 7.440072),
            ("D", 46.947666, 7.440180),
            ("E", 46.948206, 7.440009),
            ("F", 46.947856, 7.439892),
            ("G", 46.948604, 7.440440),
            ("H", 46.949089, 7.440296),
            ("I", 46.947359, 7.440997),
            ("J", 46.946795, 7.440970),
            ("K1", 46.946875, 7.440772),
            ("K2", 46.946648, 7.440871),
            ("L", 46.947298, 7.440548),
            ("M", 46.947377, 7.439683),
            ("N", 46.947047, 7.438967),
            ("Q", 46.947593, 7.439368),
            ("Z", 46.949046, 7.440701),
        ];
        let mut ok = 0;
        for (label, lat, lon) in expect {
            let want = LatLon::from_deg(lat, lon);
            let found: Vec<&Stop> = tt.station_stops(idx).iter().copied().filter(|&s| tt.stop_label(s) == label).map(|s| &tt.stops[s as usize]).collect();
            match found.as_slice() {
                [s] if s.pos.dist_m(&want) < 0.5 && s.precision == Precision::Edge => ok += 1,
                [s] => println!("  MISMATCH bay {label}: got {:.6}, {:.6} ({:?}), {:.1} m off", s.pos.lat_deg(), s.pos.lon_deg(), s.precision, s.pos.dist_m(&want)),
                other => println!("  MISMATCH bay {label}: {} stops carry this label", other.len()),
            }
        }
        println!("  check: {ok} of {} lettered bays at the expected coordinate (< 0.5 m)", expect.len());
    }
    print_station(tt, 8507000);
    if let Some((idx, _)) = station_by_didok(tt, 8507000) {
        let labels: std::collections::BTreeSet<&str> = tt.station_stops(idx).iter().map(|&s| tt.stop_label(s)).collect();
        let want = ["21", "22", "23", "24", "49", "50"];
        println!("  check: tracks {:?} present: {}", want, want.iter().all(|w| labels.contains(w)));
        for &si in tt.station_stops(idx) {
            if tt.stop_gtfs_id(si).ends_with("_pf:5A-C") {
                let s = &tt.stops[si as usize];
                println!(
                    "  check: {} -> label {:?} sectors {:?} at {:.6}, {:.6} ({:?})",
                    tt.stop_gtfs_id(si),
                    tt.stop_label(si),
                    tt.stop_sectors(si),
                    s.pos.lat_deg(),
                    s.pos.lon_deg(),
                    s.precision
                );
            }
        }
    }
}

/// Departures on `date` from all stops of a station: (dep, trip).
fn departures(tt: &Timetable, station: StationIdx, date: Date) -> Vec<(i32, TripIdx)> {
    let day = tt.day_index(date);
    let mut out = Vec::new();
    for &s in tt.station_stops(station) {
        for sp in tt.stop_patterns(s) {
            let (p, pos) = (sp.pattern, sp.pos);
            let pat = &tt.patterns[p as usize];
            if pos + 1 == pat.n_stops || tt.pattern_flags(p)[pos as usize] & FLAG_NO_PICKUP != 0 {
                continue;
            }
            for &t in day.pattern_trips(p) {
                out.push((tt.dep(t, pos as usize), t));
            }
        }
    }
    out.sort_unstable();
    out
}

fn gornergrat(tt: &Timetable, date: Date) {
    println!("\n== Zermatt GGB, departures on {} ==", time::fmt_date(date));
    let Some(st) = (0..tt.stations.len() as u32).find(|&i| tt.station_name(i) == "Zermatt GGB") else {
        println!("  station NOT FOUND");
        return;
    };
    let deps = departures(tt, st, date);
    for &(dep, t) in &deps {
        let trip = &tt.trips[t as usize];
        let li = tt.trip_line_idx(t);
        let line = &tt.lines[li as usize];
        println!("  {}  {} {} ({:?})  train {}  -> {}", hms(dep), tt.line_category(li), tt.line_name(li), line.mode, tt.str(trip.short_name), tt.str(trip.headsign));
    }
    let times: Vec<String> = deps.iter().map(|d| hms(d.0)[..5].to_string()).collect();
    let ok = times.len() == 12 && times[..3] == ["07:00", "08:24", "09:12"] && times[11] == "16:24";
    println!("  check: {} departures, expected 12 with 07:00, 08:24, 09:12 … 16:24: {}", times.len(), if ok { "OK" } else { "MISMATCH" });
}

fn frequency_example(tt: &Timetable, date: Date) {
    println!("\n== frequency-based services ==");
    // Group materialised trips by pattern and template id.
    let mut groups: BTreeMap<(u32, &str), Vec<TripIdx>> = BTreeMap::new();
    for (i, t) in tt.trips.iter().enumerate() {
        if t.flags & TRIP_FREQUENCY != 0 {
            let id = tt.str(t.gtfs_id);
            groups.entry((t.pattern, id.split('@').next().unwrap_or(id))).or_default().push(i as u32);
        }
    }
    let mut headways: BTreeMap<u16, usize> = BTreeMap::new();
    for t in tt.trips.iter().filter(|t| t.flags & TRIP_FREQUENCY != 0) {
        *headways.entry(t.headway_s).or_default() += 1;
    }
    println!("  {} templates; materialised trips by real headway: {:?}", groups.len(), headways);
    let mut shown = 0;
    for want in [Mode::Cableway, Mode::Funicular] {
        for ((p, id), trips) in &groups {
            let li = tt.patterns[*p as usize].line;
            let line = &tt.lines[li as usize];
            if line.mode != want || !tt.trip_active(trips[0], date) || tt.trips[trips[0] as usize].headway_s != 60 {
                continue;
            }
            let stops = tt.pattern_stops(*p);
            let name = |s: StopIdx| tt.station_name(tt.stops[s as usize].station);
            let (first, last) = (trips[0], trips[trips.len() - 1]);
            let gaps: Vec<i32> = trips.windows(2).map(|w| tt.dep(w[1], 0) - tt.dep(w[0], 0)).collect();
            println!(
                "  {} {} {:?} ({}): {} -> {}, ride {} s; template {}",
                tt.line_category(li),
                tt.line_name(li),
                line.mode,
                tt.agency_name(line.agency),
                name(stops[0]),
                name(stops[stops.len() - 1]),
                tt.arr(first, stops.len() - 1) - tt.dep(first, 0),
                id
            );
            println!(
                "    window {} .. {}, real headway {} s, {} trips materialised, gaps {:?}..{:?} s, last gap {:?} s, runs on {}: yes",
                hms(tt.dep(first, 0)),
                hms(tt.dep(last, 0)),
                tt.trips[first as usize].headway_s,
                trips.len(),
                gaps.iter().min(),
                gaps.iter().max(),
                gaps.last(),
                time::fmt_date(date)
            );
            println!("    first ids: {}, {}", tt.trip_gtfs_id(first), tt.trip_gtfs_id(trips[1.min(trips.len() - 1)]));
            shown += 1;
            break;
        }
    }
    if shown == 0 {
        println!("  no 60 s cableway/funicular template runs on {}", time::fmt_date(date));
    }
}

fn ranking(tt: &Timetable) {
    println!("\n== station weights ==");
    let mut top: Vec<StationIdx> = (0..tt.stations.len() as StationIdx).collect();
    top.sort_by_key(|&i| std::cmp::Reverse(tt.stations[i as usize].weight));
    println!("  top: {}", top.iter().take(12).map(|&i| format!("{} {}", tt.station_name(i), tt.stations[i as usize].weight)).collect::<Vec<_>>().join(" | "));
    for prefix in ["Bern", "Zürich", "Basel", "Genève", "Luzern"] {
        let mut v: Vec<StationIdx> = (0..tt.stations.len() as StationIdx).filter(|&i| tt.station_name(i).starts_with(prefix)).collect();
        v.sort_by_key(|&i| std::cmp::Reverse(tt.stations[i as usize].weight));
        println!("  {prefix}*: {}", v.iter().take(6).map(|&i| format!("{} {}", tt.station_name(i), tt.stations[i as usize].weight)).collect::<Vec<_>>().join(" | "));
    }
    let zero = tt.stations.iter().filter(|s| s.weight == 0).count();
    println!("  stations with weight 0 (no boardable departure): {zero}");
}

/// `T` lines: trip id, route id, headsign, short name, sjyid, frequency flag,
/// headway, running dates. `S` lines: trip id, position, stop id, arrival,
/// departure, flags.
fn dump_sample(tt: &Timetable, n: usize, path: &Path) -> Result<()> {
    use std::io::Write;
    let mut w = std::io::BufWriter::new(std::fs::File::create(path)?);
    let step = (tt.trips.len() / n.max(1)).max(1);
    for t in (0..tt.trips.len()).step_by(step) {
        let (t, trip) = (t as u32, &tt.trips[t]);
        let dates: Vec<String> =
            (0..tt.n_days as Date).map(|d| tt.start_date + d).filter(|&d| tt.trip_active(t, d)).map(|d| time::fmt_date(d).replace('-', "")).collect();
        writeln!(
            w,
            "T\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}",
            tt.trip_gtfs_id(t),
            tt.line_gtfs_id(tt.trip_line_idx(t)),
            tt.str(trip.headsign),
            tt.str(trip.short_name),
            tt.str(trip.sjyid),
            trip.flags & TRIP_FREQUENCY,
            trip.headway_s,
            dates.join(",")
        )?;
        let (stops, flags) = (tt.pattern_stops(trip.pattern), tt.pattern_flags(trip.pattern));
        for i in 0..stops.len() {
            writeln!(w, "S\t{}\t{}\t{}\t{}\t{}\t{}", tt.trip_gtfs_id(t), i, tt.stop_gtfs_id(stops[i]), tt.arr(t, i), tt.dep(t, i), flags[i])?;
        }
    }
    Ok(())
}
