//! Regions an engine can be built for and their data sources (checked by the compiler; see `kante/docs/ARCHITECTURE.md`, "Regions in the code").
//!
//! Each region names its feeds, registries, live feeds, map extracts, address registers, terrain, search inputs,
//! calendars, fares, occupancy, bounds, features, and credits; `kante-server`'s `manifest::step_for` and
//! `kante/scripts/fetch/<region>.sh` read this table, and no build step branches on region id.
//! Paths: CH lives directly under `raw/` (and runtime `occupancy/occupancy.zip`); other regions live under `raw/<region>/<kind>/`.
//! Selection: `--regions` -> `KANTE_REGIONS` -> [`DEFAULT`] ([`select`]), always in [`ALL`] order; running engines infer regions via [`of_feed`].

use crate::{geo::LatLon, Mode};
use std::sync::OnceLock;

/// Credit for every region's holiday calendar (`Region::calendar`, OpenHolidays on OSM boundaries, ODbL).
pub const HOLIDAYS_CREDIT: &str = "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)";
const OSM_CREDIT: &str = "Walking network: © OpenStreetMap contributors (ODbL)";

/// Fare network for a region or sub-region (`Meta.regions[].fare_networks`, `Fare.network`; docs/regions.md, "Fares and passes").
#[derive(Debug)]
pub struct FareNetwork { pub id: &'static str, pub name: &'static str, pub pricing: Pricing }

#[derive(Debug)]
#[allow(clippy::large_enum_variant)]
pub enum Pricing {
    /// External fare service queried by the app (CH: transport.opendata.ch).
    Service { url: &'static str },
    /// Engine-priced ring/zone tariff (`GetFare`, `kante_core::fares`).
    Zones(ZoneTariff),
}

/// Concentric-ring zone tariff (MVV): pays each ring from innermost to outermost called stop once; border stops take the cheaper ring.
/// `stops`: [`Region::fares`] source id; `rings`: inside-out ("M", "1".."14"); `double`/`double_alone`: 2-zone rings; `prices`: oldest first.
#[derive(Debug)]
pub struct ZoneTariff {
    pub stops: &'static str, pub rings: &'static [&'static str], pub double: &'static [&'static str],
    pub double_alone: &'static [&'static str], pub currency: &'static str, pub product: &'static str,
    pub trips: TripRule, pub prices: &'static [PriceList], pub short_trip: Option<ShortTrip>, pub areas: &'static [ZoneArea],
}

/// Whole-area ring fallback (e.g. MVV zone M for Munich) for stations absent from the zone file; priced only when `ring` and each `or_border` yield the same fare.
#[derive(Debug)]
pub struct ZoneArea { pub stations: &'static str, pub place: &'static str, pub ring: &'static str, pub or_border: &'static [&'static str] }

/// Short-trip rule: `<= stops` calls after boarding (`<= fast_stops` on `fast_modes` or bus lines starting with `fast_lines`), `<= minutes` total; optional single-municipality non-fast bus rule except in `town_bus_except`.
#[derive(Debug)]
pub struct ShortTrip {
    pub product: &'static str, pub stops: u32, pub fast_stops: u32, pub fast_modes: &'static [Mode],
    pub fast_lines: &'static [&'static str], pub minutes: u32, pub town_bus_except: Option<&'static [&'static str]>,
}

/// Eligible trips: allowed `modes`, excluding inclusive GTFS `not_route_types` ranges and `Line::category` values in `not_categories`.
#[derive(Debug)]
pub struct TripRule { pub modes: &'static [Mode], pub not_route_types: &'static [(u16, u16)], pub not_categories: &'static [&'static str] }

impl TripRule {
    pub fn takes(&self, mode: Mode, route_type: u16, category: &str) -> bool {
        self.modes.contains(&mode)
            && !self.not_route_types.iter().any(|&(a, b)| (a..=b).contains(&route_type))
            && !self.not_categories.contains(&category)
    }
}

/// Tariff price list effective from `from` (`YYYY-MM-DD`): `cents` by zone count (1..=N, last clamps), validity `(min_zones, hours)` in order, optional `short` trip cents.
#[derive(Debug)]
pub struct PriceList { pub from: &'static str, pub source: &'static str, pub cents: &'static [u32], pub hours: &'static [(u32, u32)], pub short: Option<u32> }

/// Raw file or folder input under the data directory (`required`: fail build step if missing; empty `credit`: covered by region credits).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Source { pub id: &'static str, pub path: &'static str, pub format: &'static str, pub required: bool, pub credit: &'static str }

/// GTFS timetable feed (`id`: unique `[a-z0-9-]+`; `format`: `"gtfs-sloid"` or `"gtfs-ifopt"`; `countries`: owned lowercase ISO 3166-1 alpha-2).
/// `infer_continuations`: infer in-seat links from `block_id`/split trains (`false` for CH, whose `transfers.txt` states all).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FeedSource {
    pub id: &'static str, pub name: &'static str, pub path: &'static str, pub format: &'static str, pub required: bool,
    pub countries: &'static [&'static str], pub timezone: &'static str, pub credit: &'static str, pub infer_continuations: bool,
}

/// External line-colour table for `feed` (feed's own `route_color` wins; `format`: `"kante-colours"`, `"traewelling"`, `"gtfs-routes"`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ColourSource { pub id: &'static str, pub feed: &'static str, pub path: &'static str, pub format: &'static str, pub credit: &'static str }

/// Runtime live feed (`format`: `"siri-et"` or `"gtfs-rt"`; `key`: `(env_var, otd.json field)` fallback list; `check_version`: verify GTFS-RT `feed_version`).
/// Env vars (empty if unused): `replay_env` (replay file), `url_env` (override URL), `off_env` (`"0"` disables).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LiveSource {
    pub id: &'static str, pub feed: &'static str, pub format: &'static str, pub url: &'static str, pub credit: &'static str,
    pub key: &'static [(&'static str, &'static str)], pub poll: PollLimits, pub check_version: bool,
    pub replay_env: &'static str, pub url_env: &'static str, pub off_env: &'static str,
}

impl LiveSource {
    #[allow(clippy::too_many_arguments)]
    const fn new(
        id: &'static str, feed: &'static str, format: &'static str, url: &'static str, credit: &'static str,
        key: &'static [(&'static str, &'static str)], poll: (u32, u32, u32), check_version: bool, envs: [&'static str; 3],
    ) -> Self {
        Self {
            id, feed, format, url, credit, key,
            poll: PollLimits { interval_s: poll.0, min_interval_s: poll.1, per_day: poll.2 },
            check_version, replay_env: envs[0], url_env: envs[1], off_env: envs[2],
        }
    }
}

/// Publisher polling limits: nominal interval, minimum request spacing (seconds), and 24h request cap.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PollLimits { pub interval_s: u32, pub min_interval_s: u32, pub per_day: u32 }

/// Every live source in table order (defines [`TripLive::sources`](crate::TripLive::sources) bit positions via [`live_bit`]).
pub fn live_sources() -> impl Iterator<Item = &'static LiveSource> { ALL.iter().flat_map(|r| r.live.iter()) }

/// Bit for live source `id` in `TripLive::sources` (1 = `SOURCE_SIRI_ET`, 2 = `SOURCE_GTFS_RT`, then others; 0 if unknown).
pub fn live_bit(id: &str) -> u8 { live_sources().position(|l| l.id == id).filter(|&i| i < 8).map_or(0, |i| 1 << i) }

/// Region feature flags (`Region::features`, `Meta.regions[].features`; docs/regions.md, "What each region has").
pub mod feature {
    pub const LIVE: &str = "live"; pub const PLATFORMS: &str = "platforms"; pub const FORMATION: &str = "formation";
    pub const OCCUPANCY: &str = "occupancy"; pub const FARE: &str = "fare"; pub const WALK: &str = "walk";
    pub const ADDRESSES: &str = "addresses"; pub const HILLS: &str = "hills"; pub const SEARCH: &str = "search";
}

/// Place-index build policy (defaults describe a standalone OSM extract with no register).
/// `file_groups`: `(state_code, file_stems)`; `large_map_cuts`: `[east, north]` partition cuts (first strictly above-right owns point; last covers rest).
#[derive(Clone, Copy, Debug)]
pub struct SearchPolicy {
    pub streets_by_postcode: bool, pub house_merge_m: f32, pub map_number_spelling: bool, pub unnamed_services: bool,
    pub postcode_digits: Option<usize>, pub municipal_titles: bool, pub allow_register_failure: bool,
    pub file_groups: &'static [(&'static str, &'static [&'static str])], pub large_map_cuts: &'static [[f64; 2]],
}

impl SearchPolicy {
    pub const DEFAULT: Self = Self {
        streets_by_postcode: false, house_merge_m: 100., map_number_spelling: false, unnamed_services: false,
        postcode_digits: None, municipal_titles: false, allow_register_failure: false, file_groups: &[], large_map_cuts: &[],
    };
    /// Shared baseline for DE and AT register-backed place indexes.
    const DACH: Self = Self {
        streets_by_postcode: true, house_merge_m: 50., map_number_spelling: true, unnamed_services: true, ..Self::DEFAULT
    };
}

/// Declarative region definition: identity, `[west, south, east, north]` bounds, build/runtime sources, search policy,
/// optional [`Territory`] cabotage/inland rule (`PATTERN_INLAND`, kante/docs/JOIN.md, "Rides inside a region"), features, and base credits.
#[derive(Debug)]
pub struct Region {
    pub id: &'static str, pub name: &'static str, pub countries: &'static [&'static str], pub bounds: [f64; 4],
    pub feeds: &'static [FeedSource], pub colours: &'static [ColourSource], pub registries: &'static [Source],
    pub live: &'static [LiveSource], pub extracts: &'static [Source], pub registers: &'static [Source],
    pub terrain: &'static [Source], pub search: &'static [Source], pub calendar: &'static [Source],
    pub fares: &'static [Source], pub fare_networks: &'static [FareNetwork], pub occupancy: &'static [Source],
    pub search_policy: SearchPolicy, pub inland: Option<&'static Territory>,
    pub features: &'static [&'static str], pub credits: &'static [&'static str],
}

impl Region {
    const EMPTY: Self = Self {
        id: "", name: "", countries: &[], bounds: [0.0; 4], feeds: &[], colours: &[], registries: &[], live: &[],
        extracts: &[], registers: &[], terrain: &[], search: &[], calendar: &[], fares: &[], fare_networks: &[],
        occupancy: &[], search_policy: SearchPolicy::DEFAULT, inland: None, features: &[], credits: &[],
    };

    /// Raw non-feed inputs by kind (`registry`, `extract`, `register`, `terrain`, `search`, `calendar`, `fares`, `occupancy`).
    pub fn sources(&self) -> [(&'static str, &'static [Source]); 8] {
        [
            ("registry", self.registries), ("extract", self.extracts), ("register", self.registers), ("terrain", self.terrain),
            ("search", self.search), ("calendar", self.calendar), ("fares", self.fares), ("occupancy", self.occupancy),
        ]
    }

    /// Zone tariffs with their owning [`FareNetwork`].
    pub fn zone_tariffs(&self) -> impl Iterator<Item = (&'static FareNetwork, &'static ZoneTariff)> {
        self.fare_networks.iter().filter_map(|n| match &n.pricing { Pricing::Zones(t) => Some((n, t)), Pricing::Service { .. } => None })
    }

    /// Deduplicated credit lines for this region in table order.
    pub fn credit_lines(&self) -> Vec<&'static str> {
        dedup_credits(
            self.credits.iter().copied()
                .chain(self.feeds.iter().map(|f| f.credit)).chain(self.colours.iter().map(|c| c.credit))
                .chain(self.live.iter().map(|l| l.credit))
                .chain(self.sources().into_iter().flat_map(|(_, v)| v.iter().map(|s| s.credit))),
        )
    }
}

fn dedup_credits(it: impl Iterator<Item = &'static str>) -> Vec<&'static str> {
    let mut out = Vec::new();
    for c in it { if !c.is_empty() && !out.contains(&c) { out.push(c); } }
    out
}

/// All regions in build/join order; defaults and env var name (`KANTE_REGIONS`).
pub static ALL: &[&Region] = &[&CH, &DE, &AT];
pub const DEFAULT: &str = "ch";
pub const ENV: &str = "KANTE_REGIONS";

pub fn by_id(id: &str) -> Option<&'static Region> { ALL.iter().copied().find(|r| r.id == id) }

/// Parses a comma-separated region list (`"ch,de,at"`), deduplicated in [`ALL`] order.
pub fn parse(list: &str) -> Result<Vec<&'static Region>, String> {
    let ids: Vec<&str> = list.split(',').map(str::trim).filter(|s| !s.is_empty()).collect();
    if let Some(bad) = ids.iter().find(|id| by_id(id).is_none()) {
        return Err(format!("no region {bad:?} (regions: {})", ALL.iter().map(|r| r.id).collect::<Vec<_>>().join(", ")));
    }
    if ids.is_empty() { return Err("no region named".to_string()); }
    Ok(ALL.iter().copied().filter(|r| ids.contains(&r.id)).collect())
}

/// Regions to build: `--regions` option -> `KANTE_REGIONS` -> [`DEFAULT`].
pub fn select(option: Option<&str>) -> Result<Vec<&'static Region>, String> {
    let env = std::env::var(ENV).ok().filter(|s| !s.trim().is_empty());
    parse(option.or(env.as_deref()).unwrap_or(DEFAULT))
}

/// 1-based timetable inland code (`<= 15`, `kante_core::inland_of`), or 0 if the region has no `inland` territory.
pub fn inland_code(region: &Region) -> u8 {
    match (region.inland, ALL.iter().position(|r| r.id == region.id)) { (Some(_), Some(i)) => i as u8 + 1, _ => 0 }
}

/// Region and [`FeedSource`] matching `feed_id`.
pub fn of_feed(feed_id: &str) -> Option<(&'static Region, &'static FeedSource)> {
    ALL.iter().find_map(|r| r.feeds.iter().find(|f| f.id == feed_id).map(|f| (*r, f)))
}

/// Region owning lowercase ISO country `code` (e.g. `"li"` -> `CH`).
pub fn of_country(code: &str) -> Option<&'static Region> { ALL.iter().copied().find(|r| r.countries.contains(&code)) }

/// Deduplicated credit lines across `regions` in table order.
pub fn credit_lines(regions: &[&Region]) -> Vec<&'static str> { dedup_credits(regions.iter().flat_map(|r| r.credit_lines())) }

// ------------------------------------------------------------------ territory

const TERR_MAGIC: &[u8; 8] = b"KTERR1\0\0";
/// Latitude bands for fast point-in-polygon edge lookup.
const BANDS: usize = 4096;

/// Exact country border polygons for [`Region::inland`], lazily parsed from `"KTERR1\0\0"` binary data
/// (`u32` countries; per country: `[u8; 2]` lowercase ISO + `u16` rings; per ring: `u32` pts + `[i32; 2]` lat/lon * 1e7, open, even-odd rule).
/// Used instead of overlapping boxes or registry ids (CH/LI from swisstopo swissBOUNDARIES3D, with Büsingen/Campione holes).
pub struct Territory { raw: &'static [u8], countries: OnceLock<Vec<Country>> }

struct Country {
    code: [u8; 2],
    bounds: [i32; 4], // [south, west, north, east] in degrees * 1e7
    off: Vec<u32>,    // BANDS + 1 prefix offsets into `edges`
    edges: Vec<[f64; 4]>, // [alat, alon, blat, blon] in degrees
}

impl Territory {
    pub const fn new(raw: &'static [u8]) -> Territory { Territory { raw, countries: OnceLock::new() } }
    fn countries(&self) -> &[Country] {
        self.countries.get_or_init(|| parse_territory(self.raw).expect("the checked-in territory file parses (a test holds it to that)"))
    }
    /// Country code containing `p` (`"ch"`, `"li"`), or `None` outside / for `LatLon::NONE`.
    pub fn country(&self, p: LatLon) -> Option<[u8; 2]> {
        (!p.is_none()).then(|| self.countries().iter().find(|c| c.contains(p)).map(|c| c.code)).flatten()
    }
    pub fn contains(&self, p: LatLon) -> bool { self.country(p).is_some() }
    pub fn codes(&self) -> Vec<[u8; 2]> { self.countries().iter().map(|c| c.code).collect() }
}

impl std::fmt::Debug for Territory {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { write!(f, "Territory({} bytes)", self.raw.len()) }
}

impl Country {
    fn band(&self, lat: i32) -> usize {
        let span = (self.bounds[2] as i64 - self.bounds[0] as i64).max(1);
        (((lat as i64 - self.bounds[0] as i64) * BANDS as i64 / span).clamp(0, BANDS as i64 - 1)) as usize
    }

    fn contains(&self, p: LatLon) -> bool {
        let [s, w, n, e] = self.bounds;
        if p.lat < s || p.lat > n || p.lon < w || p.lon > e { return false; }
        let ((lat, lon), b, mut inside) = ((p.lat_deg(), p.lon_deg()), self.band(p.lat), false);
        // Even-odd ray cast east; vertices on the ray's latitude belong to the edge above.
        for &[alat, alon, blat, blon] in &self.edges[self.off[b] as usize..self.off[b + 1] as usize] {
            if (alat > lat) != (blat > lat) && lon < alon + (lat - alat) / (blat - alat) * (blon - alon) { inside = !inside; }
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
    let (u32_le, i32_le) = (|b: &[u8]| u32::from_le_bytes(b.try_into().expect("4 bytes")), |b: &[u8]| i32::from_le_bytes(b.try_into().expect("4 bytes")));
    if take(8)? != TERR_MAGIC { return Err("not a territory file".into()); }
    let mut out = Vec::new();
    for _ in 0..u32_le(take(4)?) {
        let head = take(4)?;
        let (code, n_rings) = ([head[0], head[1]], u16::from_le_bytes([head[2], head[3]]));
        if !code.iter().all(u8::is_ascii_lowercase) || n_rings == 0 {
            return Err(format!("country {:?} with {n_rings} rings", String::from_utf8_lossy(&code)));
        }
        let (mut rings, mut bounds) = (Vec::with_capacity(n_rings as usize), [i32::MAX, i32::MAX, i32::MIN, i32::MIN]);
        for _ in 0..n_rings {
            let n = u32_le(take(4)?) as usize;
            if n < 3 { return Err(format!("a ring of {n} points")); }
            rings.push(take(8 * n)?.as_chunks::<8>().0.iter().map(|c| {
                let (la, lo) = (i32_le(&c[..4]), i32_le(&c[4..]));
                bounds = [bounds[0].min(la), bounds[1].min(lo), bounds[2].max(la), bounds[3].max(lo)];
                (la, lo)
            }).collect::<Vec<_>>());
        }
        let (mut c, mut banded) = (Country { code, bounds, off: vec![0; BANDS + 1], edges: Vec::new() }, Vec::new());
        for ring in &rings {
            for (i, &a) in ring.iter().enumerate() {
                let b = ring[(i + 1) % ring.len()];
                if a.0 != b.0 { // skip horizontal edges (never crossed by eastward ray)
                    let edge = [a.0 as f64 * 1e-7, a.1 as f64 * 1e-7, b.0 as f64 * 1e-7, b.1 as f64 * 1e-7];
                    banded.extend((c.band(a.0.min(b.0))..=c.band(a.0.max(b.0))).map(|band| (band as u32, edge)));
                }
            }
        }
        banded.sort_by_key(|e| e.0);
        for &(band, _) in &banded { c.off[band as usize + 1] += 1; }
        for b in 0..BANDS { c.off[b + 1] += c.off[b]; }
        c.edges = banded.into_iter().map(|e| e.1).collect();
        out.push(c);
    }
    if at != raw.len() { return Err(format!("{} bytes after the last country", raw.len() - at)); }
    Ok(out)
}

// ------------------------------------------------------------------ declarative region table

const fn src(id: &'static str, path: &'static str, format: &'static str, credit: &'static str) -> Source {
    Source { id, path, format, required: false, credit }
}
const fn req_src(id: &'static str, path: &'static str, format: &'static str, credit: &'static str) -> Source {
    Source { id, path, format, required: true, credit }
}
const fn col(id: &'static str, feed: &'static str, path: &'static str, format: &'static str, credit: &'static str) -> ColourSource {
    ColourSource { id, feed, path, format, credit }
}
const fn mvo(id: &'static str, name: &'static str, path: &'static str) -> FeedSource {
    FeedSource { id, name, path, format: "gtfs-ifopt", required: false, countries: &["at"], timezone: "Europe/Vienna", credit: MVO_CREDIT, infer_continuations: true }
}

/// CH/LI border polygon: swisstopo swissBOUNDARIES3D, edition 2026-01, every vertex.
static CH_TERRITORY: Territory = Territory::new(include_bytes!("region/ch.territory"));
/// Required attribution for Austrian national feeds (read 2026-12-14 on data.mobilitaetsverbuende.at).
const MVO_CREDIT: &str = "Timetable: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at";

/// Switzerland & Liechtenstein: inputs sit directly under `raw/` (and runtime `occupancy/occupancy.zip`).
pub static CH: Region = Region {
    id: "ch", name: "Switzerland and Liechtenstein", countries: &["ch", "li"], bounds: [5.7, 45.6, 10.7, 48.0],
    feeds: &[FeedSource {
        id: "ch", name: "opentransportdata.swiss", path: "raw/gtfs/gtfs.zip", format: "gtfs-sloid", required: true,
        countries: &["ch", "li"], timezone: "Europe/Zurich", credit: "Timetable and real-time data: opentransportdata.swiss",
        infer_continuations: false, // CH transfers.txt states all continuations
    }],
    // Operator/OSM line colours (tools/build-line-colors.mts -> tools/line-colors.tsv; docs/line-colours.md).
    colours: &[col("ch-lines", "ch", "raw/colours/ch-lines.tsv", "kante-colours", "")],
    registries: &[src("atlas", "raw/atlas", "atlas", "")],
    live: &[
        // SIRI-ET: limit 2/min & 3000/day (60 s = 1440/day leaves retry headroom).
        LiveSource::new("siri-et", "ch", "siri-et", "https://api.opentransportdata.swiss/la/siri-et", "",
            &[("KANTE_OTD_KEY", "siri-et")], (60, 30, 3000), false, ["KANTE_RT_FILE", "", ""]),
        // GTFS-RT: regenerated every 30 s; 32 s stays within both documented limits.
        LiveSource::new("gtfs-rt", "ch", "gtfs-rt", "https://api.opentransportdata.swiss/la/gtfs-rt", "",
            &[("KANTE_OTD_GTFS_RT_KEY", "gtfs-rt"), ("KANTE_OTD_KEY", "siri-et")], (32, 30, 2800), true, ["KANTE_RT_GTFS_FILE", "", ""]),
    ],
    extracts: &[
        src("switzerland", "raw/osm/switzerland-latest.osm.pbf", "pbf", ""),
        src("liechtenstein", "raw/osm/liechtenstein-latest.osm.pbf", "pbf", ""),
        src("border", "raw/osm/border", "pbf-cuts", ""), // border extracts cut by `kante clip`
    ],
    registers: &[req_src("gwr", "raw/register/adr.csv.zip", "ch-register", "")],
    terrain: &[src("swissaltiregio", "raw/dem/swissaltiregio.tif", "cog-lv95", ""), src("swissaltiregio-url", "raw/dem/URL", "cog-lv95-url", "")],
    search_policy: SearchPolicy { allow_register_failure: true, ..SearchPolicy::DEFAULT },
    search: &[
        src("localities", "raw/localities/plz.csv.zip", "ch-localities", ""),
        src("names", "raw/names/swissnames3d.csv.zip", "swissnames3d", ""),
        src("pictures", "raw/wikidata/pictures.tsv", "wikidata-pictures", ""),
    ],
    calendar: &[src("openholidays", "raw/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    occupancy: &[src("forecast", "occupancy/occupancy.zip", "otd-occupancy", "")], // daily ZIP refreshed at runtime
    fare_networks: &[FareNetwork { id: "ch", name: "transport.opendata.ch", pricing: Pricing::Service { url: "https://transport.opendata.ch/v1/fare" } }],
    inland: Some(&CH_TERRITORY),
    features: &[
        feature::LIVE, feature::PLATFORMS, feature::FORMATION, feature::OCCUPANCY, feature::FARE,
        feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH,
    ],
    credits: &["Timetable and real-time data: opentransportdata.swiss", OSM_CREDIT, "Base map and heights: © swisstopo"],
    ..Region::EMPTY
};

/// MVV (Munich) concentric-ring tariff (M = 2 zones, 1 alone = 2 zones, rings M..=14; manual price lists, docs/regions.md "Fares and passes").
const MVV: FareNetwork = FareNetwork {
    id: "mvv", name: "MVV",
    pricing: Pricing::Zones(ZoneTariff {
        stops: "mvv-zones",
        rings: &["M", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14"],
        double: &["M"], double_alone: &["1"], currency: "EUR", product: "single ticket",
        // S/U-Bahn, tram, bus, regional rail; excludes long-distance rail and coaches.
        trips: TripRule {
            modes: &[Mode::Rail, Mode::Metro, Mode::Tram, Mode::Bus, Mode::OnDemand],
            not_route_types: &[(101, 105), (200, 209)],
            not_categories: &["ICE", "IC", "EC", "ECE", "ECM", "EN", "NJ", "RJ", "RJX", "FLX", "TGV", "THA"],
        },
        // "Einzelfahrt Erwachsene" (mvv-muenchen.de/tickets-abos-preise/einzelfahrkarte/: 2h for <=2z, 3h from 3z, 5h from 7z).
        prices: &[
            PriceList {
                from: "2026-01-01", source: "MVV-Tickets Preisübersicht, gültig ab 1. Januar 2026 (Stand 08.05.2026)",
                cents: &[270, 420, 640, 860, 1070, 1290, 1510, 1680, 1870, 2040, 2220, 2380, 2550, 2710],
                hours: &[(1, 2), (3, 3), (7, 5)], short: Some(210),
            },
            PriceList {
                from: "2027-01-01", source: "MVV-Tickets Preisübersicht, gültig ab 1. Januar 2027 (Stand 18.09.2026)",
                cents: &[270, 420, 640, 860, 1070, 1290, 1510, 1680, 1890, 2100, 2310, 2520, 2730, 2940],
                hours: &[(1, 2), (3, 3), (7, 5)], short: Some(210),
            },
        ],
        // "Kurzstrecke": <=4 stops (<=2 fast: S/U/regional/ExpressBus X*), 60 min; single-municipality non-fast bus outside München.
        short_trip: Some(ShortTrip {
            product: "short trip", stops: 4, fast_stops: 2, fast_modes: &[Mode::Rail, Mode::Metro],
            fast_lines: &["X"], minutes: 60, town_bus_except: Some(&["München"]),
        }),
        // MVV-Gemeinschaftstarif 2026 Teil B 1.2 (1): Munich (DHID district 09162) is zone M or border M/1 (471/1151 stops on M/1).
        areas: &[ZoneArea { stations: "de:09162:", place: "München", ring: "M", or_border: &["1"] }],
    }),
};

/// Germany (sources in docs/regions.md).
pub static DE: Region = Region {
    id: "de", name: "Germany", countries: &["de"], bounds: [5.8, 47.2, 15.1, 55.1],
    feeds: &[FeedSource {
        id: "delfi", name: "DELFI e.V.", path: "raw/de/gtfs/delfi.zip", format: "gtfs-ifopt", required: true,
        countries: &["de"], timezone: "Europe/Berlin", credit: "Timetable: DELFI e.V. (CC BY 4.0)", infer_continuations: true,
    }],
    colours: &[col("traewelling", "delfi", "raw/de/colours/line-colors.csv", "traewelling", "Line colours: Träwelling (CC0)")],
    // zHV stops/platforms, then EVA numbers in priority order: DB OpenStation (CC0, by DHID), Wikidata IBNR P954 (CC0).
    registries: &[
        src("zhv", "raw/de/registry/zhv.zip", "zhv", "Stops and platforms: zHV, DELFI e.V. (CC BY 4.0)"),
        src("openstation", "raw/de/registry/openstation.xml.gz", "netex-openstation", ""),
        src("ibnr", "raw/de/registry/ibnr.tsv", "wikidata-ibnr", ""),
    ],
    live: &[LiveSource::new("delfi-rt", "delfi", "gtfs-rt", "https://germany.motis-project.org/gtfsrt",
        "Real-time data: DELFI e.V. (CC BY-SA 4.0)", &[], (60, 30, 1800), false,
        ["KANTE_RT_DELFI_FILE", "KANTE_RT_DELFI_URL", "KANTE_RT_DELFI"])],
    extracts: &[src("osm", "raw/de/osm/germany-latest.osm.pbf", "pbf", "")],
    // State house-coordinate zips (all except BY, which uses OSM; NI/TH are INSPIRE; NW/BE dl-de/zero-2-0, HE licence-free).
    registers: &[src(
        "hauskoordinaten", "raw/de/register", "de-register",
        "Addresses: © GeoBasis-DE / LGL BW, LVermGeo RP, GeoSN, LVermGeo LSA, LGV HH, GeoInformation Bremen, LAiV MV, LVermGeo SH, LGB, LVGL, LGLN (2026) (dl-de/by-2-0, CC BY 4.0); © GDI-Th (CC BY 4.0)",
    )],
    terrain: &[src("mapterhorn", "raw/de/dem/URL", "pmtiles-terrarium-url", "Heights: Mapterhorn, from the states' terrain models (© GeoBasis-DE)")],
    search_policy: SearchPolicy {
        postcode_digits: Some(5), municipal_titles: true,
        file_groups: &[
            ("DE-BW", &["bw", "baden-wuerttemberg", "freiburg-regbez", "karlsruhe-regbez", "stuttgart-regbez", "tuebingen-regbez"]),
            ("DE-BY", &["by", "bayern", "oberbayern", "niederbayern", "oberpfalz", "oberfranken", "mittelfranken", "unterfranken", "schwaben"]),
            ("DE-BE", &["be", "berlin", "HKO_EPSG25833"]),
            ("DE-BB", &["bb", "brandenburg"]), ("DE-HB", &["hb", "bremen"]), ("DE-HH", &["hh", "hamburg"]),
            ("DE-HE", &["he", "hessen"]), ("DE-MV", &["mv", "mecklenburg-vorpommern"]), ("DE-NI", &["ni", "niedersachsen"]),
            ("DE-NW", &["nw", "nordrhein-westfalen", "nrw", "gebref_EPSG25832_ASCII", "arnsberg-regbez", "detmold-regbez", "duesseldorf-regbez", "koeln-regbez", "muenster-regbez"]),
            ("DE-RP", &["rp", "rheinland-pfalz"]), ("DE-SL", &["sl", "saarland"]), ("DE-SN", &["sn", "sachsen"]),
            ("DE-ST", &["st", "sachsen-anhalt"]), ("DE-SH", &["sh", "schleswig-holstein"]), ("DE-TH", &["th", "thueringen"]),
        ],
        // Preserve Rhine/Ruhr partition boundaries and order for stable address ids.
        large_map_cuts: &[[10.0, 49.6], [180., 49.6], [8.0, 51.2], [8.0, 52.0], [11.5, 52.0], [180., 52.0], [10.8, 90.]],
        ..SearchPolicy::DACH
    },
    search: &[src("pictures", "raw/de/search/pictures.tsv", "wikidata-pictures", "")],
    calendar: &[src("openholidays", "raw/de/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    fares: &[src("mvv-zones", "raw/de/fares/mvv", "mvv-zones", "Fare zones: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY")],
    fare_networks: &[MVV],
    occupancy: &[src("mvv-regionalbus", "raw/de/occupancy/mvv-regionalbus", "mvv-load", "Occupancy of regional buses: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY 4.0")],
    features: &[
        feature::LIVE, feature::PLATFORMS, feature::OCCUPANCY, feature::FARE,
        feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH,
    ],
    credits: &[OSM_CREDIT],
    ..Region::EMPTY
};

/// Austria (sources in docs/regions.md; MVO feeds require an account, so all feeds are optional).
pub static AT: Region = Region {
    id: "at", name: "Austria", countries: &["at"], bounds: [9.5, 46.3, 17.2, 49.1],
    // National non-overlapping sets (kante/docs/JOIN.md, "Austria's national feeds"): rail first, then regional associations.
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
    colours: &[col("wienerlinien", "mvo-vor", "raw/at/colours/wienerlinien.zip", "gtfs-routes", "Line colours of Vienna: Wiener Linien (CC BY 4.0)")],
    // MVO stop register (+ extids_obb EVA), ÖBB-Infrastruktur tracks/min transfer times, Wikidata IBNR (P954, CC0).
    registries: &[
        src("mvo-stops", "raw/at/registry/mvo-stops.csv.zip", "mvo-stops", "Stops: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at"),
        src("oebb-infra", "raw/at/registry/oebb-infra.zip", "netex-oebb-infra", "Tracks and change times: Data source: ÖBB-Infrastruktur AG (CC BY 3.0 AT)"),
        src("ibnr", "raw/at/registry/ibnr.tsv", "wikidata-ibnr", ""),
    ],
    extracts: &[src("osm", "raw/at/osm/austria-latest.osm.pbf", "pbf", "")],
    registers: &[src("bev", "raw/at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip", "at-bev", "Addresses: © BEV (CC BY 4.0)")],
    terrain: &[src("mapterhorn", "raw/at/dem/URL", "pmtiles-terrarium-url", "Heights: Mapterhorn, from BEV's and the states' terrain models (CC BY 4.0)")],
    search_policy: SearchPolicy { postcode_digits: Some(4), ..SearchPolicy::DACH },
    search: &[src("pictures", "raw/at/search/pictures.tsv", "wikidata-pictures", "")],
    calendar: &[src("openholidays", "raw/at/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    features: &[feature::PLATFORMS, feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH],
    credits: &[OSM_CREDIT],
    ..Region::EMPTY
};

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn parse_order_and_credits() {
        let ids = |l: &str| parse(l).map(|v| v.iter().map(|r| r.id).collect::<Vec<_>>());
        assert_eq!((ids(DEFAULT).unwrap(), ids("at, ch,de,ch").unwrap(), ids("de").unwrap()), (vec![DEFAULT], vec!["ch", "de", "at"], vec!["de"]));
        assert_eq!((of_country("li").map(|r| r.id), of_country("fr").map(|r| r.id), ids("at,de").unwrap()), (Some("ch"), None, ids("de,at").unwrap()));
        assert!(ids("ch,fr").unwrap_err().contains("\"fr\"") && ids(" , ").is_err());

        assert_eq!(CH.credit_lines(), ["Timetable and real-time data: opentransportdata.swiss", OSM_CREDIT, "Base map and heights: © swisstopo", HOLIDAYS_CREDIT]);
        assert!(ALL.iter().all(|r| r.calendar.len() == 1 && r.calendar[0].format == "openholidays" && r.calendar[0].credit == HOLIDAYS_CREDIT));
        assert_eq!(credit_lines(&[&CH]), CH.credit_lines());
        let de_at = credit_lines(&[&DE, &AT]);
        assert!(de_at.iter().all(|c| !c.contains("swiss")), "{de_at:?}");
        assert_eq!((de_at.iter().filter(|c| c.contains("OpenStreetMap") && **c != HOLIDAYS_CREDIT).count(), de_at.iter().filter(|c| **c == HOLIDAYS_CREDIT).count()), (1, 1));
        assert!(de_at.iter().any(|c| c.contains("DELFI")) && de_at.iter().any(|c| c.contains("BEV")));
        let all = credit_lines(ALL);
        assert_eq!(all[..4], CH.credit_lines()[..]);
        assert!(de_at.iter().all(|c| all.contains(c)));
    }

    /// Ids, paths, live sources, and zone tariffs are well-formed and unique across the table.
    #[test]
    fn table_live_and_tariffs_well_formed() {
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

        let (mut feeds, mut paths, mut fare_ids) = (HashSet::new(), HashSet::new(), HashSet::new());
        for r in ALL {
            assert!(r.bounds[0] < r.bounds[2] && r.bounds[1] < r.bounds[3], "{}", r.id);
            assert!(inland_code(r) <= 15 && (inland_code(r) != 0) == r.inland.is_some(), "{}", r.id);
            assert!(of_country(r.countries[0]).is_some_and(|o| o.id == r.id), "{}", r.id);
            for f in r.feeds {
                assert!(["gtfs-sloid", "gtfs-ifopt"].contains(&f.format) && feeds.insert(f.id), "{}: {}", f.id, f.format);
                assert!(f.id.bytes().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-'), "{}", f.id);
                assert_eq!(of_feed(f.id).map(|(x, _)| x.id), Some(r.id));
            }
            for l in r.live { assert!(r.feeds.iter().any(|f| f.id == l.feed), "{}: live feed {} of no timetable feed", r.id, l.id); }
            for c in r.colours {
                assert!(r.feeds.iter().any(|f| f.id == c.feed) && !c.path.is_empty(), "{}: {}", r.id, c.id);
                assert!(["kante-colours", "traewelling", "gtfs-routes"].contains(&c.format), "{}: {}", c.id, c.format);
            }
            for p in r.feeds.iter().map(|f| f.path).chain(r.colours.iter().map(|c| c.path)).chain(r.sources().into_iter().flat_map(|(_, v)| v.iter().map(|s| s.path))) {
                assert!(paths.insert(p), "{p} twice");
                let own = format!("raw/{}/", r.id);
                let flat = r.id == CH.id
                    && (p.starts_with("raw/") || (r.occupancy.iter().any(|s| s.path == p) && p.starts_with("occupancy/")))
                    && !ALL.iter().any(|o| p.starts_with(&format!("raw/{}/", o.id)));
                assert!(p.starts_with(&own) || flat, "{p} is not under {own}");
            }
            for n in r.fare_networks { assert!(fare_ids.insert(n.id), "fare network {} twice", n.id); }
            for (n, t) in r.zone_tariffs() {
                assert!(r.fares.iter().any(|s| s.id == t.stops), "{}: no fare source {}", n.id, t.stops);
                assert!(t.double.iter().chain(t.double_alone).all(|z| t.rings.contains(z)) && t.rings.iter().enumerate().all(|(i, z)| !t.rings[..i].contains(z)), "{}", n.id);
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
                    assert!(t.rings.contains(&a.ring) && a.or_border.iter().all(|z| t.rings.contains(z) && z != &a.ring) && a.stations.ends_with(':') && !a.place.is_empty(), "{}", n.id);
                }
                if let Some(s) = &t.short_trip { assert!(s.fast_stops <= s.stops && s.minutes > 0 && !s.product.is_empty(), "{}", n.id); }
            }
        }
        assert!(matches!(CH.fare_networks, [FareNetwork { pricing: Pricing::Service { .. }, .. }]));
        assert_eq!(DE.zone_tariffs().map(|(n, _)| n.id).collect::<Vec<_>>(), ["mvv"]);
    }

    /// The checked-in territory file parses, matches Switzerland/Liechtenstein, and classifies border stops.
    #[test]
    fn territory_parse_and_border_stops() {
        let t = CH.inland.expect("a territory");
        let codes: Vec<String> = t.codes().iter().map(|c| String::from_utf8_lossy(c).into_owned()).collect();
        assert_eq!(codes, CH.countries);
        assert!(parse_territory(&t.raw[..t.raw.len() - 1]).is_err() && parse_territory(b"KTERR1\0\0\x01\0\0\0").is_err() && t.country(LatLon::NONE).is_none());

        // CH: Bern, Zurich Bus, Basel SBB/Bad Bf/Kleinhüningen, Kreuzlingen/Hauptzoll, Schaffhausen, Thayngen, Stein-Säckingen, Chiasso, Le Châtelard-Frontière, Genève-Aéroport, Buchs SG
        let ch = [
            (46.9480, 7.4474), (47.380855, 8.537436), (47.545929, 7.588816), (47.567309, 7.606916), (47.581254, 7.592148),
            (47.652550, 9.169077), (47.654892, 9.173335), (47.698284, 8.632756), (47.745627, 8.702169), (47.541610, 7.948842),
            (45.832170, 9.031446), (46.053252, 6.949879), (46.232723, 6.112038), (47.168414, 9.478637),
        ];
        // LI: Vaduz (Rheinparkstadion), Schaan-Vaduz
        let li = [(47.139365, 9.511041), (47.168292, 9.507796)];
        // Out: Konstanz, Büsingen, Campione, Tirano, Jestetten, EuroAirport, Weil am Rhein, Waldshut, Feldkirch, Bregenz, Annemasse, München
        let out = [
            (47.658752, 9.177315), (47.696150, 8.687697), (45.969394, 8.970603), (46.215819, 10.165677), (47.654886, 8.575372),
            (47.5990, 7.5320), (47.593965, 7.608416), (47.621371, 8.219522), (47.240979, 9.604104), (47.503003, 9.739624),
            (46.199344, 6.236401), (48.1400, 11.5580),
        ];
        for (pts, want) in [(&ch[..], Some(*b"ch")), (&li[..], Some(*b"li")), (&out[..], None)] {
            for &(lat, lon) in pts { assert_eq!(t.country(LatLon::from_deg(lat, lon)), want, "{lat},{lon}"); }
        }
    }
}
