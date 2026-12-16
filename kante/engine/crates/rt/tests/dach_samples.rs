//! Match rates of recorded live documents against a multi-feed `timetable.bin` (skipped if unset).
//! Env: `KANTE_DACH_TIMETABLE`, `KANTE_DACH_RT` (`feed=path,...`), `KANTE_DACH_RT_DUMP` (per-match TSV).

use kante_core::{Timetable, TIMETABLE_SCHEMA};
use kante_rt::{parse_gtfs_rt, Matcher};
use std::io::Write;
use std::path::PathBuf;

#[test]
fn recorded_documents_match_per_feed() {
    let Some(tt) = std::env::var_os("KANTE_DACH_TIMETABLE").and_then(|p| kante_core::io::load::<Timetable>(&PathBuf::from(p), TIMETABLE_SCHEMA).map_err(|e| eprintln!("skipped: {e}")).ok()) else {
        eprintln!("skipped: KANTE_DACH_TIMETABLE not set"); return;
    };
    let docs = std::env::var("KANTE_DACH_RT").unwrap_or_else(|_| r"delfi=C:\Users\samue\dach-data\c-live\de-gtfsrt-1.pb,delfi=C:\Users\samue\dach-data\c-live\de-gtfsrt-3.pb".into());
    let (matcher, mut dump) = (Matcher::new(&tt), std::env::var_os("KANTE_DACH_RT_DUMP").map(|p| std::io::BufWriter::new(std::fs::File::create(p).unwrap())));
    for doc in docs.split(',') {
        let (feed_id, path) = doc.split_once('=').expect("feed=path");
        let Ok(bytes) = std::fs::read(path) else { eprintln!("skipped: {path} not found"); continue; };
        let feed = tt.feeds.iter().position(|f| f.id == feed_id).expect("feed in the timetable") as kante_core::FeedIdx;
        let ((mut journeys, mut matched, mut overlays, mut other_feed, mut cancelled), mut out) = ((0usize, 0, 0, 0, 0), Vec::new());
        parse_gtfs_rt(&bytes, |j| {
            journeys += 1; out.clear();
            matched += matcher.match_journey(&tt, feed, &j, &mut out).is_ok() as usize;
            overlays += out.len();
            other_feed += out.iter().filter(|m| tt.trips[m.trip as usize].feed != feed).count();
            cancelled += out.iter().filter(|m| m.live.cancelled).count();
            if let Some(d) = dump.as_mut() {
                for m in &out {
                    let deps: Vec<_> = m.live.dep_delays().collect();
                    let skipped: Vec<_> = if m.live.has_skipped() { (0..m.live.len()).map(|p| m.live.is_stop_skipped(p)).collect() } else { Vec::new() };
                    writeln!(d, "{feed_id}\t{}\t{}\t{}\t{}\t{:?}\t{}\t{:?}\t{:?}", j.trip_id, j.operating_day, m.date, tt.trip_gtfs_id(m.trip), m.method, m.live.cancelled, deps, skipped).unwrap();
                }
                if out.is_empty() { writeln!(d, "{feed_id}\t{}\t{}\tunmatched", j.trip_id, j.operating_day).unwrap(); }
            }
        }).unwrap();
        eprintln!("{path} ({feed_id}): {journeys} journeys, {matched} matched ({:.2} %), {overlays} overlays, {other_feed} on another feed's trip, {cancelled} cancelled", 100.0 * matched as f64 / journeys.max(1) as f64);
    }
}
