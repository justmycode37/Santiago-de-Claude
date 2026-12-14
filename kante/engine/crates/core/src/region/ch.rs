//! Switzerland and Liechtenstein: the paths every host has had its data at (`kante-server`'s `manifest.rs` names the
//! same ones, and a test there holds the two together). Not under `raw/ch/`: nothing is moved.

use super::{feature, FeedSource, LiveSource, PollLimits, Region, SearchPolicy, Source, Territory};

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
        // (its transfers.txt states them all)
        infer_continuations: false,
    }],
    registries: &[Source { id: "atlas", path: "raw/atlas", format: "atlas", credit: "" }],
    // (each source states its address, key variables and polling limits; the key values are the host's)
    live: &[
        LiveSource {
            id: "siri-et",
            feed: "ch",
            format: "siri-et",
            url: "https://api.opentransportdata.swiss/la/siri-et",
            credit: "",
            key: &[("KANTE_OTD_KEY", "siri-et")],
            // 2 requests a minute and 3,000 a day: one a minute (1,440 a day) leaves room for restarts and retries
            poll: PollLimits { interval_s: 60, min_interval_s: 30, per_day: 3000 },
            check_version: false,
            replay_env: "KANTE_RT_FILE",
            url_env: "",
            off_env: "",
        },
        LiveSource {
            id: "gtfs-rt",
            feed: "ch",
            format: "gtfs-rt",
            url: "https://api.opentransportdata.swiss/la/gtfs-rt",
            credit: "",
            key: &[("KANTE_OTD_GTFS_RT_KEY", "gtfs-rt"), ("KANTE_OTD_KEY", "siri-et")],
            // regenerated every 30 s; 32 s keeps to both documented limits
            poll: PollLimits { interval_s: 32, min_interval_s: 30, per_day: 2800 },
            check_version: true,
            replay_env: "KANTE_RT_GTFS_FILE",
            url_env: "",
            off_env: "",
        },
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
