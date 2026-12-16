//! Match rates of recorded live documents against a built multi-feed timetable,
//! through the matching the server uses (per timetable feed, aliases included).
//! Skipped (with a note) when the files are not there.
//!
//! `KANTE_DACH_TIMETABLE`: a `timetable.bin` with a feed table.
//! `KANTE_DACH_RT`: `feed=path,feed=path` (GTFS-RT documents and the timetable feed
//! they report for), default the recorded DELFI samples in `C:\Users\samue\dach-data\c-live`.
//! `KANTE_DACH_RT_DUMP`: a file to write one line per journey and match, to compare runs.

use kante_core::{Timetable, TIMETABLE_SCHEMA};
use kante_rt::{parse_gtfs_rt, Matcher};
use std::io::Write;
use std::path::PathBuf;

fn timetable() -> Option<Timetable> {
    let p = PathBuf::from(std::env::var_os("KANTE_DACH_TIMETABLE")?);
    match kante_core::io::load::<Timetable>(&p, TIMETABLE_SCHEMA) {
        Ok(tt) => Some(tt),
        Err(e) => {
            eprintln!("skipped: {e}");
            None
        }
    }
}

#[test]
fn recorded_documents_match_per_feed() {
    let Some(tt) = timetable() else {
        eprintln!("skipped: KANTE_DACH_TIMETABLE not set");
        return;
    };
    let docs = std::env::var("KANTE_DACH_RT").unwrap_or_else(|_| {
        r"delfi=C:\Users\samue\dach-data\c-live\de-gtfsrt-1.pb,delfi=C:\Users\samue\dach-data\c-live\de-gtfsrt-3.pb".into()
    });
    let matcher = Matcher::new(&tt);
    let mut dump = std::env::var_os("KANTE_DACH_RT_DUMP").map(|p| std::io::BufWriter::new(std::fs::File::create(p).unwrap()));
    for doc in docs.split(',') {
        let (feed_id, path) = doc.split_once('=').expect("feed=path");
        let Ok(bytes) = std::fs::read(path) else {
            eprintln!("skipped: {path} not found");
            continue;
        };
        let feed = tt.feeds.iter().position(|f| f.id == feed_id).expect("feed in the timetable") as kante_core::FeedIdx;
        let (mut journeys, mut matched, mut overlays, mut other_feed, mut cancelled) = (0usize, 0usize, 0usize, 0usize, 0usize);
        let mut out = Vec::new();
        parse_gtfs_rt(&bytes, |j| {
            journeys += 1;
            out.clear();
            let hit = matcher.match_journey(&tt, feed, &j, &mut out).is_ok();
            matched += hit as usize;
            overlays += out.len();
            other_feed += out.iter().filter(|m| tt.trips[m.trip as usize].feed != feed).count();
            cancelled += out.iter().filter(|m| m.live.cancelled).count();
            if let Some(d) = dump.as_mut() {
                for m in &out {
                    let deps: Vec<_> = m.live.dep_delays().collect();
                    let skipped: Vec<_> = if m.live.has_skipped() { (0..m.live.len()).map(|p| m.live.is_stop_skipped(p)).collect() } else { Vec::new() };
                    writeln!(d, "{feed_id}\t{}\t{}\t{}\t{}\t{:?}\t{}\t{:?}\t{:?}", j.trip_id, j.operating_day, m.date, tt.trip_gtfs_id(m.trip), m.method, m.live.cancelled, deps, skipped).unwrap();
                }
                if out.is_empty() {
                    writeln!(d, "{feed_id}\t{}\t{}\tunmatched", j.trip_id, j.operating_day).unwrap();
                }
            }
        })
        .unwrap();
        eprintln!(
            "{path} ({feed_id}): {journeys} journeys, {matched} matched ({:.2} %), {overlays} overlays, {other_feed} on another feed's trip, {cancelled} cancelled",
            100.0 * matched as f64 / journeys.max(1) as f64
        );
    }
}
