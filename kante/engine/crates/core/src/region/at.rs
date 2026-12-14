//! Austria. The sources are those of docs/dach/data-sources.md; each list is its stream's to fill and to change
//! (docs/dach/contracts.md): a line here is where a file is expected, not a promise that a step reads it yet.
//!
//! The national timetable (Mobilitätsverbünde Österreich) needs an account that has accepted its data licence: its
//! files are the host's to put under `raw/at/gtfs/` (docs/dach/plan.md, 12; scripts/fetch/at.sh fetches them).

use super::{feature, FeedSource, Region, Source};

/// As the terms of use ask ("Datenquelle: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at", read
/// on 14 December 2026 at the address the catalogue gives for every data set).
const MVO: &str = "Timetable: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at";

const fn mvo(id: &'static str, name: &'static str, path: &'static str) -> FeedSource {
    FeedSource { id, name, path, countries: &["at"], timezone: "Europe/Vienna", credit: MVO, unless: "" }
}

pub static AT: Region = Region {
    id: "at",
    name: "Austria",
    countries: &["at"],
    bounds: [9.5, 46.3, 17.2, 49.1],
    // stream A
    // A feed whose file is not there is left out (`kante_gtfs::feed_inputs`). The `mvo-` ones are the national
    // sets (imported on 14 December 2026, docs/dach/join.md): the railways' trains first (ÖBB, WESTbahn,
    // Raaberbahn, Montafonerbahn), then the nine associations' buses, trams and local railways. No set repeats
    // another's trains. A host without the account has what is open: ÖBB's file of the year and Wiener Linien's
    // own; each is left out where the national set with its journeys is there (`unless`): ÖBB's trains are the
    // rail set's, and Wiener Linien's 141,490 trips are in the Eastern Region's, with the same quays at the same
    // places and, there only, the signs of 374 platforms, the floors and the ways inside the stations.
    feeds: &[
        mvo("mvo-rail", "Mobilitätsverbünde Österreich, railways", "raw/at/gtfs/mvo-rail.zip"),
        FeedSource { id: "oebb", name: "ÖBB", path: "raw/at/gtfs/oebb.zip", countries: &["at"], timezone: "Europe/Vienna", credit: "Timetable: ÖBB (CC BY 4.0)", unless: "mvo-rail" },
        FeedSource { id: "wl", name: "Wiener Linien", path: "raw/at/gtfs/wienerlinien.zip", countries: &[], timezone: "Europe/Vienna", credit: "Timetable: Wiener Linien (CC BY 4.0)", unless: "mvo-vor" },
        mvo("mvo-vor", "Verkehrsverbund Ost-Region", "raw/at/gtfs/mvo-vor.zip"),
        mvo("mvo-stmk", "Verkehrsverbund Steiermark", "raw/at/gtfs/mvo-stmk.zip"),
        mvo("mvo-sbg", "Salzburg Verkehr", "raw/at/gtfs/mvo-sbg.zip"),
        mvo("mvo-ktn", "Kärntner Linien", "raw/at/gtfs/mvo-ktn.zip"),
        mvo("mvo-ooe", "Oberösterreichischer Verkehrsverbund", "raw/at/gtfs/mvo-ooe.zip"),
        mvo("mvo-tirol", "Verkehrsverbund Tirol", "raw/at/gtfs/mvo-tirol.zip"),
        mvo("mvo-vbg", "Verkehrsverbund Vorarlberg", "raw/at/gtfs/mvo-vbg.zip"),
        mvo("mvo-linz", "Linz AG Linien", "raw/at/gtfs/mvo-linz.zip"),
    ],
    // The national stop register (the account's, as the feeds): a station's locality, and which stations have
    // tracks. The quays and their places come with the feeds, which are made from it (`kante_gtfs`'s registry).
    registries: &[Source { id: "mvo-stops", path: "raw/at/registry/mvo-stops.csv.zip", format: "mvo-stops", credit: "Stops: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at" }],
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
