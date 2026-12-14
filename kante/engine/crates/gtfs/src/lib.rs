//! kante-gtfs — timetable feeds (GTFS) and their countries' registries of stops turned into one routing-ready
//! [`kante_core::Timetable`]: the Swiss national feed with the atlas exports, as it always was ([`import`]), and
//! any number of further feeds joined to it ([`import_feeds`]: Germany's DELFI feed with zHV, Austria's feeds).
//!
//! Several feeds: `docs/dach/join.md` says what is decided where two feeds meet (stations that are the same,
//! trains both have, who carries which stretch); the modules `ifopt` (stops of feeds that name them by DHID or
//! IFOPT id), `registry` and `join` hold it. The first feed's stops, stations, patterns and trips keep the
//! numbers and ids they have when it is imported alone, and a timetable of the Swiss feed alone is byte for byte
//! what it was.
//!
//! See `docs/ARCHITECTURE.md` for the contract. What this crate decides for the Swiss feed:
//!
//! **Stops and stations.** A Stop is every `stop_id` that `stop_times.txt`
//! references; a Station is a GTFS parent with at least one such stop (a stop
//! without parent is its own station). `Stop::sloid` is `original_stop_id`.
//!
//! **Labels.** `platform_code` is the sign text. Digits followed by upper-case
//! sector letters are split (`"5A-C"` → label `"5"`, sectors `"A-C"`), unless
//! the registry edge itself carries that designation (`"11A"` in Niederbipp is
//! a track name). Without a `platform_code` the atlas `designation` is used.
//! Nothing is ever derived from ids or operational codes.
//!
//! **Positions.** Sector centroid > atlas boarding point > GTFS coordinate.
//! Sector points are looked up on the stop's own edge and on the other atlas
//! edges of the same stop with the same designation (a track is often
//! registered as two operational halves, with the sector points on one).
//! A stop counts as a boarding point when its SLOID is an atlas boarding
//! platform, has the edge form `ch:1:sloid:<stop>:<area>:<edge>`, or the feed
//! gives it a `platform_code`.
//!
//! **Patterns.** Trips are grouped by (route, stop sequence, pickup/drop-off
//! flags), sorted by time and split greedily into chains without overtaking.
//! Patterns are ordered by line; the output is deterministic.
//!
//! **Frequencies.** Every `frequencies.txt` window becomes individual trips at
//! `max(headway_secs, min_headway_s)`, from `start_time` to `end_time`
//! inclusive (in this feed `end_time` is the last departure); the last real
//! departure is added when the coarser grid misses it. Such trips carry
//! `TRIP_FREQUENCY`, the real headway, and the id `<template trip_id>@HH:MM:SS`
//! of their first departure, so every instance has a distinct id.
//!
//! **Transfers.** Type 4 rows become `continuations` (with their `TraCal_*`
//! calendar). A continuation whose second trip departs *before* the first one
//! arrives is not an error: the second trip belongs to the following service
//! day (a train arriving 24:58 continuing as a trip that starts 01:01).
//! Type 2 rows without route/trip restriction become `official_transfers`;
//! type 2 rows restricted to a trip pair have no place in the contract and
//! are only counted (see [`ImportReport`]).
//!
//! **Station weight.** Mode-weighted departures per day averaged over the
//! feed (rail 10, rack rail 5, metro 4, boat 3, tram and funicular 2,
//! everything else 1, on-demand 0.5), at least 1 for any station with a
//! boardable departure.

mod assemble;
mod atlas;
mod csv;
mod ifopt;
mod import;
mod join;
mod model;
mod names;
mod patterns;
mod registry;
mod report;
mod runs;
mod stop_times;
mod verify;
mod zipio;

use std::path::{Path, PathBuf};

pub use import::Imported;
pub use join::report::{FeedLine, JoinReport, Limits, Unjoined, LIMITS};
pub use report::ImportReport;
pub use verify::verify;

#[derive(Clone, Debug)]
pub struct ImportOptions {
    pub gtfs_zip: PathBuf,
    /// Directory with traffic-point.csv, sectors.csv, prm-platform.csv (atlas). Optional.
    pub atlas_dir: Option<PathBuf>,
    /// Frequency templates are materialised with at least this headway (default 300 s).
    pub min_headway_s: u32,
}

impl Default for ImportOptions {
    fn default() -> Self {
        ImportOptions { gtfs_zip: PathBuf::from("data/raw/gtfs/gtfs.zip"), atlas_dir: None, min_headway_s: 300 }
    }
}

/// How a feed names its stops, and what else is read from it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FeedKind {
    /// The Swiss national feed: stations are GTFS parents, boarding points are atlas SLOIDs (`original_stop_id`).
    Swiss,
    /// A feed whose stop ids are DHIDs or IFOPT ids (`de:06412:10:20:1`, `at:49:1349:0:1`): Germany's (DELFI),
    /// Austria's.
    Ifopt,
}

/// One timetable feed to import: its line of the feed table (`kante_core::Feed`) and where its files are.
#[derive(Clone, Debug)]
pub struct FeedInput {
    /// `kante_core::Feed::id`: "ch", "delfi", "oebb".
    pub id: String,
    pub name: String,
    /// The countries whose stations it owns.
    pub countries: Vec<String>,
    pub timezone: String,
    pub credit: String,
    pub zip: PathBuf,
    pub kind: FeedKind,
    /// The registry of its stops and platforms: the folder of the atlas exports for the Swiss feed, zHV's archive
    /// for a German one, the stop register's archive for an Austrian one. Optional.
    pub registry: Option<PathBuf>,
    /// Frequency templates are materialised with at least this headway.
    pub min_headway_s: u32,
}

/// Import the feed. Rows that reference unknown ids are skipped; a missing
/// member or column is an error.
pub fn import(opts: &ImportOptions) -> anyhow::Result<kante_core::Timetable> {
    import::run(opts).map(|(tt, _)| tt)
}

/// [`import`], plus the counts of what was read, skipped and repaired.
pub fn import_with_report(opts: &ImportOptions) -> anyhow::Result<(kante_core::Timetable, ImportReport)> {
    import::run(opts)
}

/// Imports the feeds into one timetable, the first one first ([`feed_inputs`] makes the list from the region
/// table). The first feed is imported as it is alone; every other is joined to what is there (docs/dach/join.md).
/// `today`: the day of the build, for the warning about feeds that have run out; `None` leaves it out.
///
/// The join's report comes with the timetable; [`JoinReport::check`] says whether it is within the limits.
pub fn import_feeds(inputs: &[FeedInput], today: Option<kante_core::time::Date>) -> anyhow::Result<Imported> {
    import::run_feeds(inputs, today)
}

/// The feeds of `regions` as files under the data directory `data` (`kante_core::region`: Switzerland's feed with
/// the atlas exports, Germany's with zHV, Austria's), in the table's order. A feed of a region beyond the first
/// whose file is not there is left out and named in the second list: not every feed has to be there (Austria's
/// national one is behind a login). The first region's feed is always in the list: without its file the import
/// fails, as it did.
pub fn feed_inputs(data: &Path, regions: &[&kante_core::region::Region], min_headway_s: u32) -> (Vec<FeedInput>, Vec<String>) {
    let (mut inputs, mut missing) = (Vec::new(), Vec::new());
    for (r, region) in regions.iter().enumerate() {
        let swiss = region.id == kante_core::region::DEFAULT;
        // (zHV, or Austria's stop register: `registry::Zhv::load` tells them apart)
        let formats: &[&str] = if swiss { &["atlas"] } else { &["zhv", "mvo-stops"] };
        let listed = region.registries.iter().find(|s| formats.contains(&s.format));
        let registry = listed.map(|s| data.join(s.path)).filter(|p| match swiss {
            true => p.join("traffic-point.csv").exists(),
            false => p.exists(),
        });
        if let (false, None, Some(s)) = (swiss, &registry, listed) {
            missing.push(format!("registry {} ({}): no file {}; its stops keep the feed's positions", s.id, region.id, s.path));
        }
        let mut absent: Vec<&str> = Vec::new();
        for source in region.feeds {
            let zip = data.join(source.path);
            if r > 0 && !zip.exists() {
                absent.push(source.id);
                continue;
            }
            // (a feed another one has the journeys of: Wiener Linien's own beside the Eastern Region's set)
            if let Some(other) = region.feeds.iter().find(|o| !source.unless.is_empty() && o.id == source.unless && data.join(o.path).exists()) {
                missing.push(format!("feed {} ({}): left out, {} is there and has its journeys", source.id, source.name, other.id));
                continue;
            }
            inputs.push(FeedInput {
                id: source.id.to_string(),
                name: source.name.to_string(),
                countries: source.countries.iter().map(|c| c.to_string()).collect(),
                timezone: source.timezone.to_string(),
                credit: source.credit.to_string(),
                zip,
                kind: if swiss { FeedKind::Swiss } else { FeedKind::Ifopt },
                registry: registry.clone(),
                min_headway_s,
            });
        }
        // (one line a region: Austria's table lists nine feeds only a host with the account has)
        match absent.as_slice() {
            [] => {}
            [id] => {
                let s = region.feeds.iter().find(|s| s.id == *id).expect("of this table");
                missing.push(format!("feed {} ({}): no file {}; the timetable is made without it", s.id, s.name, s.path));
            }
            ids => missing.push(format!("feeds {} ({}): their files are not there; the timetable is made without them", ids.join(", "), region.name)),
        }
    }
    (inputs, missing)
}

/// Where the feed's stops are (every row of `stops.txt` with a coordinate), without importing the rest: what
/// `kante clip` cuts the map of the countries around round.
pub fn stop_positions(gtfs_zip: &std::path::Path) -> anyhow::Result<Vec<kante_core::LatLon>> {
    let buf = zipio::read_path(gtfs_zip, "stops.txt")?;
    let mut t = csv::Table::new("stops.txt", &buf, b',')?;
    let (lat, lon) = (t.col("stop_lat")?, t.col("stop_lon")?);
    let mut out = Vec::new();
    while t.next() {
        if let (Some(a), Some(o)) = (csv::parse_f64(t.get(lat)), csv::parse_f64(t.get(lon))) {
            if (-90.0..=90.0).contains(&a) && (-180.0..=180.0).contains(&o) && (a, o) != (0.0, 0.0) {
                out.push(kante_core::LatLon::from_deg(a, o));
            }
        }
    }
    Ok(out)
}
