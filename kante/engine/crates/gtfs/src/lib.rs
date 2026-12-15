//! kante-gtfs — timetable feeds (GTFS) and their countries' registries of stops turned into one routing-ready
//! [`kante_core::Timetable`] ([`import_feeds`]): the feeds of the regions an engine is built for
//! ([`feed_inputs`]), one or many, each read as its line of the region table says ([`FeedKind`]).
//!
//! Several feeds: `kante/docs/JOIN.md` says what is decided where two feeds meet (stations that are the same,
//! trains both have, who carries which stretch); the modules `ifopt` (stops of feeds that name them by DHID or
//! IFOPT id), `registry` and `join` hold it. The first feed's stops, stations, patterns and trips keep the
//! numbers and ids they have when it is imported alone.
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
//! are only counted (see [`ImportReport`]). Type 1 rows of every feed become
//! `guarantees` (kante/docs/JOIN.md, "Guaranteed connections").
//!
//! **Line colours.** A line keeps its feed's `route_color`, else gets one from
//! its region's lists (`colours.rs`; docs/line-colours.md).
//!
//! **Station weight.** Mode-weighted departures per day averaged over the
//! feed (rail 10, rack rail 5, metro 4, boat 3, tram and funicular 2,
//! everything else 1, on-demand 0.5), at least 1 for any station with a
//! boardable departure.

mod assemble;
mod atlas;
mod colours;
mod csv;
mod ifopt;
mod import;
mod join;
mod model;
mod names;
mod numbers;
mod openstation;
mod patterns;
mod registry;
mod report;
mod runs;
mod stop_times;
mod verify;
mod zipio;

use std::path::{Path, PathBuf};

pub use import::Imported;
pub use numbers::{apply as station_numbers, number_sources, NumberSource, NumbersReport};
pub use join::report::{FeedLine, InlandLine, JoinReport, Limits, Unjoined, LIMITS};
pub use report::ImportReport;
pub use verify::verify;

/// How a feed names its stops, and what else is read from it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FeedKind {
    /// The Swiss national feed: stations are GTFS parents, boarding points are atlas SLOIDs (`original_stop_id`).
    Swiss,
    /// A feed whose stop ids are DHIDs or IFOPT ids (`de:06412:10:20:1`, `at:49:1349:0:1`): Germany's (DELFI),
    /// Austria's.
    Ifopt,
}

impl FeedKind {
    /// The importer of a feed of this format (`kante_core::region::FeedSource::format`).
    pub fn of_format(format: &str) -> Option<FeedKind> {
        match format {
            "gtfs-sloid" => Some(FeedKind::Swiss),
            "gtfs-ifopt" => Some(FeedKind::Ifopt),
            _ => None,
        }
    }

    /// The formats of stop registry it reads (`kante_core::region::Source::format`): the folder of the atlas
    /// exports; zHV's archive or Austria's stop register (`registry::Zhv::load` tells the two apart).
    fn registries(self) -> &'static [&'static str] {
        match self {
            FeedKind::Swiss => &["atlas"],
            FeedKind::Ifopt => &["zhv", "mvo-stops"],
        }
    }
}

/// One timetable feed to import: its line of the feed table (`kante_core::Feed`) and where its files are.
#[derive(Clone, Debug)]
pub struct FeedInput {
    /// `kante_core::Feed::id`: "ch", "delfi", "mvo-rail".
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
    /// Its in-seat continuations may be inferred where it does not state them
    /// (`kante_core::region::FeedSource::infer_continuations`).
    pub infer_continuations: bool,
    /// The lists that colour the lines it does not colour itself, in their order (`kante_core::region::ColourSource`).
    pub colours: Vec<ColourInput>,
}

/// A list of line colours for a feed (`kante_core::region::ColourSource`; the formats: `colours.rs`).
#[derive(Clone, Debug)]
pub struct ColourInput {
    pub id: String,
    pub format: String,
    pub data: ColourData,
}

#[derive(Clone, Debug)]
pub enum ColourData {
    /// One that comes with the engine.
    Embedded(&'static [u8]),
    File(PathBuf),
}

impl FeedInput {
    /// The table's feed `source`, its file at `zip` and its registry (of a format its importer reads) at
    /// `registry`.
    pub fn of(source: &kante_core::region::FeedSource, zip: PathBuf, registry: Option<PathBuf>, min_headway_s: u32) -> anyhow::Result<FeedInput> {
        let Some(kind) = FeedKind::of_format(source.format) else { anyhow::bail!("feed {}: no importer reads the format {:?}", source.id, source.format) };
        Ok(FeedInput {
            id: source.id.to_string(),
            name: source.name.to_string(),
            countries: source.countries.iter().map(|c| c.to_string()).collect(),
            timezone: source.timezone.to_string(),
            credit: source.credit.to_string(),
            zip,
            kind,
            registry,
            min_headway_s,
            infer_continuations: source.infer_continuations,
            colours: Vec::new(),
        })
    }
}

/// Imports the feeds into one timetable, in their order ([`feed_inputs`] makes the list from the region table):
/// rows that reference unknown ids are skipped, a missing member or column is an error. The first feed is imported
/// as it is; every other is joined to what is there (kante/docs/JOIN.md). `today`: the day of the build, for the
/// warning about feeds that have run out; `None` leaves it out.
///
/// What was read, skipped and repaired in each feed and the join's report come with the timetable;
/// [`JoinReport::check`] says whether the join is within the limits.
pub fn import_feeds(inputs: &[FeedInput], today: Option<kante_core::time::Date>) -> anyhow::Result<Imported> {
    import::run_feeds(inputs, today)
}

/// The feeds of `regions` as files under the data directory `data`, in the table's order, each with the registry
/// of its region that its importer reads (`kante_core::region`). A feed the table calls required whose file is
/// not there is an error; any other absent feed or registry is left out and named in the second list (Austria's
/// national feeds are behind a login). At least one feed must be there.
pub fn feed_inputs(data: &Path, regions: &[&kante_core::region::Region], min_headway_s: u32) -> anyhow::Result<(Vec<FeedInput>, Vec<String>)> {
    let (mut inputs, mut missing) = (Vec::new(), Vec::new());
    for region in regions {
        let mut absent: Vec<&str> = Vec::new();
        for source in region.feeds {
            let zip = data.join(source.path);
            let mut input = FeedInput::of(source, zip, None, min_headway_s)?;
            if !input.zip.exists() {
                if source.required {
                    anyhow::bail!("feed {} ({}): no file {} (the timetable of {} is not made without it)", source.id, source.name, input.zip.display(), region.name);
                }
                absent.push(source.id);
                continue;
            }
            if let Some(listed) = region.registries.iter().find(|s| input.kind.registries().contains(&s.format)) {
                let path = data.join(listed.path);
                // (the atlas exports are a folder, there with its list of boarding points)
                if if listed.format == "atlas" { path.join("traffic-point.csv").exists() } else { path.exists() } {
                    input.registry = Some(path);
                } else {
                    let note = format!("registry {} ({}): not at {}; its stops keep the feed's positions", listed.id, region.id, listed.path);
                    if !missing.contains(&note) {
                        missing.push(note);
                    }
                }
            }
            for c in region.colours.iter().filter(|c| c.feed == source.id) {
                let data = if c.path.is_empty() { ColourData::Embedded(c.embedded) } else { ColourData::File(data.join(c.path)) };
                if let ColourData::File(p) = &data {
                    if !p.exists() {
                        missing.push(format!("line colours {} ({}): not at {}; its lines keep the feed's colours", c.id, region.id, c.path));
                        continue;
                    }
                }
                input.colours.push(ColourInput { id: c.id.to_string(), format: c.format.to_string(), data });
            }
            inputs.push(input);
        }
        // (one line a region, not one a feed: Austria's table lists nine)
        match absent.as_slice() {
            [] => {}
            [id] => {
                let s = region.feeds.iter().find(|s| s.id == *id).expect("of this table");
                missing.push(format!("feed {} ({}): no file {}; the timetable is made without it", s.id, s.name, s.path));
            }
            ids => missing.push(format!("feeds {} ({}): their files are not there; the timetable is made without them", ids.join(", "), region.name)),
        }
    }
    if inputs.is_empty() {
        anyhow::bail!("no timetable feed of {} is under {}", regions.iter().map(|r| r.name).collect::<Vec<_>>().join(", "), data.display());
    }
    Ok((inputs, missing))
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

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::region;

    /// A data folder with the files `paths` (empty files: the inputs are only listed here).
    fn data(tag: &str, paths: &[&str]) -> PathBuf {
        let d = std::env::temp_dir().join(format!("kante-feed-inputs-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        for p in paths {
            let p = d.join(p);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, b"").unwrap();
        }
        d
    }

    /// Every region's feeds, registries and colour lists there: a selection gives its regions' feeds, in the table's
    /// order however it is written, each with its own region's registry, its importer and its colour lists, and
    /// nothing of another region.
    #[test]
    fn a_selection_gives_its_regions_feeds() {
        // (the atlas exports are a folder, there with its list of boarding points)
        let mut all: Vec<&str> = region::ALL.iter().flat_map(|r| r.feeds.iter().map(|f| f.path).chain(r.registries.iter().filter(|s| s.format != "atlas").map(|s| s.path)).chain(r.colours.iter().map(|c| c.path).filter(|p| !p.is_empty()))).collect();
        all.push("raw/atlas/traffic-point.csv");
        let d = data("all", &all);
        for list in ["ch", "de", "at", "de,at", "at,de", "ch,de,at", "at,de,ch"] {
            let regions = region::parse(list).unwrap();
            let (inputs, missing) = feed_inputs(&d, &regions, 300).unwrap();
            let want: Vec<&str> = regions.iter().flat_map(|r| r.feeds.iter().map(|f| f.id)).collect();
            assert_eq!(inputs.iter().map(|i| i.id.as_str()).collect::<Vec<_>>(), want, "{list}");
            assert!(missing.is_empty(), "{list}: {missing:?}");
            for i in &inputs {
                let (r, src) = region::of_feed(&i.id).unwrap();
                assert_eq!(Some(i.kind), FeedKind::of_format(src.format));
                let reg = i.registry.as_ref().unwrap_or_else(|| panic!("{list}: {} has no registry", i.id));
                assert!(r.registries.iter().any(|s| d.join(s.path) == *reg), "{list}: {}", i.id);
                let lists: Vec<&str> = r.colours.iter().filter(|c| c.feed == i.id).map(|c| c.id).collect();
                assert_eq!(i.colours.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(), lists, "{list}: {}", i.id);
            }
        }
        let _ = std::fs::remove_dir_all(&d);
    }

    /// A required feed must be there; an optional one may be missing, said; and at least one must be there. Austria's
    /// feeds are all optional: a partial set builds alone as with others.
    #[test]
    fn required_and_optional_feeds() {
        let one_at = region::AT.feeds[3].path;
        let d = data("partial", &[one_at]);
        for list in ["at", "de,at", "ch,at"] {
            let regions = region::parse(list).unwrap();
            let got = feed_inputs(&d, &regions, 300);
            if list == "at" {
                let (inputs, missing) = got.unwrap();
                assert_eq!(inputs.iter().map(|i| i.id.as_str()).collect::<Vec<_>>(), [region::AT.feeds[3].id]);
                assert!(missing.iter().any(|m| m.starts_with("feeds ")) && missing.iter().any(|m| m.starts_with("registry mvo-stops")), "{missing:?}");
            } else {
                // Germany's feed and Switzerland's are required: their absence is the error, not Austria's
                let err = got.unwrap_err().to_string();
                assert!(err.contains(if list.starts_with("de") { "delfi" } else { "raw/gtfs/gtfs.zip" }), "{list}: {err}");
            }
        }
        let empty = data("empty", &[]);
        assert!(feed_inputs(&empty, &region::parse("at").unwrap(), 300).unwrap_err().to_string().contains("no timetable feed"));
        let _ = std::fs::remove_dir_all(&d);
        let _ = std::fs::remove_dir_all(&empty);
    }
}
