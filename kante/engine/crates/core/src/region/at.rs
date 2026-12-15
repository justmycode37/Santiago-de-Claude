//! Austria. The sources are in docs/regions.md.
//!
//! The national timetable (Mobilitätsverbünde Österreich) needs an account that has accepted its data licence: its
//! files are the host's to put under `raw/at/gtfs/` (scripts/fetch/at.sh fetches them), and none of them is required:
//! the timetable is made from those that are there.

use super::{feature, ColourSource, FeedSource, Region, SearchPolicy, Source};

/// As the terms of use ask ("Datenquelle: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at", read
/// on 14 December 2026 at the address the catalogue gives for every data set).
const MVO: &str = "Timetable: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at";

const fn mvo(id: &'static str, name: &'static str, path: &'static str) -> FeedSource {
    FeedSource { id, name, path, format: "gtfs-ifopt", required: false, countries: &["at"], timezone: "Europe/Vienna", credit: MVO, infer_continuations: true }
}

pub static AT: Region = Region {
    id: "at",
    name: "Austria",
    countries: &["at"],
    bounds: [9.5, 46.3, 17.2, 49.1],
    // The national sets, and nothing beside them (imported on 14 December 2026, kante/docs/JOIN.md, "Austria's national feeds"): the railways'
    // trains first (ÖBB, WESTbahn, Raaberbahn, Montafonerbahn), then the nine associations' buses, trams and local
    // railways. No set repeats another's trains. ÖBB's own file and Wiener Linien's own are not read for their
    // journeys: those are in the rail set and in the Eastern Region's (the same quays at the same places).
    feeds: &[
        mvo("mvo-rail", "Mobilitätsverbünde Österreich, railways", "raw/at/gtfs/mvo-rail.zip"),
        mvo("mvo-vor", "Verkehrsverbund Ost-Region", "raw/at/gtfs/mvo-vor.zip"),
        mvo("mvo-stmk", "Verkehrsverbund Steiermark", "raw/at/gtfs/mvo-stmk.zip"),
        mvo("mvo-sbg", "Salzburg Verkehr", "raw/at/gtfs/mvo-sbg.zip"),
        mvo("mvo-ktn", "Kärntner Linien", "raw/at/gtfs/mvo-ktn.zip"),
        mvo("mvo-ooe", "Oberösterreichischer Verkehrsverbund", "raw/at/gtfs/mvo-ooe.zip"),
        mvo("mvo-tirol", "Verkehrsverbund Tirol", "raw/at/gtfs/mvo-tirol.zip"),
        mvo("mvo-vbg", "Verkehrsverbund Vorarlberg", "raw/at/gtfs/mvo-vbg.zip"),
        mvo("mvo-linz", "Linz AG Linien", "raw/at/gtfs/mvo-linz.zip"),
    ],
    // The Eastern Region's set colours few of Vienna's lines; Wiener Linien's own file colours them all (its
    // routes.txt, by operator and line: docs/regions.md, "Austria")
    colours: &[ColourSource {
        id: "wienerlinien",
        feed: "mvo-vor",
        path: "raw/at/colours/wienerlinien.zip",
        format: "gtfs-routes",
        credit: "Line colours of Vienna: Wiener Linien (CC BY 4.0)",
    }],
    // The national stop register (the account's, as the feeds): a station's locality, and which stations have
    // tracks. The quays and their places come with the feeds, which are made from it (`kante_gtfs`'s registry).
    // Then the stations' railway numbers (EVA), in this order, the first that has a station's number giving it
    // (kante_gtfs's `numbers`): the register's own (`extids_obb`, where it is one), then Wikidata's IBNR (P954, CC0:
    // no credit asked) for the stations it leaves, matched by place and name.
    registries: &[
        Source { id: "mvo-stops", path: "raw/at/registry/mvo-stops.csv.zip", format: "mvo-stops", required: false, credit: "Stops: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at" },
        Source { id: "ibnr", path: "raw/at/registry/ibnr.tsv", format: "wikidata-ibnr", required: false, credit: "" },
    ],
    // no open live data for Austria
    live: &[],
    // Geofabrik's extract of Austria, whole (scripts/fetch/at.sh fetches it)
    extracts: &[Source { id: "osm", path: "raw/at/osm/austria-latest.osm.pbf", format: "pbf", required: false, credit: "" }],
    registers: &[Source { id: "bev", path: "raw/at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip", format: "at-bev", required: false, credit: "Addresses: © BEV (CC BY 4.0)" }],
    // Mapterhorn's Terrarium tiles, as Germany's (kante_elevation::step)
    terrain: &[Source { id: "mapterhorn", path: "raw/at/dem/URL", format: "pmtiles-terrarium-url", required: false, credit: "Heights: Mapterhorn, from BEV's and the states' terrain models (CC BY 4.0)" }],
    search_policy: SearchPolicy {
        streets_by_postcode: true,
        house_merge_m: 50.,
        map_number_spelling: true,
        unnamed_services: true,
        postcode_digits: Some(4),
        ..SearchPolicy::DEFAULT
    },
    search: &[Source { id: "pictures", path: "raw/at/search/pictures.tsv", format: "wikidata-pictures", required: false, credit: "" }],
    // the states' public and school holidays (`at/`; scripts/fetch/at.sh)
    calendar: &[Source { id: "openholidays", path: "raw/at/calendar/openholidays", format: "openholidays", required: false, credit: super::HOLIDAYS_CREDIT }],
    fares: &[],
    occupancy: &[],
    fare_networks: &[],
    // no live data, no coach order, no occupancy, no fare for a journey (docs/regions.md, "What each region has")
    inland: None,
    features: &[feature::PLATFORMS, feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH],
    credits: &["Walking network: © OpenStreetMap contributors (ODbL)"],
};
