//! Switzerland and Liechtenstein: the paths every host has had its data at (`kante-server`'s `manifest.rs` names the
//! same ones, and a test there holds the two together). Not under `raw/ch/`: nothing is moved.

use super::{feature, FeedSource, LiveSource, Region, SearchPolicy, Source, Territory};

/// The ground of Switzerland and of Liechtenstein: swisstopo's swissBOUNDARIES3D, edition 2026-01, every vertex
/// (`kante/scripts/territory.py` wrote the file).
static TERRITORY: Territory = Territory::new(include_bytes!("ch.territory"));

pub static CH: Region = Region {
    id: "ch",
    name: "Switzerland and Liechtenstein",
    countries: &["ch", "li"],
    // (the app's box of old, src/map-start.ts)
    bounds: [5.7, 45.6, 10.7, 48.0],
    feeds: &[FeedSource {
        id: "ch",
        name: "opentransportdata.swiss",
        path: "raw/gtfs/gtfs.zip",
        countries: &["ch", "li"],
        timezone: "Europe/Zurich",
        credit: "Timetable and real-time data: opentransportdata.swiss",
    }],
    registries: &[Source { id: "atlas", path: "raw/atlas", format: "atlas", credit: "" }],
    // (kante-rt's fetch.rs holds the addresses and the limits; the keys are the host's)
    live: &[
        LiveSource { id: "siri-et", feed: "ch", format: "siri-et", url: "https://api.opentransportdata.swiss/la/siri-et", credit: "" },
        LiveSource { id: "gtfs-rt", feed: "ch", format: "gtfs-rt", url: "https://api.opentransportdata.swiss/la/gtfs-rt", credit: "" },
    ],
    extracts: &[
        Source { id: "switzerland", path: "raw/osm/switzerland-latest.osm.pbf", format: "pbf", credit: "" },
        Source { id: "liechtenstein", path: "raw/osm/liechtenstein-latest.osm.pbf", format: "pbf", credit: "" },
        // the countries around, cut round the timetable's stops by `kante clip`: a folder
        Source { id: "border", path: "raw/osm/border", format: "pbf-cuts", credit: "" },
    ],
    registers: &[Source { id: "gwr", path: "raw/register/adr.csv.zip", format: "ch-register", credit: "" }],
    terrain: &[
        Source { id: "swissaltiregio", path: "raw/dem/swissaltiregio.tif", format: "cog-lv95", credit: "" },
        Source { id: "swissaltiregio-url", path: "raw/dem/URL", format: "cog-lv95-url", credit: "" },
    ],
    search_policy: SearchPolicy {
        allow_register_failure: true,
        ..SearchPolicy::DEFAULT
    },
    search: &[
        Source { id: "localities", path: "raw/localities/plz.csv.zip", format: "ch-localities", credit: "" },
        Source { id: "names", path: "raw/names/swissnames3d.csv.zip", format: "swissnames3d", credit: "" },
        Source { id: "pictures", path: "raw/wikidata/pictures.tsv", format: "wikidata-pictures", credit: "" },
    ],
    inland: Some(&TERRITORY),
    features: &[
        feature::LIVE,
        feature::PLATFORMS,
        feature::FORMATION,
        feature::OCCUPANCY,
        feature::FARE,
        feature::WALK,
        feature::ADDRESSES,
        feature::HILLS,
        feature::SEARCH,
    ],
    // (the engine's attribution of old, word for word: kante-server's api.rs)
    credits: &["Timetable and real-time data: opentransportdata.swiss", "Walking network: © OpenStreetMap contributors (ODbL)", "Base map and heights: © swisstopo"],
};
