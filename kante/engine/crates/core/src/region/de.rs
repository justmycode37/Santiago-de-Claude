//! Germany. The sources are those of docs/dach/data-sources.md; each list is its stream's to fill and to change
//! (docs/dach/contracts.md): a line here is where a file is expected, not a promise that a step reads it yet.

use super::{feature, FeedSource, LiveSource, Region, Source};

pub static DE: Region = Region {
    id: "de",
    name: "Germany",
    countries: &["de"],
    bounds: [5.8, 47.2, 15.1, 55.1],
    // stream A
    feeds: &[FeedSource {
        id: "delfi",
        name: "DELFI e.V.",
        path: "raw/de/gtfs/delfi.zip",
        countries: &["de"],
        timezone: "Europe/Berlin",
        credit: "Timetable: DELFI e.V. (CC BY 4.0)",
        unless: "",
    }],
    registries: &[Source { id: "zhv", path: "raw/de/registry/zhv.zip", format: "zhv", credit: "Stops and platforms: zHV, DELFI e.V. (CC BY 4.0)" }],
    // stream C
    live: &[LiveSource { id: "delfi-rt", feed: "delfi", format: "gtfs-rt", url: "https://germany.motis-project.org/gtfsrt", credit: "Real-time data: DELFI e.V. (CC BY-SA 4.0)" }],
    // stream D: a folder of Geofabrik extracts (the states, or parts of them), read as its files
    extracts: &[Source { id: "osm", path: "raw/de/osm", format: "pbf", credit: "" }],
    // stream F: a folder of the states' house coordinates, a zip a state named by its code (bb, be, bw, hb, he, hh,
    // mv, nw, rp, sh, sl, sn, st; kante_link::register_de, scripts/fetch/de.sh). Bavaria, Lower Saxony and Thuringia
    // publish none: OpenStreetMap's doors and addresses there (docs/dach/data-sources.md, 5). North Rhine-Westphalia's
    // and Berlin's are dl-de/zero-2-0 and Hesse's free of licence; the others ask to be named.
    registers: &[Source {
        id: "hauskoordinaten",
        path: "raw/de/register",
        format: "de-register",
        credit: "Addresses: © GeoBasis-DE / LGL BW, LVermGeo RP, GeoSN, LVermGeo LSA, LGV HH, GeoInformation Bremen, LAiV MV, LVermGeo SH, LGB, LVGL (dl-de/by-2-0, CC BY 4.0)",
    }],
    // Mapterhorn's Terrarium tiles: the file holds the archive's URL; the heights the walks read are kept beside it
    // (terrain.bin; kante_elevation::step)
    terrain: &[Source { id: "mapterhorn", path: "raw/de/dem/URL", format: "pmtiles-terrarium-url", credit: "Heights: Mapterhorn, from the states' terrain models (© GeoBasis-DE)" }],
    search: &[Source { id: "pictures", path: "raw/de/search/pictures.tsv", format: "wikidata-pictures", credit: "" }],
    // no coach order, no occupancy, no fare for a journey (docs/dach/plan.md, 12)
    features: &[feature::LIVE, feature::PLATFORMS, feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH],
    credits: &["Walking network: © OpenStreetMap contributors (ODbL)"],
};
