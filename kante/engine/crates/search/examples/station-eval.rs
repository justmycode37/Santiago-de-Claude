//! Sample the busiest stations of a joined timetable and replay a frozen set
//! of names. See kante/docs/SEARCH.md, "Measuring", and tools/search-eval/stations.py.
use anyhow::{bail, ensure, Context, Result};
use kante_core::{io, BBox, LatLon, Timetable, FLAG_NO_PICKUP, TIMETABLE_SCHEMA};
use kante_search::SearchIndex;
use std::{collections::BTreeMap, fs, path::Path, time::Instant};

#[global_allocator]
static ALLOC: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

fn owner(tt: &Timetable, i: u32) -> &str {
    tt.station_alt_names(i)
        .iter()
        .find(|n| n.kind == kante_core::NAME_AS_WRITTEN)
        .map_or_else(|| tt.station_name(i), |n| tt.str(n.name))
}

/// Replay a new feed with the information that the old station-only
/// builder received. Keep the actual ids, counts, coordinates and modes.
fn owners(tt: &Timetable) -> Timetable {
    let mut bare = Timetable::default();
    for (i, &st) in tt.stations.iter().enumerate() {
        let i = i as u32;
        let name = bare.push_meta_str(owner(tt, i));
        let gtfs_id = bare.push_meta_str(tt.station_gtfs_id(i));
        bare.stations.push(kante_core::Station {
            name,
            gtfs_id,
            ..st
        });
    }
    bare.station_country = tt.station_country.to_vec().into();
    bare
}

fn sample(tt: &Timetable) {
    let mut counts = vec![0u64; tt.stations.len()];
    for (i, p) in tt.patterns.iter().enumerate() {
        let stops = tt.pattern_stops(i as u32);
        for (&stop, &flags) in stops
            .iter()
            .zip(tt.pattern_flags(i as u32))
            .take(stops.len().saturating_sub(1))
        {
            if flags & FLAG_NO_PICKUP == 0 {
                counts[tt.stops[stop as usize].station as usize] += p.n_trips as u64;
            }
        }
    }
    for (cc, n) in [("de", 300), ("at", 100)] {
        let mut ids: Vec<_> = (0..tt.stations.len() as u32)
            .filter(|&i| tt.station_country(i) == cc)
            .collect();
        ids.sort_unstable_by_key(|&i| (std::cmp::Reverse(counts[i as usize]), i));
        for &i in ids.iter().take(n) {
            let pos = tt.stations[i as usize].pos;
            let clean = |s: &str| s.replace(['\t', '\n', '\r'], " ");
            print!(
                "{cc}\t{}\t{}\t{}\t{}\t{}\t{}",
                counts[i as usize],
                tt.station_key(i),
                tt.station_gtfs_id(i),
                pos.lat_deg(),
                pos.lon_deg(),
                clean(owner(tt, i))
            );
            print!(
                "\t{}\t{}",
                clean(tt.station_town(i)),
                clean(tt.station_name(i))
            );
            for n in tt.station_alt_names(i) {
                if n.kind == kante_core::NAME_OTHER_FEED {
                    print!("\t{}", clean(tt.str(n.name)));
                }
            }
            println!();
        }
    }
}

fn measure(ix: &SearchIndex, cases: &str) -> Result<()> {
    let mut groups = BTreeMap::<_, (usize, usize, Vec<u128>)>::new();
    for pass in 0..4 {
        for line in cases.lines() {
            let fields: Vec<_> = line.split('\t').collect();
            ensure!(fields.len() == 6, "bad case {line}");
            let (cc, mode, id, q) = (fields[0], fields[1], fields[2], fields[5]);
            let near = if fields[3].is_empty() {
                None
            } else {
                Some(LatLon::from_deg(fields[3].parse()?, fields[4].parse()?))
            };
            let t = Instant::now();
            let hits = ix.search(q, near, 10);
            let us = t.elapsed().as_nanos();
            let rank = hits
                .iter()
                .position(|h| h.id.strip_prefix("st:") == Some(id));
            if pass == 0 {
                if rank != Some(0) && std::env::var_os("KANTE_EVAL_MISSES").is_some() {
                    eprintln!(
                        "{cc}\t{mode}\t{id}\t{q}\t{rank:?}\t{:?}",
                        hits.iter()
                            .take(3)
                            .map(|h| (&h.name, &h.id))
                            .collect::<Vec<_>>()
                    );
                }
                continue;
            }
            for key in [(cc, mode), (cc, "all")] {
                let (one, three, times) = groups.entry(key).or_default();
                if pass == 1 {
                    *one += (rank == Some(0)) as usize;
                    *three += rank.is_some_and(|i| i < 3) as usize;
                }
                times.push(us);
            }
        }
    }
    for ((cc, mode), (one, three, mut times)) in groups {
        times.sort_unstable();
        let n = times.len();
        println!(
            "{cc} {mode}: {one}/{three}/{} p50/p95 {:.1}/{:.1} us",
            n / 3,
            times[n / 2] as f64 / 1000.,
            times[n * 95 / 100] as f64 / 1000.
        );
    }
    Ok(())
}

/// Alternate the order of two mapped indexes per request and pass to
/// balance scheduler and CPU-frequency changes. Time only the search.
fn compare(a: &SearchIndex, b: &SearchIndex, cases: &str) -> Result<()> {
    const RUNS: usize = 8;
    let mut groups = BTreeMap::<_, [Vec<u128>; 2]>::new();
    for pass in 0..=RUNS {
        for (i, line) in cases.lines().enumerate() {
            let f: Vec<_> = line.split('\t').collect();
            ensure!(f.len() == 9, "bad case {line}");
            let near = if f[2].is_empty() {
                None
            } else {
                Some(LatLon::from_deg(f[2].parse()?, f[3].parse()?))
            };
            let bounds = if f[4].is_empty() {
                None
            } else {
                Some(BBox::from_deg(
                    f[4].parse()?,
                    f[5].parse()?,
                    f[6].parse()?,
                    f[7].parse()?,
                ))
            };
            let limit = f[1].parse()?;
            for j in 0..2 {
                let side = (i + pass + j) % 2;
                let ix = [a, b][side];
                let t = Instant::now();
                let hits = ix.search_within(f[8], near, bounds, limit);
                let elapsed = t.elapsed().as_nanos();
                std::hint::black_box(hits);
                if pass > 0 {
                    groups.entry(f[0]).or_default()[side].push(elapsed);
                    if near.is_none() && bounds.is_none() {
                        groups.entry("no hint").or_default()[side].push(elapsed);
                    }
                }
            }
        }
    }
    for (group, mut both) in groups {
        for (side, times) in both.iter_mut().enumerate() {
            times.sort_unstable();
            let n = times.len();
            println!(
                "{group} {side}: {} x {RUNS} p50/p95 {:.1}/{:.1} us",
                n / RUNS,
                times[n / 2] as f64 / 1000.,
                times[n * 95 / 100] as f64 / 1000.
            );
        }
    }
    Ok(())
}

fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let action = args
        .next()
        .context("sample, isolated, owners, stations, measure, memory or compare")?;
    let file = args.next().context("timetable.bin or search.bin")?;
    if action == "compare" {
        let a = kante_search::load(Path::new(&file))?;
        let b = kante_search::load(Path::new(&args.next().context("other search.bin")?))?;
        return compare(
            &a,
            &b,
            &fs::read_to_string(args.next().context("queries.tsv")?)?,
        );
    }
    if action == "measure" {
        let ix = kante_search::load(Path::new(&file))?;
        return measure(&ix, &fs::read_to_string(args.next().context("cases.tsv")?)?);
    }
    let tt: Timetable = io::load(Path::new(&file), TIMETABLE_SCHEMA)?;
    match action.as_str() {
        "memory" => {
            use kante_core::mem;
            let path = args.next().context("search.bin")?;
            let before = (mem::heap(), mem::os().private);
            let ix = kante_search::load(Path::new(&path))?;
            let after = (mem::heap(), mem::os().private);
            ensure!(
                ix.station_count() as usize == tt.stations.len()
                    && ix.feed_version() == tt.feed_version,
                "station cache and timetable differ"
            );
            println!(
                "timetable alone → plus search in bytes: heap {} → {}, private {} → {}",
                before.0, after.0, before.1, after.1
            );
            if let Some(cases) = args.next() {
                compare(&ix, &ix, &fs::read_to_string(cases)?)?;
                println!(
                    "after replay: heap {}, private {}",
                    mem::heap(),
                    mem::os().private
                );
            }
        }
        "owners" => {
            let ix = kante_search::build(&owners(&tt), &[], None)?;
            measure(&ix, &fs::read_to_string(args.next().context("cases.tsv")?)?)?;
        }
        "sample" => sample(&tt),
        "isolated" => {
            let ix = kante_search::build(&tt, &[], None)?;
            measure(&ix, &fs::read_to_string(args.next().context("cases.tsv")?)?)?;
        }
        "stations" => {
            let path = args.next().context("output file")?;
            kante_search::save_stations(Path::new(&path), &tt)?;
            eprintln!("{}", kante_core::mem::line());
        }
        _ => bail!("unknown action"),
    }
    Ok(())
}
