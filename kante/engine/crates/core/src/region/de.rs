//! Germany. The sources are in docs/regions.md.

use super::{feature, ColourSource, FeedSource, LiveSource, PollLimits, Region, SearchPolicy, Source};

pub static DE: Region = Region {
    id: "de",
    name: "Germany",
    countries: &["de"],
    bounds: [5.8, 47.2, 15.1, 55.1],
    feeds: &[FeedSource {
        id: "delfi",
        name: "DELFI e.V.",
        path: "raw/de/gtfs/delfi.zip",
        format: "gtfs-ifopt",
        // (the region's one feed: an engine built for Germany without it would not be one)
        required: true,
        countries: &["de"],
        timezone: "Europe/Berlin",
        credit: "Timetable: DELFI e.V. (CC BY 4.0)",
        infer_continuations: true,
    }],
    // DELFI colours few of its lines (806 of 30,857 routes in December 2026); Träwelling's list, keyed by DELFI's
    // agency ids, many more (docs/regions.md, "Germany")
    colours: &[ColourSource {
        id: "traewelling",
        feed: "delfi",
        path: "raw/de/colours/line-colors.csv",
        embedded: &[],
        format: "traewelling",
        credit: "Line colours: Träwelling (CC0)",
    }],
    // zHV: the stops and platforms. Then the stations' railway numbers (EVA), in this order, the first that has a
    // station's number giving it (kante_gtfs's `numbers`): DB InfraGO's OpenStation (CC0, about 5,700 DB stations,
    // by DHID), then Wikidata's IBNR (P954, CC0) for the stations it leaves, matched by place and name. Both CC0:
    // no credit asked.
    registries: &[
        Source { id: "zhv", path: "raw/de/registry/zhv.zip", format: "zhv", required: false, credit: "Stops and platforms: zHV, DELFI e.V. (CC BY 4.0)" },
        Source { id: "openstation", path: "raw/de/registry/openstation.xml.gz", format: "netex-openstation", required: false, credit: "" },
        Source { id: "ibnr", path: "raw/de/registry/ibnr.tsv", format: "wikidata-ibnr", required: false, credit: "" },
    ],
    live: &[LiveSource {
        id: "delfi-rt",
        feed: "delfi",
        format: "gtfs-rt",
        url: "https://germany.motis-project.org/gtfsrt",
        credit: "Real-time data: DELFI e.V. (CC BY-SA 4.0)",
        key: &[],
        // a keyless community mirror: politely
        poll: PollLimits { interval_s: 60, min_interval_s: 30, per_day: 1800 },
        check_version: false,
        replay_env: "KANTE_RT_DELFI_FILE",
        url_env: "KANTE_RT_DELFI_URL",
        off_env: "KANTE_RT_DELFI",
    }],
    // Geofabrik's extract of Germany, whole (scripts/fetch/de.sh fetches it)
    extracts: &[Source { id: "osm", path: "raw/de/osm/germany-latest.osm.pbf", format: "pbf", required: false, credit: "" }],
    // a folder of the states' house coordinates, a zip a state named by its code (bb, be, bw, hb, he, hh,
    // mv, ni, nw, rp, sh, sl, sn, st, th; kante_link::register_de, scripts/fetch/de.sh); Lower Saxony's and
    // Thuringia's are their INSPIRE addresses. Bavaria publishes none: OpenStreetMap's doors and addresses there
    // (docs/regions.md, "Germany"). North Rhine-Westphalia's and Berlin's are dl-de/zero-2-0 and Hesse's free of
    // licence; the others ask to be named.
    registers: &[Source {
        id: "hauskoordinaten",
        path: "raw/de/register",
        format: "de-register",
        required: false,
        credit: "Addresses: © GeoBasis-DE / LGL BW, LVermGeo RP, GeoSN, LVermGeo LSA, LGV HH, GeoInformation Bremen, LAiV MV, LVermGeo SH, LGB, LVGL, LGLN (2026) (dl-de/by-2-0, CC BY 4.0); © GDI-Th (CC BY 4.0)",
    }],
    // Mapterhorn's Terrarium tiles: the file holds the archive's URL; the heights the walks read are kept beside it
    // (terrain.bin; kante_elevation::step)
    terrain: &[Source { id: "mapterhorn", path: "raw/de/dem/URL", format: "pmtiles-terrarium-url", required: false, credit: "Heights: Mapterhorn, from the states' terrain models (© GeoBasis-DE)" }],
    search_policy: SearchPolicy {
        streets_by_postcode: true,
        house_merge_m: 50.,
        map_number_spelling: true,
        unnamed_services: true,
        postcode_digits: Some(5),
        municipal_titles: true,
        allow_register_failure: false,
        file_groups: &[
            ("DE-BW", &["bw", "baden-wuerttemberg", "freiburg-regbez", "karlsruhe-regbez", "stuttgart-regbez", "tuebingen-regbez"]),
            ("DE-BY", &["by", "bayern", "oberbayern", "niederbayern", "oberpfalz", "oberfranken", "mittelfranken", "unterfranken", "schwaben"]),
            ("DE-BE", &["be", "berlin", "HKO_EPSG25833"]),
            ("DE-BB", &["bb", "brandenburg"]),
            ("DE-HB", &["hb", "bremen"]),
            ("DE-HH", &["hh", "hamburg"]),
            ("DE-HE", &["he", "hessen"]),
            ("DE-MV", &["mv", "mecklenburg-vorpommern"]),
            ("DE-NI", &["ni", "niedersachsen"]),
            ("DE-NW", &["nw", "nordrhein-westfalen", "nrw", "gebref_EPSG25832_ASCII", "arnsberg-regbez", "detmold-regbez", "duesseldorf-regbez", "koeln-regbez", "muenster-regbez"]),
            ("DE-RP", &["rp", "rheinland-pfalz"]),
            ("DE-SL", &["sl", "saarland"]),
            ("DE-SN", &["sn", "sachsen"]),
            ("DE-ST", &["st", "sachsen-anhalt"]),
            ("DE-SH", &["sh", "schleswig-holstein"]),
            ("DE-TH", &["th", "thueringen"]),
        ],
        // The national extract has more addresses along the Rhine and Ruhr.
        // Preserve these boundaries and their order for existing address ids.
        large_map_cuts: &[
            [10.0, 49.6], [180., 49.6],
            [8.0, 51.2], [8.0, 52.0], [11.5, 52.0], [180., 52.0],
            [10.8, 90.],
        ],
    },
    search: &[Source { id: "pictures", path: "raw/de/search/pictures.tsv", format: "wikidata-pictures", required: false, credit: "" }],
    // no coach order, no occupancy, no fare for a journey (docs/regions.md, "What each region has")
    inland: None,
    features: &[feature::LIVE, feature::PLATFORMS, feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH],
    credits: &["Walking network: © OpenStreetMap contributors (ODbL)"],
};
