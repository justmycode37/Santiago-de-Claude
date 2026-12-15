//! Germany. The sources are in docs/regions.md.

use super::{feature, ColourSource, FareNetwork, FeedSource, LiveSource, PollLimits, PriceList, Pricing, Region, SearchPolicy, ShortTrip, Source, ZoneArea, TripRule, ZoneTariff};
use crate::Mode;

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
    // the states' public and school holidays (`de/`; scripts/fetch/de.sh)
    calendar: &[Source { id: "openholidays", path: "raw/de/calendar/openholidays", format: "openholidays", required: false, credit: super::HOLIDAYS_CREDIT }],
    // MVV's stops with their fare zones (Haltestellen_Tarifzonen_*.csv and SOURCE; scripts/fetch/de.sh). Its terms ask
    // for the publisher's name, the data's date and the day it was taken: the credit has SOURCE's words after it.
    fares: &[Source { id: "mvv-zones", path: "raw/de/fares/mvv", format: "mvv-zones", required: false, credit: "Fare zones: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY" }],
    fare_networks: &[MVV],
    // MVV's regional buses: how full each was between two stops, counted over a year (*.csv and SOURCE;
    // scripts/fetch/de.sh), the load of a bus of the same line, day type and time
    occupancy: &[Source {
        id: "mvv-regionalbus",
        path: "raw/de/occupancy/mvv-regionalbus",
        format: "mvv-load",
        required: false,
        credit: "Occupancy of regional buses: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY 4.0",
    }],
    // no coach order (docs/regions.md, "What each region has"); occupancy on MVV's regional buses, a fare inside its
    // network
    inland: None,
    features: &[feature::LIVE, feature::PLATFORMS, feature::OCCUPANCY, feature::FARE, feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH],
    credits: &["Walking network: © OpenStreetMap contributors (ODbL)"],
};

/// Munich's network (Münchner Verkehrs- und Tarifverbund): its single ticket by the rings it pays, M in the middle
/// (counting as two), then 1 to 14. MVV publishes no prices in a form to read: they are entered by hand from its
/// price lists (docs/regions.md, "Fares and passes"); add a list when it publishes a new one, and keep the ones a
/// journey in the timetable can still fall on.
const MVV: FareNetwork = FareNetwork {
    id: "mvv",
    name: "MVV",
    pricing: Pricing::Zones(ZoneTariff {
        stops: "mvv-zones",
        rings: &["M", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14"],
        double: &["M"],
        // (the lists price zone 1 alone with M, and every other zone alone at the one-zone price)
        double_alone: &["1"],
        currency: "EUR",
        product: "single ticket",
        // S-Bahn, U-Bahn, trams, buses and regional trains; not long-distance trains or coaches
        trips: TripRule {
            modes: &[Mode::Rail, Mode::Metro, Mode::Tram, Mode::Bus, Mode::OnDemand],
            not_route_types: &[(101, 105), (200, 209)],
            not_categories: &["ICE", "IC", "EC", "ECE", "ECM", "EN", "NJ", "RJ", "RJX", "FLX", "TGV", "THA"],
        },
        // "Einzelfahrt Erwachsene" by "Preise für befahrene Zonen"; how long it holds from the single-ticket page
        // (mvv-muenchen.de/tickets-abos-preise/einzelfahrkarte/: 2 hours for M or 2 zones, 3 from M-1 or 3 zones,
        // 5 from M-5 or 7 zones)
        prices: &[
            PriceList {
                from: "2026-01-01",
                source: "MVV-Tickets Preisübersicht, gültig ab 1. Januar 2026 (Stand 08.05.2026)",
                cents: &[270, 420, 640, 860, 1070, 1290, 1510, 1680, 1870, 2040, 2220, 2380, 2550, 2710],
                hours: &[(1, 2), (3, 3), (7, 5)],
                short: Some(210),
            },
            PriceList {
                from: "2027-01-01",
                source: "MVV-Tickets Preisübersicht, gültig ab 1. Januar 2027 (Stand 18.09.2026)",
                cents: &[270, 420, 640, 860, 1070, 1290, 1510, 1680, 1890, 2100, 2310, 2520, 2730, 2940],
                hours: &[(1, 2), (3, 3), (7, 5)],
                short: Some(210),
            },
        ],
        // "Kurzstrecke" (mvv-muenchen.de/tickets-abos-preise/einzelfahrkarte/): at most 4 stops after boarding, at
        // most 2 of them by S-Bahn, U-Bahn, ExpressBus or regional train, changes allowed within that, an hour from
        // validation; outside Munich every bus ride within a municipality's bounds, whatever its stops or zones
        short_trip: Some(ShortTrip {
            product: "short trip",
            stops: 4,
            fast_stops: 2,
            fast_modes: &[Mode::Rail, Mode::Metro],
            fast_lines: &["X"],
            minutes: 60,
            town_bus_except: Some(&["München"]),
        }),
        // "Tarifzone M für das Stadtgebiet von München und einige angrenzende Umlandgemeinden" (MVV-Gemeinschaftstarif
        // 2026, Teil B 1.2 (1)): a station of the city missing from the file is in M; 471 of the city's 1,151 stops
        // there are on the border of M and 1, so it may be too. The city's stations are those of its DHID district,
        // 09162 (all 1,297 stations of the stop register zHV with it are in the municipality 09162000, and all of
        // that municipality's have it; December 2026).
        areas: &[ZoneArea { stations: "de:09162:", place: "München", ring: "M", or_border: &["1"] }],
    }),
};
