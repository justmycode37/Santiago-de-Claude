//! Dev tool: import GTFS, verify invariants, print checks and write `timetable.bin`.

use anyhow::{anyhow, bail, Context, Result};
use kante_core::{
    time::{self, Date},
    *,
};
use kante_gtfs::{import_with_report, verify, ImportOptions, ImportReport};
use std::{
    collections::{BTreeMap, BTreeSet},
    path::{Path, PathBuf},
    time::Instant,
};

fn project_root() -> PathBuf {
    let mut dir = std::env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
    while !dir.join("data/raw").is_dir() {
        if !dir.pop() {
            return PathBuf::from(".");
        }
    }
    dir
}
fn peak_rss_mb() -> u64 {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| s.lines().find(|l| l.starts_with("VmHWM:"))?.split_whitespace().nth(1)?.parse::<u64>().ok())
        .map_or(0, |kb| kb / 1024)
}
fn hms(s: i32) -> String {
    format!("{:02}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60)
}

fn main() -> Result<()> {
    let root = project_root();
    let (mut gtfs, mut atlas, mut out) = (
        root.join("data/raw/gtfs/gtfs.zip"),
        Some(root.join("data/raw/atlas")),
        Some(root.join("data/built/timetable.bin")),
    );
    let (mut min_headway, mut date) = (300u32, time::parse_date("2026-11-20").unwrap());
    let (mut check, mut dump, mut extra_stations): (Option<PathBuf>, Option<(usize, PathBuf)>, Vec<String>) =
        (None, None, Vec::new());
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
            "--date" => {
                date = time::parse_date(&val("--date")?).ok_or_else(|| anyhow!("--date: expected YYYY-MM-DD"))?
            }
            "--check" => check = Some(val("--check")?.into()),
            "--station" => extra_stations.push(val("--station")?),
            "--dump-sample" => {
                dump =
                    Some((val("--dump-sample")?.parse().context("--dump-sample N FILE")?, val("--dump-sample")?.into()))
            }
            "-h" | "--help" => {
                println!(
                    "gtfs-import [--gtfs ZIP] [--atlas DIR | --no-atlas] [--out FILE | --no-save] \
                     [--min-headway SECS] [--date YYYY-MM-DD] [--check FILE] [--dump-sample N FILE] [--station DIDOK|NAME]..."
                );
                return Ok(());
            }
            other => bail!("unknown argument {other}"),
        }
    }
    let (tt, report) = match &check {
        Some(path) => {
            let (t, tt) = (Instant::now(), io::load::<Timetable>(path, TIMETABLE_SCHEMA)?);
            println!("loaded {} in {:.2} s", path.display(), t.elapsed().as_secs_f64());
            (tt, None)
        }
        None => {
            println!(
                "importing {}\n  atlas: {}",
                gtfs.display(),
                atlas.as_ref().map_or("(none)".into(), |p| p.display().to_string())
            );
            let (tt, rep) =
                import_with_report(&ImportOptions { gtfs_zip: gtfs, atlas_dir: atlas, min_headway_s: min_headway })?;
            println!("{rep}\npeak RSS after import: {} MB", peak_rss_mb());
            (tt, Some(rep))
        }
    };
    let (t, verified) = (Instant::now(), verify(&tt));
    match &verified {
        Ok(()) => println!("\nverify: OK ({:.2} s)", t.elapsed().as_secs_f64()),
        Err(e) => println!("\nverify: FAILED: {e:#}"),
    }
    summary(&tt, report.as_ref(), date);
    bern(&tt);
    gornergrat(&tt, date);
    frequency_example(&tt, date);
    ranking(&tt);
    for q in &extra_stations {
        match q
            .parse::<u32>()
            .ok()
            .or_else(|| tt.stations.iter().find(|s| &s.name == q).map(|s| s.didok))
            .filter(|&d| d != 0)
        {
            Some(d) => print_station(&tt, d),
            None => println!("\nstation {q}: NOT FOUND (or it has no DiDok number)"),
        }
    }
    verified?;
    if let Some((n, path)) = &dump {
        dump_sample(&tt, *n, path)?;
        println!("\nwrote sample of {n} trips to {}", path.display());
    }
    if let (Some(path), None) = (&out, &check) {
        let t = Instant::now();
        io::save(path, TIMETABLE_SCHEMA, &tt)?;
        println!(
            "\nwrote {} ({:.1} MB) in {:.2} s",
            path.display(),
            std::fs::metadata(path)?.len() as f64 / (1 << 20) as f64,
            t.elapsed().as_secs_f64()
        );
    }
    println!("peak RSS overall: {} MB", peak_rss_mb());
    Ok(())
}
fn summary(tt: &Timetable, rep: Option<&ImportReport>, date: Date) {
    let (mut prec, mut c, mut by_mode) = ([0usize; 3], [0usize; 4], BTreeMap::<&str, (usize, usize)>::new());
    for s in &tt.stops {
        prec[s.precision as usize] += 1;
        for (dst, b) in c.iter_mut().zip([
            !s.label.is_empty(),
            !s.sectors.is_empty(),
            s.compass >= 0,
            s.access != QuayAccess::Unknown,
        ]) {
            *dst += usize::from(b);
        }
    }
    for p in &tt.patterns {
        let e = by_mode.entry(tt.lines[p.line as usize].mode.as_str()).or_default();
        (e.0, e.1) = (e.0 + 1, e.1 + p.n_trips as usize);
    }
    println!(
        "\n== timetable ==\nfeed version {}  valid {} .. {} ({} days)\n\
         agencies {}  lines {}  stations {}  stops {}  patterns {}  trips {}  times {}  strings {}\n\
         services {}  continuations {}  official transfers {}  pattern stops {}\n\
         trips per pattern: mean {:.1}, max {}, patterns with one trip {}\n\
         stops: edge {} / edge-at-station {} / station {};  labelled {}  with sectors {}  compass {}  access known {}\n\
         patterns / trips by mode: {}\nfrequency trips {}\n{}: {} trips active after frequency expansion",
        tt.feed_version,
        time::fmt_date(tt.start_date),
        time::fmt_date(tt.end_date()),
        tt.n_days,
        tt.agencies.len(),
        tt.lines.len(),
        tt.stations.len(),
        tt.stops.len(),
        tt.patterns.len(),
        tt.trips.len(),
        tt.times.len(),
        tt.strings.len(),
        tt.service_bits.len() / tt.service_words.max(1) as usize,
        tt.continuations.len(),
        tt.official_transfers.len(),
        tt.pattern_stops.len(),
        tt.trips.len() as f64 / tt.patterns.len().max(1) as f64,
        tt.patterns.iter().map(|p| p.n_trips).max().unwrap_or(0),
        tt.patterns.iter().filter(|p| p.n_trips == 1).count(),
        prec[0],
        prec[1],
        prec[2],
        c[0],
        c[1],
        c[2],
        c[3],
        by_mode.iter().map(|(m, (p, t))| format!("{m} {p}/{t}")).collect::<Vec<_>>().join("  "),
        tt.trips.iter().filter(|t| t.flags & TRIP_FREQUENCY != 0).count(),
        time::fmt_date(date),
        tt.day_index(date).trips.len()
    );
    if let Some(rep) = rep {
        println!(
            "{}: {} trips.txt rows active before frequency expansion",
            time::fmt_date(date),
            rep.trip_rows_active(tt, date)
        );
    }
}
fn station_by_didok(tt: &Timetable, didok: u32) -> Option<(StationIdx, &Station)> {
    tt.stations.iter().enumerate().find(|(_, s)| s.didok == didok).map(|(i, s)| (i as u32, s))
}
fn print_station(tt: &Timetable, didok: u32) {
    let Some((idx, st)) = station_by_didok(tt, didok) else {
        return println!("station with didok {didok}: NOT FOUND");
    };
    println!(
        "\n== {} (didok {}, station {}, {}) at {:.6}, {:.6}; weight {}; {} stops ==\n  \
         {:<6} {:<7} {:<11} {:<10} {:<16} {:>7} {:>4} {:>7} {:>8}  sloid",
        st.name,
        st.didok,
        idx,
        st.gtfs_id,
        st.pos.lat_deg(),
        st.pos.lon_deg(),
        st.weight,
        st.stops.len(),
        "label",
        "sectors",
        "lat",
        "lon",
        "precision",
        "compass",
        "acc",
        "dist m",
        "patterns"
    );
    let mut stops: Vec<(StopIdx, &Stop)> = st.stops.iter().map(|&i| (i, &tt.stops[i as usize])).collect();
    stops.sort_by_key(|(_, s)| {
        (
            s.label.is_empty(),
            s.label.parse::<u32>().unwrap_or(u32::MAX),
            s.label.as_str(),
            s.sectors.as_str(),
            s.sloid.as_str(),
        )
    });
    for (i, s) in stops {
        let id = if s.gtfs_id == s.sloid { s.sloid.clone() } else { format!("{}  [gtfs {}]", s.sloid, s.gtfs_id) };
        println!(
            "  {:<6} {:<7} {:<11.6} {:<10.6} {:<16} {:>7} {:>4} {:>7.1} {:>8}  {id}",
            if s.label.is_empty() { "-" } else { &s.label },
            if s.sectors.is_empty() { "-" } else { &s.sectors },
            s.pos.lat_deg(),
            s.pos.lon_deg(),
            format!("{:?}", s.precision),
            s.compass,
            s.access as u8,
            s.pos.dist_m(&st.pos),
            tt.stop_patterns(i).len()
        );
    }
}
fn bern(tt: &Timetable) {
    print_station(tt, 8576646);
    if let Some((_, st)) = station_by_didok(tt, 8576646) {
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
            let (want, found) = (
                LatLon::from_deg(lat, lon),
                st.stops.iter().map(|&s| &tt.stops[s as usize]).filter(|s| s.label == label).collect::<Vec<_>>(),
            );
            match found.as_slice() {
                [s] if s.pos.dist_m(&want) < 0.5 && s.precision == Precision::Edge => ok += 1,
                [s] => println!(
                    "  MISMATCH bay {label}: got {:.6}, {:.6} ({:?}), {:.1} m off",
                    s.pos.lat_deg(),
                    s.pos.lon_deg(),
                    s.precision,
                    s.pos.dist_m(&want)
                ),
                other => println!("  MISMATCH bay {label}: {} stops carry this label", other.len()),
            }
        }
        println!("  check: {ok} of {} lettered bays at the expected coordinate (< 0.5 m)", expect.len());
    }
    print_station(tt, 8507000);
    if let Some((_, st)) = station_by_didok(tt, 8507000) {
        let labels: BTreeSet<&str> = st.stops.iter().map(|&s| tt.stops[s as usize].label.as_str()).collect();
        let want = ["21", "22", "23", "24", "49", "50"];
        println!("  check: tracks {want:?} present: {}", want.iter().all(|w| labels.contains(w)));
        for s in st.stops.iter().map(|&s| &tt.stops[s as usize]).filter(|s| s.gtfs_id.ends_with("_pf:5A-C")) {
            println!(
                "  check: {} -> label {:?} sectors {:?} at {:.6}, {:.6} ({:?})",
                s.gtfs_id,
                s.label,
                s.sectors,
                s.pos.lat_deg(),
                s.pos.lon_deg(),
                s.precision
            );
        }
    }
}
fn gornergrat(tt: &Timetable, date: Date) {
    println!("\n== Zermatt GGB, departures on {} ==", time::fmt_date(date));
    let Some(st) = tt.stations.iter().position(|s| s.name == "Zermatt GGB") else {
        return println!("  station NOT FOUND");
    };
    let (day, mut deps) = (tt.day_index(date), Vec::new());
    for &(p, pos) in tt.stations[st].stops.iter().flat_map(|&s| tt.stop_patterns(s)) {
        if pos + 1 < tt.patterns[p as usize].n_stops && tt.pattern_flags(p)[pos as usize] & FLAG_NO_PICKUP == 0 {
            deps.extend(day.pattern_trips(p).iter().map(|&t| (tt.dep(t, pos as usize), t)));
        }
    }
    deps.sort_unstable();
    for &(dep, t) in &deps {
        let (tr, line) = (&tt.trips[t as usize], tt.trip_line(t));
        println!(
            "  {}  {} {} ({:?})  train {}  -> {}",
            hms(dep),
            line.category,
            line.name,
            line.mode,
            tt.str(tr.short_name),
            tt.str(tr.headsign)
        );
    }
    let times: Vec<String> = deps.iter().map(|d| hms(d.0)[..5].to_string()).collect();
    let ok = times.len() == 12 && times[..3] == ["07:00", "08:24", "09:12"] && times[11] == "16:24";
    println!(
        "  check: {} departures, expected 12 with 07:00, 08:24, 09:12 … 16:24: {}",
        times.len(),
        if ok { "OK" } else { "MISMATCH" }
    );
}
fn frequency_example(tt: &Timetable, date: Date) {
    let (mut groups, mut headways) = (BTreeMap::<(u32, &str), Vec<TripIdx>>::new(), BTreeMap::<u16, usize>::new());
    for (i, t) in tt.trips.iter().enumerate().filter(|(_, t)| t.flags & TRIP_FREQUENCY != 0) {
        let id = tt.str(t.gtfs_id);
        groups.entry((t.pattern, id.split('@').next().unwrap_or(id))).or_default().push(i as u32);
        *headways.entry(t.headway_s).or_default() += 1;
    }
    println!(
        "\n== frequency-based services ==\n  {} templates; materialised trips by real headway: {headways:?}",
        groups.len()
    );
    let mut shown = 0;
    for want in [Mode::Cableway, Mode::Funicular] {
        if let Some(((p, id), trips)) = groups.iter().find(|((p, _), tr)| {
            tt.lines[tt.patterns[*p as usize].line as usize].mode == want
                && tt.trip_active(tr[0], date)
                && tt.trips[tr[0] as usize].headway_s == 60
        }) {
            let (line, stops, first, last) = (
                &tt.lines[tt.patterns[*p as usize].line as usize],
                tt.pattern_stops(*p),
                trips[0],
                *trips.last().unwrap(),
            );
            let name = |s: StopIdx| tt.stations[tt.stops[s as usize].station as usize].name.as_str();
            let gaps: Vec<i32> = trips.windows(2).map(|w| tt.dep(w[1], 0) - tt.dep(w[0], 0)).collect();
            println!(
                "  {} {} {:?} ({}): {} -> {}, ride {} s; template {id}\n    \
                 window {} .. {}, real headway {} s, {} trips materialised, gaps {:?}..{:?} s, last gap {:?} s, runs on {}: yes\n    first ids: {}, {}",
                line.category, line.name, line.mode, tt.agencies[line.agency as usize].name, name(stops[0]), name(*stops.last().unwrap()),
                tt.arr(first, stops.len() - 1) - tt.dep(first, 0), hms(tt.dep(first, 0)), hms(tt.dep(last, 0)), tt.trips[first as usize].headway_s,
                trips.len(), gaps.iter().min(), gaps.iter().max(), gaps.last(), time::fmt_date(date), tt.trip_gtfs_id(first), tt.trip_gtfs_id(trips[1.min(trips.len() - 1)])
            );
            shown += 1;
        }
    }
    if shown == 0 {
        println!("  no 60 s cableway/funicular template runs on {}", time::fmt_date(date));
    }
}
fn ranking(tt: &Timetable) {
    let show = |label: &str, mut v: Vec<&Station>, n: usize| {
        v.sort_by_key(|s| std::cmp::Reverse(s.weight));
        println!(
            "  {label}: {}",
            v.iter().take(n).map(|s| format!("{} {}", s.name, s.weight)).collect::<Vec<_>>().join(" | ")
        );
    };
    println!("\n== station weights ==");
    show("top", tt.stations.iter().collect(), 12);
    for p in ["Bern", "Zürich", "Basel", "Genève", "Luzern"] {
        show(&format!("{p}*"), tt.stations.iter().filter(|s| s.name.starts_with(p)).collect(), 6);
    }
    println!(
        "  stations with weight 0 (no boardable departure): {}",
        tt.stations.iter().filter(|s| s.weight == 0).count()
    );
}
fn dump_sample(tt: &Timetable, n: usize, path: &Path) -> Result<()> {
    use std::io::Write;
    let mut w = std::io::BufWriter::new(std::fs::File::create(path)?);
    for t in (0..tt.trips.len()).step_by((tt.trips.len() / n.max(1)).max(1)) {
        let (t, tr) = (t as u32, &tt.trips[t]);
        let dates: Vec<String> = (0..tt.n_days as Date)
            .map(|d| tt.start_date + d)
            .filter(|&d| tt.trip_active(t, d))
            .map(|d| time::fmt_date(d).replace('-', ""))
            .collect();
        writeln!(
            w,
            "T\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}",
            tt.trip_gtfs_id(t),
            tt.trip_line(t).gtfs_route_id,
            tt.str(tr.headsign),
            tt.str(tr.short_name),
            tt.str(tr.sjyid),
            tr.flags & TRIP_FREQUENCY,
            tr.headway_s,
            dates.join(",")
        )?;
        for (i, (&s, &fl)) in tt.pattern_stops(tr.pattern).iter().zip(tt.pattern_flags(tr.pattern)).enumerate() {
            writeln!(
                w,
                "S\t{}\t{i}\t{}\t{}\t{}\t{fl}",
                tt.trip_gtfs_id(t),
                tt.stops[s as usize].gtfs_id,
                tt.arr(t, i),
                tt.dep(t, i)
            )?;
        }
    }
    Ok(())
}
