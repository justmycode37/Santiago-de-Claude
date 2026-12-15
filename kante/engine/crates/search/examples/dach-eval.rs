//! Replay independent samples from `tools/search-eval/dach.py`: `dach-eval DIR [PBF ...]`.
use anyhow::{ensure, Context, Result};
use kante_core::{BBox, LatLon, Station, Timetable};
use kante_search::{HitKind, Official, PLACES_FILE};
use std::{collections::BTreeMap, fs, path::PathBuf, time::Instant};

fn same_number(name: &str, expected: &str) -> bool {
    let compact = |s: &str| s.split_whitespace().collect::<String>().to_lowercase();
    let wanted = compact(expected);
    name.rmatch_indices(' ').any(|(i, _)| compact(&name[i + 1..]) == wanted)
}

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let dir = PathBuf::from(args.next().context("missing case directory")?);
    let pbfs: Vec<_> = args.map(PathBuf::from).collect();
    let mut tt = Timetable::default();
    for line in fs::read_to_string(dir.join("stations.tsv"))?.lines() {
        let f: Vec<_> = line.split('\t').collect();
        ensure!(f.len() == 4, "bad station");
        let (gtfs_id, name) = (tt.push_meta_str(f[0]), tt.push_meta_str(f[1]));
        tt.stations.push(Station { gtfs_id, name, pos: LatLon::from_deg(f[2].parse()?, f[3].parse()?), didok: 0, modes: kante_core::Mode::Rail.bit(), weight: 1, pad: 0 });
    }
    let places = dir.join(PLACES_FILE);
    if !pbfs.is_empty() {
        ensure!(!tt.stations.is_empty(), "need a station id to identify the region");
        let region = if tt.station_gtfs_id(0).starts_with("de:") { &kante_core::region::DE } else { &kante_core::region::AT };
        let off = Official::for_region(region, BBox::from_deg(45., 5., 56., 18.));
        kante_search::save_places(&places, 1, |_| {
            let ix = kante_search::build_with(&Timetable::default(), &pbfs, None, &off, None, &mut |s| eprintln!("{s}"))?;
            eprintln!("{:?}", ix.stats());
            Ok(ix)
        })?;
    }
    let index = dir.join("eval-stations.bin");
    let start = Instant::now();
    kante_search::save_stations(&index, &tt)?;
    println!("{} stations in {:.2?}", tt.stations.len(), start.elapsed());
    drop(tt);
    let ix = kante_search::load(&index)?;
    let st = ix.stats();
    let bytes = fs::metadata(&places)?.len() + fs::metadata(&index)?.len();
    let entries = st.stations + st.places + st.houses + st.streets;
    println!("{st:?}\n{bytes} bytes, {:.1} MB per million entries", bytes as f64 / entries as f64);
    let cases = fs::read_to_string(dir.join("cases.tsv"))?;
    let (mut times, mut scores, mut equivalent) = (BTreeMap::<&str, Vec<u128>>::new(), BTreeMap::<&str, [usize; 3]>::new(), BTreeMap::<&str, usize>::new());
    for pass in 0..4 {
        for line in cases.lines() {
            let f: Vec<_> = line.split('\t').collect();
            ensure!(f.len() == 5, "bad case");
            let (group, q, expected) = (f[0], f[1], f[2]);
            let p = LatLon::from_deg(f[3].parse()?, f[4].parse()?);
            let near = LatLon::from_deg(p.lat_deg() + 0.001, p.lon_deg() + 0.001);
            if group == "address" {
                let area = BBox::around(near, 1500.);
                let t = Instant::now();
                let local = ix.search_within(q, Some(near), Some(area), 10);
                if pass != 0 { times.entry("bounded address").or_default().push(t.elapsed().as_micros()); }
                ensure!(local.iter().all(|h| area.contains(&h.pos)), "hit outside search area");
            }
            let t = Instant::now();
            let hits = match group {
                "kind" => ix.search_tags(&[q], "", near, None, 1500., 10),
                "reverse" => ix.reverse(LatLon::from_deg(p.lat_deg() + 0.00003, p.lon_deg())).into_iter().collect(),
                "address" | "variant" => ix.search(q, None, 10),
                _ => ix.search(q, Some(near), 10),
            };
            let micros = t.elapsed().as_micros();
            if pass != 0 {
                times.entry(if matches!(group, "kind" | "reverse") { group } else { "search" }).or_default().push(micros);
                continue;
            }
            let is_addr_hit = |h: &kante_search::Hit, strict: bool| h.kind == HitKind::Address && h.pos.dist_m(&p) < 60. && if strict { h.name.ends_with(&format!(" {expected}")) } else { same_number(&h.name, expected) };
            let rank = hits.iter().position(|h| match group {
                "address" | "variant" | "reverse" => is_addr_hit(h, true),
                "ambiguous" => (h.name.starts_with(q) || (q == "Freiburg" && h.name.starts_with("Fribourg"))) && h.pos.dist_m(&p) < 5000.,
                _ => h.id == expected,
            }).unwrap_or(100);
            let equiv = matches!(group, "address" | "variant" | "reverse") && hits.iter().take(3).any(|h| is_addr_hit(h, false));
            if matches!(group, "address" | "variant" | "reverse") { *equivalent.entry(group).or_default() += equiv as usize; }
            if rank >= 3 && std::env::var_os("KANTE_EVAL_MISSES").is_some() {
                let first = hits.first().map(|h| (&h.name, &h.detail, h.pos.dist_m(&p)));
                let reason = match group {
                    "kind" if rank < 10 => "rank 4-10",
                    "kind" if ix.search_tags(&[q], "", near, None, 1500., 40).iter().any(|h| h.id == expected) => "rank 11-40",
                    "kind" if ix.resolve(expected).is_some() => "indexed, absent from first 40",
                    "kind" => "not indexed",
                    "reverse" if hits.first().is_some_and(|h| h.kind == HitKind::Poi) => "nearer place",
                    "address" | "variant" | "reverse" if equiv => "number spelling",
                    "reverse" => "other address",
                    _ => "other",
                };
                eprintln!("miss {group} {q:?}, expected {expected:?}, first {first:?}, reason {reason}");
            }
            let s = scores.entry(group).or_default();
            (s[0], s[1], s[2]) = (s[0] + 1, s[1] + (rank == 0) as usize, s[2] + (rank < 3) as usize);
        }
    }
    for (g, [n, a, b]) in scores { println!("{g}: {n} cases, top1 {a}, top3 {b}"); }
    for (g, n) in equivalent { println!("{g} ignoring number case and spaces: top3 {n}"); }
    for (op, mut t) in times {
        t.sort_unstable();
        println!("{op}: {} samples, p50 {} us, p95 {} us", t.len(), t[t.len() / 2], t[t.len() * 95 / 100]);
    }
    Ok(())
}

#[test]
fn same_number_preserves_boundary_and_unit() {
    assert!(same_number("Molitorgasse 4 - 8", "4-8") && same_number("Dorfstraße 7A", "7a"));
    assert!(!same_number("Dorfstraße 17A", "7a") && !same_number("Dorfstraße 19-21", "19-21/7"));
}
