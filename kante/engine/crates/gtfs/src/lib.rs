//! kante-gtfs — GTFS feeds and country stop registries turned into one routing-ready [`kante_core::Timetable`]
//! ([`import_feeds`], [`feed_inputs`], [`FeedKind`]). Multi-feed join rules: `kante/docs/JOIN.md` (`ifopt`,
//! `registry`, `join`); the first feed keeps its single-feed indices and ids.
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
//! are only counted (see [`ImportReport`]). Type 1 rows become `guarantees` (kante/docs/JOIN.md);
//! infrastructure track change times (`infra`) override feed times where trains call at both.
//! **Line colours.** A line keeps its feed's `route_color`, else its region's lists (`colours.rs`; docs/line-colours.md).
//!
//! **Station weight.** Mode-weighted departures per day averaged over the
//! feed (rail 10, rack rail 5, metro 4, boat 3, tram and funicular 2,
//! everything else 1, on-demand 0.5), at least 1 for any station with a
//! boardable departure.

mod atlas;
mod csv;
mod import;
mod patterns;
mod report;
mod stop_times;
mod verify;
mod zipio;
mod colours; mod ifopt; mod infra; mod join; mod numbers; mod registry; mod runs;

use std::path::{Path, PathBuf};

pub use import::Imported;
pub use join::report::{FeedLine, InlandLine, JoinReport, Limits, Unjoined, LIMITS};
pub use numbers::{apply as station_numbers, number_sources, NumberSource, NumbersReport};
pub use report::ImportReport;
pub use verify::verify;

/// How a feed names its stops: Swiss parents + atlas SLOIDs (`original_stop_id`), or DHID/IFOPT ids (DELFI, Austria).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FeedKind { Swiss, Ifopt }

impl FeedKind {
    /// Importer for a `region::FeedSource::format` ("gtfs-sloid" or "gtfs-ifopt").
    pub fn of_format(format: &str) -> Option<FeedKind> {
        match format { "gtfs-sloid" => Some(Self::Swiss), "gtfs-ifopt" => Some(Self::Ifopt), _ => None }
    }
    /// Station registry formats (`region::Source::format`) read for this feed kind (including [`infra::FORMAT`]).
    fn registries(self) -> &'static [&'static str] {
        match self { Self::Swiss => &["atlas"], Self::Ifopt => &["zhv", "mvo-stops", infra::FORMAT] }
    }
}

/// One timetable feed to import (`kante_core::Feed` metadata + zip, registries, colour lists, headway floor, continuation inference).
#[derive(Clone, Debug)]
pub struct FeedInput {
    pub id: String, pub name: String, pub countries: Vec<String>, pub timezone: String, pub credit: String,
    pub zip: PathBuf, pub kind: FeedKind, pub registries: Vec<RegistryInput>,
    pub min_headway_s: u32, pub infer_continuations: bool, pub colours: Vec<ColourInput>,
}

/// A station registry (`region::Source` of `registries`) or line-colour list (`region::ColourSource`, `colours.rs`).
#[derive(Clone, Debug)]
pub struct RegistryInput { pub id: String, pub format: String, pub path: PathBuf }
#[derive(Clone, Debug)]
pub struct ColourInput { pub id: String, pub format: String, pub path: PathBuf }

impl FeedInput {
    /// Feed `source` from the region table with file `zip` and no registries/colours yet.
    pub fn of(source: &kante_core::region::FeedSource, zip: PathBuf, min_headway_s: u32) -> anyhow::Result<FeedInput> {
        let Some(kind) = FeedKind::of_format(source.format) else { anyhow::bail!("feed {}: no importer reads the format {:?}", source.id, source.format) };
        Ok(FeedInput {
            id: source.id.into(), name: source.name.into(), countries: source.countries.iter().map(|c| (*c).into()).collect(),
            timezone: source.timezone.into(), credit: source.credit.into(), zip, kind,
            registries: Vec::new(), min_headway_s, infer_continuations: source.infer_continuations, colours: Vec::new(),
        })
    }
}

/// Imports `inputs` into one timetable in order (first as-is, later joined: `kante/docs/JOIN.md`); `today` flags expired feeds.
pub fn import_feeds(inputs: &[FeedInput], today: Option<kante_core::time::Date>) -> anyhow::Result<Imported> { import::run_feeds(inputs, today) }

/// Resolves `regions`' feeds, registries, and colour lists under `data` (errors on missing required feed or zero feeds; reports optional absences).
pub fn feed_inputs(data: &Path, regions: &[&kante_core::region::Region], min_headway_s: u32) -> anyhow::Result<(Vec<FeedInput>, Vec<String>)> {
    let (mut inputs, mut missing) = (Vec::new(), Vec::new());
    for region in regions {
        let mut absent = Vec::new();
        for source in region.feeds {
            let mut input = FeedInput::of(source, data.join(source.path), min_headway_s)?;
            if !input.zip.exists() {
                if source.required { anyhow::bail!("feed {} ({}): no file {} (the timetable of {} is not made without it)", source.id, source.name, input.zip.display(), region.name); }
                absent.push(source.id);
                continue;
            }
            for listed in region.registries.iter().filter(|s| input.kind.registries().contains(&s.format)) {
                let path = data.join(listed.path);
                // atlas exports are a directory containing traffic-point.csv
                if if listed.format == "atlas" { path.join("traffic-point.csv").exists() } else { path.exists() } {
                    input.registries.push(RegistryInput { id: listed.id.into(), format: listed.format.into(), path });
                } else {
                    let without = if listed.format == infra::FORMAT { "the feeds' own tracks and change times stay" } else { "its stops keep the feed's positions" };
                    let note = format!("registry {} ({}): not at {}; {without}", listed.id, region.id, listed.path);
                    if !missing.contains(&note) { missing.push(note); }
                }
            }
            for c in region.colours.iter().filter(|c| c.feed == source.id) {
                let path = data.join(c.path);
                if path.exists() { input.colours.push(ColourInput { id: c.id.into(), format: c.format.into(), path }); }
                else { missing.push(format!("line colours {} ({}): not at {}; its lines keep the feed's colours", c.id, region.id, c.path)); }
            }
            inputs.push(input);
        }
        // one summary line per region when multiple optional feeds (e.g. Austria's nine) are absent
        match absent.as_slice() {
            [] => {}
            [id] => {
                let s = region.feeds.iter().find(|s| s.id == *id).expect("of this table");
                missing.push(format!("feed {} ({}): no file {}; the timetable is made without it", s.id, s.name, s.path));
            }
            ids => missing.push(format!("feeds {} ({}): their files are not there; the timetable is made without them", ids.join(", "), region.name)),
        }
    }
    if inputs.is_empty() { anyhow::bail!("no timetable feed of {} is under {}", regions.iter().map(|r| r.name).collect::<Vec<_>>().join(", "), data.display()); }
    Ok((inputs, missing))
}

/// Where the feed's stops are (every row of `stops.txt` with a coordinate), without importing the rest: what
/// `kante clip` cuts the map of the countries around round.
pub fn stop_positions(gtfs_zip: &Path) -> anyhow::Result<Vec<kante_core::LatLon>> {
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
pub(crate) mod testutil {
    use std::path::{Path, PathBuf};
    /// Temporary test directory removed automatically on drop.
    pub(crate) struct TempDir(pub PathBuf);
    impl TempDir {
        pub fn new(tag: &str) -> Self {
            let d = std::env::temp_dir().join(format!("kante-gtfs-{tag}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&d);
            std::fs::create_dir_all(&d).unwrap();
            Self(d)
        }
        pub fn write(&self, rel: &str, bytes: impl AsRef<[u8]>) -> PathBuf {
            let p = self.0.join(rel);
            if let Some(parent) = p.parent() { std::fs::create_dir_all(parent).unwrap(); }
            std::fs::write(&p, bytes).unwrap();
            p
        }
        pub fn path(&self) -> &Path { &self.0 }
    }
    impl Drop for TempDir { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_core::region;
    fn data(tag: &str, paths: &[&str]) -> testutil::TempDir { let d = testutil::TempDir::new(tag); for p in paths { d.write(p, b""); } d }

    /// Full selection preserves table order and attaches each feed's own registries and colour lists; required vs optional feeds.
    #[test]
    fn selection_and_required_optional_feeds() {
        let mut all: Vec<&str> = region::ALL.iter().flat_map(|r| r.feeds.iter().map(|f| f.path).chain(r.registries.iter().filter(|s| s.format != "atlas").map(|s| s.path)).chain(r.colours.iter().map(|c| c.path))).collect();
        all.push("raw/atlas/traffic-point.csv");
        let d = data("all", &all);
        for list in ["ch", "de", "at", "de,at", "at,de", "ch,de,at", "at,de,ch"] {
            let regions = region::parse(list).unwrap();
            let (inputs, missing) = feed_inputs(d.path(), &regions, 300).unwrap();
            assert_eq!(inputs.iter().map(|i| i.id.as_str()).collect::<Vec<_>>(), regions.iter().flat_map(|r| r.feeds.iter().map(|f| f.id)).collect::<Vec<_>>(), "{list}");
            assert!(missing.is_empty(), "{list}: {missing:?}");
            for i in &inputs {
                let (r, src) = region::of_feed(&i.id).unwrap();
                let want: Vec<_> = r.registries.iter().filter(|s| i.kind.registries().contains(&s.format)).map(|s| d.path().join(s.path)).collect();
                assert!(!want.is_empty() && Some(i.kind) == FeedKind::of_format(src.format), "{list}: {}", i.id);
                assert_eq!(i.registries.iter().map(|g| g.path.clone()).collect::<Vec<_>>(), want, "{list}: {}", i.id);
                assert_eq!(i.colours.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(), r.colours.iter().filter(|c| c.feed == i.id).map(|c| c.id).collect::<Vec<_>>(), "{list}: {}", i.id);
            }
        }
        let d2 = data("partial", &[region::AT.feeds[3].path]);
        let (inputs, missing) = feed_inputs(d2.path(), &region::parse("at").unwrap(), 300).unwrap();
        assert_eq!(inputs.iter().map(|i| i.id.as_str()).collect::<Vec<_>>(), [region::AT.feeds[3].id]);
        assert!(missing.iter().any(|m| m.starts_with("feeds ")) && missing.iter().any(|m| m.starts_with("registry mvo-stops")), "{missing:?}");
        for (list, needle) in [("de,at", "delfi"), ("ch,at", "raw/gtfs/gtfs.zip")] {
            let err = feed_inputs(d2.path(), &region::parse(list).unwrap(), 300).unwrap_err().to_string();
            assert!(err.contains(needle), "{list}: {err}");
        }
        assert!(feed_inputs(data("empty", &[]).path(), &region::parse("at").unwrap(), 300).unwrap_err().to_string().contains("no timetable feed"));
    }
}
