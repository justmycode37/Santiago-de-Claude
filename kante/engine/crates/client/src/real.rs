//! Compare to the full server timetable and its precomputed departure indices.
use super::*;
use kante_core::{io, LinkData, Timetable, LINKS_SCHEMA, TIMETABLE_SCHEMA};
use std::{fs, path::PathBuf};

#[test]
#[ignore = "needs KANTE_BUILT and KANTE_SNAPSHOT from the same release"]
fn national_parity() -> Result<()> {
    let built = PathBuf::from(std::env::var("KANTE_BUILT")?);
    let tt: Timetable = io::load(&built.join("timetable.bin"), TIMETABLE_SCHEMA)?;
    let links: LinkData = io::load(&built.join("links.bin"), LINKS_SCHEMA)?;
    let client = Planner::load(fs::read(std::env::var("KANTE_SNAPSHOT")?)?)?;
    let compact = client.router.timetable();
    assert_eq!(tt.feed_version, compact.feed_version);
    assert_eq!(tt.stop_patterns, compact.stop_patterns);
    assert_eq!(tt.trip_times, compact.trip_times);
    assert_eq!(tt.times, compact.times);
    assert_eq!(links.normal.edges, client.paths.edges);
    assert_eq!(links.normal.off, client.paths.off);
    assert_eq!(tt.trips.len(), compact.trips.len());
    for (i, (a, b)) in tt.trips.iter().zip(&compact.trips).enumerate() {
        assert_eq!((a.pattern, a.service), (b.pattern, b.service));
        assert_eq!(client.ids.id(i as u32)?, tt.trip_gtfs_id(i as u32));
    }
    let router = Router::new(Arc::new(tt));
    let tt = router.timetable();
    let mut stations: Vec<_> = tt.stations.iter().collect();
    stations.sort_by_key(|s| std::cmp::Reverse(s.weight));
    let mut changed = 0;
    for i in 0..256 {
        let a = stations[(i * 197) % 1024];
        let b = stations[(i * 137 + 1) % stations.len()];
        let ends = |st: &kante_core::Station| st.stops.iter().map(|&s| (s, 0)).collect::<Vec<_>>();
        let (access, egress) = (ends(a), ends(b));
        let date = tt.start_date + [0, 15, 16, 103, 105, 106, 210, 363][i / 32] % tt.n_days as i32;
        let mut q = Query::new(
            date,
            (i as i32 * 7759) % 86400,
            &access,
            &egress,
            &links.normal,
        );
        assert_eq!(
            client.router.departures(&a.stops, date, q.from, 40, None),
            router.departures(&a.stops, date, q.from, 40, None),
            "departures at {}",
            a.name
        );
        let expected = router.plan(&q);
        q.footpaths = &client.paths;
        let got = client.router.plan(&q);
        if got != expected {
            changed += 1;
            eprintln!(
                "{} → {} on {} at {} differs",
                a.name,
                b.name,
                time::fmt_date(date),
                q.from
            );
        }
    }
    assert_eq!(changed, 0);
    Ok(())
}
