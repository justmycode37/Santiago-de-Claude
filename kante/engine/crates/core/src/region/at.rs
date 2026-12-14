//! Austria. The sources are those of docs/dach/data-sources.md; each list is its stream's to fill and to change
//! (docs/dach/contracts.md): a line here is where a file is expected, not a promise that a step reads it yet.
//!
//! The national timetable (Mobilitätsverbünde Österreich) needs an account: its files are the host's to put under
//! `raw/at/gtfs/` (docs/dach/plan.md, 12); stream A adds their lines.

use super::{feature, FeedSource, Region, Source};

const MVO: &str = "Timetable: Data source: Mobilitätsverbünde Österreich OG";

pub static AT: Region = Region {
    id: "at",
    name: "Austria",
    countries: &["at"],
    bounds: [9.5, 46.3, 17.2, 49.1],
    // stream A
    // A feed whose file is not there is left out (`kante_gtfs::feed_inputs`). The `mvo-` ones are the national
    // feeds behind the account (scripts/fetch/at.sh fetches them when the host has one): the railways' trains
    // first, so that where both are loaded the file of this week wins over ÖBB's of the year; then the
    // associations' buses and trams. They have never been imported: there was no account when these lines were
    // written (docs/dach/join.md says what to look at when there is).
    feeds: &[
        FeedSource { id: "mvo-rail", name: "Mobilitätsverbünde Österreich, railways", path: "raw/at/gtfs/mvo-rail.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
        FeedSource { id: "oebb", name: "ÖBB", path: "raw/at/gtfs/oebb.zip", countries: &["at"], timezone: "Europe/Vienna", credit: "Timetable: ÖBB (CC BY 4.0)" },
        FeedSource { id: "wl", name: "Wiener Linien", path: "raw/at/gtfs/wienerlinien.zip", countries: &[], timezone: "Europe/Vienna", credit: "Timetable: Wiener Linien (CC BY 4.0)" },
        FeedSource { id: "mvo-vor", name: "Verkehrsverbund Ost-Region", path: "raw/at/gtfs/mvo-vor.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
        FeedSource { id: "mvo-stmk", name: "Verkehrsverbund Steiermark", path: "raw/at/gtfs/mvo-stmk.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
        FeedSource { id: "mvo-sbg", name: "Salzburg Verkehr", path: "raw/at/gtfs/mvo-sbg.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
        FeedSource { id: "mvo-ktn", name: "Kärntner Linien", path: "raw/at/gtfs/mvo-ktn.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
        FeedSource { id: "mvo-ooe", name: "Oberösterreichischer Verkehrsverbund", path: "raw/at/gtfs/mvo-ooe.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
        FeedSource { id: "mvo-tirol", name: "Verkehrsverbund Tirol", path: "raw/at/gtfs/mvo-tirol.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
        FeedSource { id: "mvo-vbg", name: "Verkehrsverbund Vorarlberg", path: "raw/at/gtfs/mvo-vbg.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
        FeedSource { id: "mvo-linz", name: "Linz AG Linien", path: "raw/at/gtfs/mvo-linz.zip", countries: &["at"], timezone: "Europe/Vienna", credit: MVO },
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
