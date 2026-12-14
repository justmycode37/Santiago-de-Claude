//! Sample the busiest stations of a joined timetable and replay a frozen set
//! of names. See docs/dach/search.md and tools/search-eval/stations.py.
use anyhow::{bail, ensure, Context, Result};
use kante_core::{io, LatLon, Timetable, FLAG_NO_PICKUP, TIMETABLE_SCHEMA};
use kante_search::SearchIndex;
use std::{collections::BTreeMap, fs, path::Path, time::Instant};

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
            println!(
                "{cc}\t{}\t{}\t{}\t{}\t{}\t{}",
                counts[i as usize],
                tt.station_key(i),
                tt.station_gtfs_id(i),
                pos.lat_deg(),
                pos.lon_deg(),
                tt.station_name(i).replace(['\t', '\n', '\r'], " ")
            );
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

fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let action = args
        .next()
        .context("sample, isolated, stations or measure")?;
    let file = args.next().context("timetable.bin or search.bin")?;
    if action == "measure" {
        let ix = kante_search::load(Path::new(&file))?;
        return measure(&ix, &fs::read_to_string(args.next().context("cases.tsv")?)?);
    }
    let tt: Timetable = io::load(Path::new(&file), TIMETABLE_SCHEMA)?;
    match action.as_str() {
        "sample" => sample(&tt),
        "isolated" => {
            let ix = kante_search::build(&tt, &[], None)?;
            measure(&ix, &fs::read_to_string(args.next().context("cases.tsv")?)?)?;
        }
        "stations" => {
            let path = args.next().context("output file")?;
            kante_search::save_stations(Path::new(&path), &tt)?;
        }
        _ => bail!("unknown action"),
    }
    Ok(())
}
