//! Austria. The sources are those of docs/dach/data-sources.md; each list is its stream's to fill and to change
//! (docs/dach/contracts.md): a line here is where a file is expected, not a promise that a step reads it yet.
//!
//! The national timetable (Mobilitätsverbünde Österreich) needs an account: its files are the host's to put under
//! `raw/at/gtfs/` (docs/dach/plan.md, 12); stream A adds their lines.

use super::{feature, FeedSource, Region, Source};

pub static AT: Region = Region {
    id: "at",
    name: "Austria",
    countries: &["at"],
    bounds: [9.5, 46.3, 17.2, 49.1],
    // stream A
    feeds: &[
        FeedSource { id: "oebb", name: "ÖBB", path: "raw/at/gtfs/oebb.zip", countries: &["at"], timezone: "Europe/Vienna", credit: "Timetable: ÖBB (CC BY 4.0)" },
        FeedSource { id: "wl", name: "Wiener Linien", path: "raw/at/gtfs/wienerlinien.zip", countries: &[], timezone: "Europe/Vienna", credit: "Timetable: Wiener Linien (CC BY 4.0)" },
    ],
    // platforms come with the feeds; OpenStreetMap's `ref:IFOPT` fills in (docs/dach/plan.md, 4)
    registries: &[],
    // stream C: no open live data for Austria
    live: &[],
    // stream D
    extracts: &[Source { id: "osm", path: "raw/at/osm", format: "pbf", credit: "" }],
    // stream F
    registers: &[Source { id: "bev", path: "raw/at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip", format: "at-bev", credit: "Addresses: © BEV (CC BY 4.0)" }],
    // Mapterhorn's Terrarium tiles, as Germany's (kante_elevation::step)
    terrain: &[Source { id: "mapterhorn", path: "raw/at/dem/URL", format: "pmtiles-terrarium-url", credit: "Heights: Mapterhorn, from BEV's and the states' terrain models (CC BY 4.0)" }],
    search: &[Source { id: "pictures", path: "raw/at/search/pictures.tsv", format: "wikidata-pictures", credit: "" }],
    // no live data, no coach order, no occupancy, no fare for a journey (docs/dach/plan.md, 12)
    features: &[feature::PLATFORMS, feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH],
    credits: &["Walking network: © OpenStreetMap contributors (ODbL)"],
};
