//! Switzerland and Liechtenstein. Its inputs are straight under `raw/`, where hosts have had them, not under
//! `raw/ch/`. ATLAS, the building address register, the LV95 terrain model, the occupancy forecast and the coach
//! order are Switzerland's own formats and services: its lines say so by their `format` and its `features`.

use super::{feature, ColourSource, FareNetwork, FeedSource, LiveSource, PollLimits, Pricing, Region, SearchPolicy, Source, Territory};

/// The ground of Switzerland and of Liechtenstein: swisstopo's swissBOUNDARIES3D, edition 2026-01, every vertex
/// (`kante/scripts/territory.py` wrote the file).
static TERRITORY: Territory = Territory::new(include_bytes!("ch.territory"));

pub static CH: Region = Region {
    id: "ch",
    name: "Switzerland and Liechtenstein",
    countries: &["ch", "li"],
    bounds: [5.7, 45.6, 10.7, 48.0],
    feeds: &[FeedSource {
        id: "ch",
        name: "opentransportdata.swiss",
        path: "raw/gtfs/gtfs.zip",
        format: "gtfs-sloid",
        required: true,
        countries: &["ch", "li"],
        timezone: "Europe/Zurich",
        credit: "Timetable and real-time data: opentransportdata.swiss",
        // (its transfers.txt states them all)
        infer_continuations: false,
    }],
    // the colours its lines are known by: the operators' own, else OpenStreetMap's (tools/build-line-colors.mts
    // writes the list, tools/line-colors.tsv; scripts/fetch-data.sh puts it here; docs/line-colours.md). The feed
    // colours none of its lines.
    colours: &[ColourSource { id: "ch-lines", feed: "ch", path: "raw/colours/ch-lines.tsv", format: "kante-colours", credit: "" }],
    registries: &[Source { id: "atlas", path: "raw/atlas", format: "atlas", required: false, credit: "" }],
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
        Source { id: "switzerland", path: "raw/osm/switzerland-latest.osm.pbf", format: "pbf", required: false, credit: "" },
        Source { id: "liechtenstein", path: "raw/osm/liechtenstein-latest.osm.pbf", format: "pbf", required: false, credit: "" },
        // the countries around, cut round the timetable's stops by `kante clip`: a folder
        Source { id: "border", path: "raw/osm/border", format: "pbf-cuts", required: false, credit: "" },
    ],
    registers: &[Source { id: "gwr", path: "raw/register/adr.csv.zip", format: "ch-register", required: true, credit: "" }],
    terrain: &[
        Source { id: "swissaltiregio", path: "raw/dem/swissaltiregio.tif", format: "cog-lv95", required: false, credit: "" },
        Source { id: "swissaltiregio-url", path: "raw/dem/URL", format: "cog-lv95-url", required: false, credit: "" },
    ],
    search_policy: SearchPolicy {
        allow_register_failure: true,
        ..SearchPolicy::DEFAULT
    },
    search: &[
        Source { id: "localities", path: "raw/localities/plz.csv.zip", format: "ch-localities", required: false, credit: "" },
        Source { id: "names", path: "raw/names/swissnames3d.csv.zip", format: "swissnames3d", required: false, credit: "" },
        Source { id: "pictures", path: "raw/wikidata/pictures.tsv", format: "wikidata-pictures", required: false, credit: "" },
    ],
    // the cantons' and Liechtenstein's public and school holidays (`ch/`, `li/`; scripts/fetch-data.sh)
    calendar: &[Source { id: "openholidays", path: "raw/calendar/openholidays", format: "openholidays", required: false, credit: super::HOLIDAYS_CREDIT }],
    fares: &[],
    // opentransportdata.swiss's occupancy forecast, its daily ZIP (scripts/fetch-data.sh --occupancy; on a host,
    // deploy/refresh-data.sh every day); credited with the timetable
    occupancy: &[Source { id: "forecast", path: "occupancy/occupancy.zip", format: "otd-occupancy", required: false, credit: "" }],
    // the fare of a journey: transport.opendata.ch's, which the app asks (src/app/journey-actions.ts)
    fare_networks: &[FareNetwork { id: "ch", name: "transport.opendata.ch", pricing: Pricing::Service { url: "https://transport.opendata.ch/v1/fare" } }],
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
    credits: &["Timetable and real-time data: opentransportdata.swiss", "Walking network: © OpenStreetMap contributors (ODbL)", "Base map and heights: © swisstopo"],
};
