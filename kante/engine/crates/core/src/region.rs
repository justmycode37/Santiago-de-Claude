//! The regions an engine can be built for and their raw sources: one compiler-checked table.
//!
//! **Paths.** Switzerland's inputs stay straight under `raw/` (and `occupancy/occupancy.zip` for the
//! runtime occupancy forecast) for host compatibility; every other region's live under
//! `raw/<region>/<kind>/…` (`gtfs`, `registry`, `osm`, `register`, `dem`, `search`, `calendar`,
//! `fares`, `occupancy`).
//!
//! **Selection.** `kante build --regions ch,de,at`, else `KANTE_REGIONS`, else [`DEFAULT`]
//! ([`select`]). Selected regions are always returned in table order ([`ALL`]) so timetable ids
//! never depend on option order. At runtime the engine detects regions from its timetable feeds
//! ([`of_feed`]).

use crate::{geo::LatLon, Mode};
use std::sync::OnceLock;

/// Credit for OpenHolidays calendars on OpenStreetMap boundaries (ODbL).
pub const HOLIDAYS_CREDIT: &str = "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)";
const OSM_CREDIT: &str = "Walking network: © OpenStreetMap contributors (ODbL)";

/// Fare provider for a region or part of it (`Meta.regions[].fare_networks`).
#[derive(Debug)]
pub struct FareNetwork {
    pub id: &'static str,
    pub name: &'static str,
    pub pricing: Pricing,
}

#[derive(Debug)]
#[allow(clippy::large_enum_variant)]
pub enum Pricing {
    /// External fare service queried by the app (e.g. `transport.opendata.ch`).
    Service { url: &'static str },
    /// Ring-zone tariff priced locally by `kante_core::fares`.
    Zones(ZoneTariff),
}

/// Concentric ring-zone tariff: pays every ring from innermost to outermost call once; border stops
/// pick whichever ring minimizes cost.
#[derive(Debug)]
pub struct ZoneTariff {
    /// `Source::id` of the stop-zone file in [`Region::fares`].
    pub stops: &'static str,
    /// Rings from inside out (`"M"`, `"1"`, …, `"14"`).
    pub rings: &'static [&'static str],
    /// Rings that always count as two zones (`"M"`).
    pub double: &'static [&'static str],
    /// Rings that count as two zones only when paid alone (`"1"`).
    pub double_alone: &'static [&'static str],
    /// ISO 4217 currency code (`"EUR"`).
    pub currency: &'static str,
    pub product: &'static str,
    pub trips: TripRule,
    /// Price lists ordered oldest first; selected by journey start date.
    pub prices: &'static [PriceList],
    /// Optional short-trip rule; cheaper of short-trip and zone price applies.
    pub short_trip: Option<ShortTrip>,
    /// Area fallbacks for stations missing from the stop-zone file.
    pub areas: &'static [ZoneArea],
}

/// Fallback zone rule for stations matching `stations` prefix that are absent from the stop file:
/// priced only when `ring` and every `or_border` border reading yield the same ticket.
#[derive(Debug)]
pub struct ZoneArea {
    /// Station key prefix (`"de:09162:"`).
    pub stations: &'static str,
    /// Municipality name matching the stop file (for short-trip town-bus rule).
    pub place: &'static str,
    pub ring: &'static str,
    pub or_border: &'static [&'static str],
}

/// Short-trip eligibility: at most `stops` stops after boarding, at most `fast_stops` on fast trips,
/// within `minutes`; optionally any non-fast single-bus ride inside one municipality outside `town_bus_except`.
#[derive(Debug)]
pub struct ShortTrip {
    pub product: &'static str,
    pub stops: u32,
    pub fast_stops: u32,
    pub fast_modes: &'static [Mode],
    pub fast_lines: &'static [&'static str],
    pub minutes: u32,
    pub town_bus_except: Option<&'static [&'static str]>,
}

/// Trips accepted by a tariff: allowed `modes`, excluding `not_route_types` (inclusive GTFS ranges)
/// and `not_categories`.
#[derive(Debug)]
pub struct TripRule {
    pub modes: &'static [Mode],
    pub not_route_types: &'static [(u16, u16)],
    pub not_categories: &'static [&'static str],
}

impl TripRule {
    pub fn takes(&self, mode: Mode, route_type: u16, category: &str) -> bool {
        self.modes.contains(&mode)
            && !self.not_route_types.iter().any(|&(a, b)| (a..=b).contains(&route_type))
            && !self.not_categories.contains(&category)
    }
}

/// Published tariff prices effective from `from` (`YYYY-MM-DD`).
#[derive(Debug)]
pub struct PriceList {
    pub from: &'static str,
    pub source: &'static str,
    /// Cents for 1, 2, … zones; last entry applies to any higher zone count.
    pub cents: &'static [u32],
    /// Validity `(min_zones, hours)` in ascending order; longer journeys are not priced.
    pub hours: &'static [(u32, u32)],
    /// Short-trip price in cents ([`ZoneTariff::short_trip`]).
    pub short: Option<u32>,
}

/// A raw input file or folder under the data directory.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Source {
    pub id: &'static str,
    pub path: &'static str,
    pub format: &'static str,
    /// If true, the build step fails when absent; otherwise it logs and continues.
    pub required: bool,
    /// Attribution line; empty when covered by the region's own `credits`.
    pub credit: &'static str,
}

/// A GTFS timetable feed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FeedSource {
    /// Short stable `[a-z0-9-]+` id, unique across all regions (`kante_core::Feed::id`).
    pub id: &'static str,
    pub name: &'static str,
    pub path: &'static str,
    /// `"gtfs-sloid"` (Swiss ATLAS SLOIDs) or `"gtfs-ifopt"` (DHID / IFOPT stop ids).
    pub format: &'static str,
    pub required: bool,
    /// Countries whose stations this feed owns (lowercase ISO 3166-1 alpha-2).
    pub countries: &'static [&'static str],
    pub timezone: &'static str,
    pub credit: &'static str,
    /// Infer in-seat continuations from `block_id` and split trains; `false` when `transfers.txt` states all.
    pub infer_continuations: bool,
}

/// External line-colour table (`format`: `"kante-colours"`, `"traewelling"`, `"gtfs-routes"`).
/// Feed's own `route_color` always takes precedence.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ColourSource {
    pub id: &'static str,
    pub feed: &'static str,
    pub path: &'static str,
    pub format: &'static str,
    pub credit: &'static str,
}

/// Runtime live feed polled by the server (not a build input).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LiveSource {
    pub id: &'static str,
    pub feed: &'static str,
    /// `"siri-et"` or `"gtfs-rt"`.
    pub format: &'static str,
    pub url: &'static str,
    pub credit: &'static str,
    /// `(env_var, field_in_secrets_otd_json)` tried in order; empty = keyless.
    pub key: &'static [(&'static str, &'static str)],
    pub poll: PollLimits,
    /// When true, GTFS-RT `FeedHeader.feed_version` must match the loaded timetable version.
    pub check_version: bool,
    pub replay_env: &'static str,
    pub url_env: &'static str,
    pub off_env: &'static str,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PollLimits {
    pub interval_s: u32,
    pub min_interval_s: u32,
    pub per_day: u32,
}

/// Every live source in table order (defines bit positions in `TripLive::sources`).
pub fn live_sources() -> impl Iterator<Item = &'static LiveSource> {
    ALL.iter().flat_map(|r| r.live.iter())
}

/// Bit of `TripLive::sources` for live source `id` (1 = siri-et, 2 = gtfs-rt, …; 0 if unknown).
pub fn live_bit(id: &str) -> u8 {
    live_sources().position(|l| l.id == id).filter(|&i| i < 8).map_or(0, |i| 1 << i)
}

/// Capability names reported in `Meta.regions[].features` when both supported and loaded.
pub mod feature {
    pub const LIVE: &str = "live";
    pub const PLATFORMS: &str = "platforms";
    pub const FORMATION: &str = "formation";
    pub const OCCUPANCY: &str = "occupancy";
    pub const FARE: &str = "fare";
    pub const WALK: &str = "walk";
    pub const ADDRESSES: &str = "addresses";
    pub const HILLS: &str = "hills";
    pub const SEARCH: &str = "search";
}

/// Source-data conventions used when building the places/address index.
#[derive(Clone, Copy, Debug)]
pub struct SearchPolicy {
    /// Different postcodes can distinguish otherwise identical town and street names.
    pub streets_by_postcode: bool,
    /// Collapse repeated house points on the same street below this distance (metres).
    pub house_merge_m: f32,
    /// Keep OSM spacing and case for otherwise equal register numbers.
    pub map_number_spelling: bool,
    /// Include unnamed banks, restaurants and cafés in searches by kind.
    pub unnamed_services: bool,
    /// Generate postcode centres from addresses with this many digits.
    pub postcode_digits: Option<usize>,
    /// Register place names can carry administrative titles after a comma.
    pub municipal_titles: bool,
    /// Discard a failed register in full, falling back to map addresses only.
    pub allow_register_failure: bool,
    /// State codes and matching map/register file stems.
    pub file_groups: &'static [(&'static str, &'static [&'static str])],
    /// Stable ownership boundaries (`[east, north]`): preserve boundaries and order for existing address ids.
    pub large_map_cuts: &'static [[f64; 2]],
}

impl SearchPolicy {
    pub const DEFAULT: Self = Self {
        streets_by_postcode: false,
        house_merge_m: 100.,
        map_number_spelling: false,
        unnamed_services: false,
        postcode_digits: None,
        municipal_titles: false,
        allow_register_failure: false,
        file_groups: &[],
        large_map_cuts: &[],
    };
}

#[derive(Debug)]
pub struct Region {
    pub id: &'static str,
    pub name: &'static str,
    /// Lowercase ISO 3166-1 alpha-2 country codes.
    pub countries: &'static [&'static str],
    /// `[west, south, east, north]` in degrees.
    pub bounds: [f64; 4],
    pub feeds: &'static [FeedSource],
    pub colours: &'static [ColourSource],
    pub registries: &'static [Source],
    pub live: &'static [LiveSource],
    pub extracts: &'static [Source],
    pub registers: &'static [Source],
    pub terrain: &'static [Source],
    pub search: &'static [Source],
    pub calendar: &'static [Source],
    pub fares: &'static [Source],
    pub fare_networks: &'static [FareNetwork],
    pub occupancy: &'static [Source],
    pub search_policy: SearchPolicy,
    /// National border polygon where domestic rides are restricted to this region's own feeds (cabotage rule).
    pub inland: Option<&'static Territory>,
    pub features: &'static [&'static str],
    pub credits: &'static [&'static str],
}

impl Region {
    /// Non-feed raw inputs by kind (`"registry"`, `"extract"`, `"register"`, `"terrain"`, `"search"`, `"calendar"`, `"fares"`, `"occupancy"`).
    pub fn sources(&self) -> [(&'static str, &'static [Source]); 8] {
        [
            ("registry", self.registries),
            ("extract", self.extracts),
            ("register", self.registers),
            ("terrain", self.terrain),
            ("search", self.search),
            ("calendar", self.calendar),
            ("fares", self.fares),
            ("occupancy", self.occupancy),
        ]
    }

    pub fn zone_tariffs(&self) -> impl Iterator<Item = (&'static FareNetwork, &'static ZoneTariff)> {
        self.fare_networks.iter().filter_map(|n| match &n.pricing {
            Pricing::Zones(t) => Some((n, t)),
            Pricing::Service { .. } => None,
        })
    }

    /// Deduplicated attribution lines for this region in table order.
    pub fn credit_lines(&self) -> Vec<&'static str> {
        dedup_credits(
            self.credits
                .iter()
                .copied()
                .chain(self.feeds.iter().map(|f| f.credit))
                .chain(self.colours.iter().map(|c| c.credit))
                .chain(self.live.iter().map(|l| l.credit))
                .chain(self.sources().into_iter().flat_map(|(_, v)| v.iter().map(|s| s.credit))),
        )
    }
}

fn dedup_credits(it: impl Iterator<Item = &'static str>) -> Vec<&'static str> {
    let mut out = Vec::new();
    for c in it {
        if !c.is_empty() && !out.contains(&c) {
            out.push(c);
        }
    }
    out
}

/// Every region, in build and join order.
pub static ALL: &[&Region] = &[&CH, &DE, &AT];
pub const DEFAULT: &str = "ch";
pub const ENV: &str = "KANTE_REGIONS";

pub fn by_id(id: &str) -> Option<&'static Region> {
    ALL.iter().copied().find(|r| r.id == id)
}

/// Parses a comma-separated region list, returning deduplicated regions in [`ALL`] order.
pub fn parse(list: &str) -> Result<Vec<&'static Region>, String> {
    let ids: Vec<&str> = list.split(',').map(str::trim).filter(|s| !s.is_empty()).collect();
    if let Some(bad) = ids.iter().find(|id| by_id(id).is_none()) {
        return Err(format!("no region {bad:?} (regions: {})", ALL.iter().map(|r| r.id).collect::<Vec<_>>().join(", ")));
    }
    if ids.is_empty() {
        return Err("no region named".to_string());
    }
    Ok(ALL.iter().copied().filter(|r| ids.contains(&r.id)).collect())
}

/// Selects regions from `--regions`, else `KANTE_REGIONS`, else [`DEFAULT`].
pub fn select(option: Option<&str>) -> Result<Vec<&'static Region>, String> {
    let env = std::env::var(ENV).ok().filter(|s| !s.trim().is_empty());
    parse(option.or(env.as_deref()).unwrap_or(DEFAULT))
}

/// 1-based inland code in [`ALL`] (max 15; matches `kante_core::inland_of`), or 0 if unrestricted.
pub fn inland_code(region: &Region) -> u8 {
    match (region.inland, ALL.iter().position(|r| r.id == region.id)) {
        (Some(_), Some(i)) => i as u8 + 1,
        _ => 0,
    }
}

pub fn of_feed(feed_id: &str) -> Option<(&'static Region, &'static FeedSource)> {
    ALL.iter().find_map(|r| r.feeds.iter().find(|f| f.id == feed_id).map(|f| (*r, f)))
}

pub fn of_country(code: &str) -> Option<&'static Region> {
    ALL.iter().copied().find(|r| r.countries.contains(&code))
}

pub fn credit_lines(regions: &[&Region]) -> Vec<&'static str> {
    dedup_credits(regions.iter().flat_map(|r| r.credit_lines()))
}

// ------------------------------------------------------------------ territory

const TERR_MAGIC: &[u8; 8] = b"KTERR1\0\0";
const BANDS: usize = 4096;

/// Country border polygons (`KTERR1\0\0` little-endian: `u32` countries; per country 2-byte code +
/// `u16` rings; per ring `u32` points of `(i32 lat_e7, i32 lon_e7)`, even-odd inside rule), lazily
/// indexed into `BANDS` latitude bands.
pub struct Territory {
    raw: &'static [u8],
    countries: OnceLock<Vec<Country>>,
}

struct Country {
    code: [u8; 2],
    bounds: [i32; 4],
    off: Vec<u32>,
    edges: Vec<[f64; 4]>,
}

impl Territory {
    pub const fn new(raw: &'static [u8]) -> Territory {
        Territory { raw, countries: OnceLock::new() }
    }

    fn countries(&self) -> &[Country] {
        self.countries
            .get_or_init(|| parse_territory(self.raw).expect("the checked-in territory file parses (a test holds it to that)"))
    }

    pub fn country(&self, p: LatLon) -> Option<[u8; 2]> {
        if p.is_none() {
            return None;
        }
        self.countries().iter().find(|c| c.contains(p)).map(|c| c.code)
    }

    pub fn contains(&self, p: LatLon) -> bool {
        self.country(p).is_some()
    }

    pub fn codes(&self) -> Vec<[u8; 2]> {
        self.countries().iter().map(|c| c.code).collect()
    }
}

impl std::fmt::Debug for Territory {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Territory({} bytes)", self.raw.len())
    }
}

impl Country {
    fn band(&self, lat: i32) -> usize {
        let span = (self.bounds[2] as i64 - self.bounds[0] as i64).max(1);
        (((lat as i64 - self.bounds[0] as i64) * BANDS as i64 / span).clamp(0, BANDS as i64 - 1)) as usize
    }

    fn contains(&self, p: LatLon) -> bool {
        let [s, w, n, e] = self.bounds;
        if p.lat < s || p.lat > n || p.lon < w || p.lon > e {
            return false;
        }
        let (lat, lon) = (p.lat_deg(), p.lon_deg());
        let b = self.band(p.lat);
        let mut inside = false;
        for &[alat, alon, blat, blon] in &self.edges[self.off[b] as usize..self.off[b + 1] as usize] {
            if (alat > lat) != (blat > lat) && lon < alon + (lat - alat) / (blat - alat) * (blon - alon) {
                inside = !inside;
            }
        }
        inside
    }
}

fn parse_territory(raw: &[u8]) -> Result<Vec<Country>, String> {
    let mut at = 0usize;
    let mut take = |n: usize| -> Result<&[u8], String> {
        let s = raw.get(at..at + n).ok_or_else(|| format!("cut short at byte {at}"))?;
        at += n;
        Ok(s)
    };
    let u32_le = |b: &[u8]| u32::from_le_bytes(b.try_into().expect("4 bytes"));
    let i32_le = |b: &[u8]| i32::from_le_bytes(b.try_into().expect("4 bytes"));
    if take(8)? != TERR_MAGIC {
        return Err("not a territory file".to_string());
    }
    let n_countries = u32_le(take(4)?);
    let mut out = Vec::new();
    for _ in 0..n_countries {
        let head = take(4)?;
        let (code, n_rings) = ([head[0], head[1]], u16::from_le_bytes([head[2], head[3]]));
        if !code.iter().all(u8::is_ascii_lowercase) || n_rings == 0 {
            return Err(format!("country {:?} with {n_rings} rings", String::from_utf8_lossy(&code)));
        }
        let mut rings: Vec<Vec<(i32, i32)>> = Vec::new();
        for _ in 0..n_rings {
            let n = u32_le(take(4)?) as usize;
            if n < 3 {
                return Err(format!("a ring of {n} points"));
            }
            rings.push(take(8 * n)?.as_chunks::<8>().0.iter().map(|c| (i32_le(&c[..4]), i32_le(&c[4..]))).collect());
        }
        let mut bounds = [i32::MAX, i32::MAX, i32::MIN, i32::MIN];
        for &(la, lo) in rings.iter().flatten() {
            bounds = [bounds[0].min(la), bounds[1].min(lo), bounds[2].max(la), bounds[3].max(lo)];
        }
        let mut c = Country { code, bounds, off: vec![0; BANDS + 1], edges: Vec::new() };
        let mut banded: Vec<(u32, [f64; 4])> = Vec::new();
        for ring in &rings {
            for (i, &a) in ring.iter().enumerate() {
                let b = ring[(i + 1) % ring.len()];
                if a.0 == b.0 {
                    continue;
                }
                let edge = [a.0 as f64 * 1e-7, a.1 as f64 * 1e-7, b.0 as f64 * 1e-7, b.1 as f64 * 1e-7];
                for band in c.band(a.0.min(b.0))..=c.band(a.0.max(b.0)) {
                    banded.push((band as u32, edge));
                }
            }
        }
        banded.sort_by_key(|e| e.0);
        for &(band, _) in &banded {
            c.off[band as usize + 1] += 1;
        }
        for b in 0..BANDS {
            c.off[b + 1] += c.off[b];
        }
        c.edges = banded.into_iter().map(|e| e.1).collect();
        out.push(c);
    }
    if at != raw.len() {
        return Err(format!("{} bytes after the last country", raw.len() - at));
    }
    Ok(out)
}

// ------------------------------------------------------------------ declarative region table

const fn src(id: &'static str, path: &'static str, format: &'static str, credit: &'static str) -> Source {
    Source { id, path, format, required: false, credit }
}
const fn req_src(id: &'static str, path: &'static str, format: &'static str, credit: &'static str) -> Source {
    Source { id, path, format, required: true, credit }
}
const fn mvo(id: &'static str, name: &'static str, path: &'static str) -> FeedSource {
    FeedSource {
        id,
        name,
        path,
        format: "gtfs-ifopt",
        required: false,
        countries: &["at"],
        timezone: "Europe/Vienna",
        credit: MVO_CREDIT,
        infer_continuations: true,
    }
}

/// swisstopo swissBOUNDARIES3D (2026-01), generated by `kante/scripts/territory.py`.
static CH_TERRITORY: Territory = Territory::new(include_bytes!("region/ch.territory"));
const MVO_CREDIT: &str = "Timetable: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at";

/// Switzerland and Liechtenstein (paths directly under `raw/` and `occupancy/`).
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
        infer_continuations: false,
    }],
    colours: &[ColourSource { id: "ch-lines", feed: "ch", path: "raw/colours/ch-lines.tsv", format: "kante-colours", credit: "" }],
    registries: &[src("atlas", "raw/atlas", "atlas", "")],
    live: &[
        LiveSource {
            id: "siri-et",
            feed: "ch",
            format: "siri-et",
            url: "https://api.opentransportdata.swiss/la/siri-et",
            credit: "",
            key: &[("KANTE_OTD_KEY", "siri-et")],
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
            poll: PollLimits { interval_s: 32, min_interval_s: 30, per_day: 2800 },
            check_version: true,
            replay_env: "KANTE_RT_GTFS_FILE",
            url_env: "",
            off_env: "",
        },
    ],
    extracts: &[
        src("switzerland", "raw/osm/switzerland-latest.osm.pbf", "pbf", ""),
        src("liechtenstein", "raw/osm/liechtenstein-latest.osm.pbf", "pbf", ""),
        src("border", "raw/osm/border", "pbf-cuts", ""),
    ],
    registers: &[req_src("gwr", "raw/register/adr.csv.zip", "ch-register", "")],
    terrain: &[
        src("swissaltiregio", "raw/dem/swissaltiregio.tif", "cog-lv95", ""),
        src("swissaltiregio-url", "raw/dem/URL", "cog-lv95-url", ""),
    ],
    search_policy: SearchPolicy { allow_register_failure: true, ..SearchPolicy::DEFAULT },
    search: &[
        src("localities", "raw/localities/plz.csv.zip", "ch-localities", ""),
        src("names", "raw/names/swissnames3d.csv.zip", "swissnames3d", ""),
        src("pictures", "raw/wikidata/pictures.tsv", "wikidata-pictures", ""),
    ],
    calendar: &[src("openholidays", "raw/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    fares: &[],
    occupancy: &[src("forecast", "occupancy/occupancy.zip", "otd-occupancy", "")],
    fare_networks: &[FareNetwork { id: "ch", name: "transport.opendata.ch", pricing: Pricing::Service { url: "https://transport.opendata.ch/v1/fare" } }],
    inland: Some(&CH_TERRITORY),
    features: &[
        feature::LIVE, feature::PLATFORMS, feature::FORMATION, feature::OCCUPANCY, feature::FARE,
        feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH,
    ],
    credits: &["Timetable and real-time data: opentransportdata.swiss", OSM_CREDIT, "Base map and heights: © swisstopo"],
};

const MVV: FareNetwork = FareNetwork {
    id: "mvv",
    name: "MVV",
    pricing: Pricing::Zones(ZoneTariff {
        stops: "mvv-zones",
        rings: &["M", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14"],
        double: &["M"],
        double_alone: &["1"],
        currency: "EUR",
        product: "single ticket",
        trips: TripRule {
            modes: &[Mode::Rail, Mode::Metro, Mode::Tram, Mode::Bus, Mode::OnDemand],
            not_route_types: &[(101, 105), (200, 209)],
            not_categories: &["ICE", "IC", "EC", "ECE", "ECM", "EN", "NJ", "RJ", "RJX", "FLX", "TGV", "THA"],
        },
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
        short_trip: Some(ShortTrip {
            product: "short trip",
            stops: 4,
            fast_stops: 2,
            fast_modes: &[Mode::Rail, Mode::Metro],
            fast_lines: &["X"],
            minutes: 60,
            town_bus_except: Some(&["München"]),
        }),
        areas: &[ZoneArea { stations: "de:09162:", place: "München", ring: "M", or_border: &["1"] }],
    }),
};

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
        required: true,
        countries: &["de"],
        timezone: "Europe/Berlin",
        credit: "Timetable: DELFI e.V. (CC BY 4.0)",
        infer_continuations: true,
    }],
    colours: &[ColourSource { id: "traewelling", feed: "delfi", path: "raw/de/colours/line-colors.csv", format: "traewelling", credit: "Line colours: Träwelling (CC0)" }],
    registries: &[
        src("zhv", "raw/de/registry/zhv.zip", "zhv", "Stops and platforms: zHV, DELFI e.V. (CC BY 4.0)"),
        src("openstation", "raw/de/registry/openstation.xml.gz", "netex-openstation", ""),
        src("ibnr", "raw/de/registry/ibnr.tsv", "wikidata-ibnr", ""),
    ],
    live: &[LiveSource {
        id: "delfi-rt",
        feed: "delfi",
        format: "gtfs-rt",
        url: "https://germany.motis-project.org/gtfsrt",
        credit: "Real-time data: DELFI e.V. (CC BY-SA 4.0)",
        key: &[],
        poll: PollLimits { interval_s: 60, min_interval_s: 30, per_day: 1800 },
        check_version: false,
        replay_env: "KANTE_RT_DELFI_FILE",
        url_env: "KANTE_RT_DELFI_URL",
        off_env: "KANTE_RT_DELFI",
    }],
    extracts: &[src("osm", "raw/de/osm/germany-latest.osm.pbf", "pbf", "")],
    registers: &[src(
        "hauskoordinaten",
        "raw/de/register",
        "de-register",
        "Addresses: © GeoBasis-DE / LGL BW, LVermGeo RP, GeoSN, LVermGeo LSA, LGV HH, GeoInformation Bremen, LAiV MV, LVermGeo SH, LGB, LVGL, LGLN (2026) (dl-de/by-2-0, CC BY 4.0); © GDI-Th (CC BY 4.0)",
    )],
    terrain: &[src("mapterhorn", "raw/de/dem/URL", "pmtiles-terrarium-url", "Heights: Mapterhorn, from the states' terrain models (© GeoBasis-DE)")],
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
        // Preserve boundaries and order for existing address ids.
        large_map_cuts: &[[10.0, 49.6], [180., 49.6], [8.0, 51.2], [8.0, 52.0], [11.5, 52.0], [180., 52.0], [10.8, 90.]],
    },
    search: &[src("pictures", "raw/de/search/pictures.tsv", "wikidata-pictures", "")],
    calendar: &[src("openholidays", "raw/de/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    fares: &[src("mvv-zones", "raw/de/fares/mvv", "mvv-zones", "Fare zones: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY")],
    fare_networks: &[MVV],
    occupancy: &[src("mvv-regionalbus", "raw/de/occupancy/mvv-regionalbus", "mvv-load", "Occupancy of regional buses: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY 4.0")],
    inland: None,
    features: &[
        feature::LIVE, feature::PLATFORMS, feature::OCCUPANCY, feature::FARE,
        feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH,
    ],
    credits: &[OSM_CREDIT],
};

pub static AT: Region = Region {
    id: "at",
    name: "Austria",
    countries: &["at"],
    bounds: [9.5, 46.3, 17.2, 49.1],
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
    colours: &[ColourSource { id: "wienerlinien", feed: "mvo-vor", path: "raw/at/colours/wienerlinien.zip", format: "gtfs-routes", credit: "Line colours of Vienna: Wiener Linien (CC BY 4.0)" }],
    registries: &[
        src("mvo-stops", "raw/at/registry/mvo-stops.csv.zip", "mvo-stops", "Stops: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at"),
        src("ibnr", "raw/at/registry/ibnr.tsv", "wikidata-ibnr", ""),
    ],
    live: &[],
    extracts: &[src("osm", "raw/at/osm/austria-latest.osm.pbf", "pbf", "")],
    registers: &[src("bev", "raw/at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip", "at-bev", "Addresses: © BEV (CC BY 4.0)")],
    terrain: &[src("mapterhorn", "raw/at/dem/URL", "pmtiles-terrarium-url", "Heights: Mapterhorn, from BEV's and the states' terrain models (CC BY 4.0)")],
    search_policy: SearchPolicy {
        streets_by_postcode: true,
        house_merge_m: 50.,
        map_number_spelling: true,
        unnamed_services: true,
        postcode_digits: Some(4),
        ..SearchPolicy::DEFAULT
    },
    search: &[src("pictures", "raw/at/search/pictures.tsv", "wikidata-pictures", "")],
    calendar: &[src("openholidays", "raw/at/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    fares: &[],
    occupancy: &[],
    fare_networks: &[],
    inland: None,
    features: &[feature::PLATFORMS, feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH],
    credits: &[OSM_CREDIT],
};

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn the_default_is_one_region_of_the_table() {
        let r = parse(DEFAULT).unwrap();
        assert_eq!(r.iter().map(|r| r.id).collect::<Vec<_>>(), [DEFAULT]);
        assert_eq!(of_country("li").map(|r| r.id), Some("ch"));
        assert_eq!(of_country("fr").map(|r| r.id), None);
    }

    #[test]
    fn regions_come_in_the_tables_order() {
        let ids = |l: &str| parse(l).map(|v| v.iter().map(|r| r.id).collect::<Vec<_>>());
        assert_eq!(ids("at, ch,de,ch").unwrap(), ["ch", "de", "at"]);
        assert_eq!(ids("de").unwrap(), ["de"]);
        assert!(ids("ch,fr").unwrap_err().contains("\"fr\""));
        assert!(ids(" , ").is_err());
        assert_eq!(ids("at,de").unwrap(), ids("de,at").unwrap());
    }

    #[test]
    fn live_sources_are_well_formed() {
        assert_eq!((live_bit("siri-et"), live_bit("gtfs-rt"), live_bit("delfi-rt"), live_bit("nope")), (crate::SOURCE_SIRI_ET, crate::SOURCE_GTFS_RT, 4, 0));
        let lids: Vec<&str> = live_sources().map(|l| l.id).collect();
        assert!(lids.len() <= 8);
        for (i, l) in live_sources().enumerate() {
            assert!(!lids[..i].contains(&l.id), "{} twice", l.id);
            assert!(ALL.iter().any(|r| r.live.contains(l) && r.feeds.iter().any(|f| f.id == l.feed)), "{}", l.id);
            assert!(["siri-et", "gtfs-rt"].contains(&l.format) && l.url.starts_with("https://"), "{}", l.id);
            assert!(l.poll.interval_s >= l.poll.min_interval_s && l.poll.min_interval_s >= 30 && l.poll.per_day > 0, "{}", l.id);
        }
        assert!(!CH.feeds[0].infer_continuations && DE.feeds[0].infer_continuations && AT.feeds.iter().all(|f| f.infer_continuations));
    }

    #[test]
    fn the_table_is_well_formed() {
        let mut feeds = HashSet::new();
        let mut paths = HashSet::new();
        for r in ALL {
            assert!(r.bounds[0] < r.bounds[2] && r.bounds[1] < r.bounds[3], "{}", r.id);
            assert!(inland_code(r) <= 15 && (inland_code(r) != 0) == r.inland.is_some(), "{}", r.id);
            assert!(of_country(r.countries[0]).is_some_and(|o| o.id == r.id), "{}", r.id);
            for f in r.feeds {
                assert!(["gtfs-sloid", "gtfs-ifopt"].contains(&f.format), "{}: {}", f.id, f.format);
                assert!(feeds.insert(f.id), "feed {} twice", f.id);
                assert!(f.id.bytes().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-'), "{}", f.id);
                assert_eq!(of_feed(f.id).map(|(x, _)| x.id), Some(r.id));
            }
            for l in r.live {
                assert!(r.feeds.iter().any(|f| f.id == l.feed), "{}: live feed {} of no timetable feed", r.id, l.id);
            }
            for c in r.colours {
                assert!(r.feeds.iter().any(|f| f.id == c.feed), "{}: colours {} of no timetable feed", r.id, c.id);
                assert!(["kante-colours", "traewelling", "gtfs-routes"].contains(&c.format), "{}: {}", c.id, c.format);
                assert!(!c.path.is_empty(), "{}", c.id);
            }
            for p in r.feeds.iter().map(|f| f.path).chain(r.colours.iter().map(|c| c.path)).chain(r.sources().into_iter().flat_map(|(_, v)| v.iter().map(|s| s.path))) {
                assert!(paths.insert(p), "{p} twice");
                let own = format!("raw/{}/", r.id);
                let flat = r.id == CH.id
                    && (p.starts_with("raw/") || (r.occupancy.iter().any(|s| s.path == p) && p.starts_with("occupancy/")))
                    && !ALL.iter().any(|o| p.starts_with(&format!("raw/{}/", o.id)));
                assert!(p.starts_with(&own) || flat, "{p} is not under {own}");
            }
        }
    }

    #[test]
    fn tariffs_are_well_formed() {
        let mut fare_ids = HashSet::new();
        for r in ALL {
            for n in r.fare_networks {
                assert!(fare_ids.insert(n.id), "fare network {} twice", n.id);
            }
            for (n, t) in r.zone_tariffs() {
                assert!(r.fares.iter().any(|s| s.id == t.stops), "{}: no fare source {}", n.id, t.stops);
                assert!(t.double.iter().chain(t.double_alone).all(|z| t.rings.contains(z)), "{}", n.id);
                assert!(t.rings.iter().enumerate().all(|(i, z)| !t.rings[..i].contains(z)), "{}", n.id);
                assert!(!t.prices.is_empty() && t.currency.len() == 3, "{}", n.id);
                let days: Vec<_> = t.prices.iter().map(|p| crate::time::parse_date(p.from).expect("a day")).collect();
                assert!(days.windows(2).all(|w| w[0] < w[1]), "{}: price lists out of order", n.id);
                for p in t.prices {
                    assert!(!p.cents.is_empty() && p.cents.windows(2).all(|w| w[0] <= w[1]), "{} {}", n.id, p.from);
                    assert!(p.hours.first().is_some_and(|h| h.0 <= 1) && p.hours.windows(2).all(|w| w[0].0 < w[1].0 && w[0].1 <= w[1].1), "{} {}", n.id, p.from);
                    assert_eq!(p.short.is_some(), t.short_trip.is_some(), "{} {}: short trip", n.id, p.from);
                    assert!(p.short.is_none_or(|c| c < p.cents[0]), "{} {}", n.id, p.from);
                }
                for a in t.areas {
                    assert!(t.rings.contains(&a.ring) && a.or_border.iter().all(|z| t.rings.contains(z) && z != &a.ring), "{}", n.id);
                    assert!(a.stations.ends_with(':') && !a.place.is_empty(), "{}", n.id);
                }
                if let Some(s) = &t.short_trip {
                    assert!(s.fast_stops <= s.stops && s.minutes > 0 && !s.product.is_empty(), "{}", n.id);
                }
            }
        }
        assert!(matches!(CH.fare_networks, [FareNetwork { pricing: Pricing::Service { .. }, .. }]));
        assert_eq!(DE.zone_tariffs().map(|(n, _)| n.id).collect::<Vec<_>>(), ["mvv"]);
    }

    #[test]
    fn credits_once_each() {
        assert_eq!(
            CH.credit_lines(),
            [
                "Timetable and real-time data: opentransportdata.swiss",
                "Walking network: © OpenStreetMap contributors (ODbL)",
                "Base map and heights: © swisstopo",
                HOLIDAYS_CREDIT,
            ]
        );
        assert!(ALL.iter().all(|r| r.calendar.len() == 1 && r.calendar[0].format == "openholidays" && r.calendar[0].credit == HOLIDAYS_CREDIT));
        assert_eq!(credit_lines(&[&CH]), CH.credit_lines());
        let de_at = credit_lines(&[&DE, &AT]);
        assert!(de_at.iter().all(|c| !c.contains("swiss")), "{de_at:?}");
        assert_eq!(de_at.iter().filter(|c| c.contains("OpenStreetMap") && **c != HOLIDAYS_CREDIT).count(), 1);
        assert_eq!(de_at.iter().filter(|c| **c == HOLIDAYS_CREDIT).count(), 1);
        assert!(de_at.iter().any(|c| c.contains("DELFI")) && de_at.iter().any(|c| c.contains("BEV")));
        let all = credit_lines(ALL);
        assert_eq!(all[..4], CH.credit_lines()[..]);
        assert!(de_at.iter().all(|c| all.contains(c)));
    }

    #[test]
    fn the_file_parses_and_names_the_regions_countries() {
        let t = CH.inland.expect("a territory");
        let codes: Vec<String> = t.codes().iter().map(|c| String::from_utf8_lossy(c).into_owned()).collect();
        assert_eq!(codes, CH.countries);
        assert!(parse_territory(&t.raw[..t.raw.len() - 1]).is_err());
        assert!(parse_territory(b"KTERR1\0\0\x01\0\0\0").is_err());
    }

    #[test]
    fn stops_at_the_border() {
        let t = CH.inland.expect("a territory");
        assert_eq!(t.country(LatLon::NONE), None);
        for &(lat, lon, want) in &[
            (46.9480, 7.4474, Some(*b"ch")),
            (47.380855, 8.537436, Some(*b"ch")),
            (47.545929, 7.588816, Some(*b"ch")),
            (47.567309, 7.606916, Some(*b"ch")),
            (47.581254, 7.592148, Some(*b"ch")),
            (47.652550, 9.169077, Some(*b"ch")),
            (47.654892, 9.173335, Some(*b"ch")),
            (47.698284, 8.632756, Some(*b"ch")),
            (47.745627, 8.702169, Some(*b"ch")),
            (47.541610, 7.948842, Some(*b"ch")),
            (45.832170, 9.031446, Some(*b"ch")),
            (46.053252, 6.949879, Some(*b"ch")),
            (46.232723, 6.112038, Some(*b"ch")),
            (47.168414, 9.478637, Some(*b"ch")),
            (47.139365, 9.511041, Some(*b"li")),
            (47.168292, 9.507796, Some(*b"li")),
            (47.658752, 9.177315, None),
            (47.696150, 8.687697, None),
            (45.969394, 8.970603, None),
            (46.215819, 10.165677, None),
            (47.654886, 8.575372, None),
            (47.5990, 7.5320, None),
            (47.593965, 7.608416, None),
            (47.621371, 8.219522, None),
            (47.240979, 9.604104, None),
            (47.503003, 9.739624, None),
            (46.199344, 6.236401, None),
            (48.1400, 11.5580, None),
        ] {
            assert_eq!(t.country(LatLon::from_deg(lat, lon)), want, "{lat},{lon}");
        }
    }
}
