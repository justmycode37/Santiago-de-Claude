//! The regions an engine can be built for, and what each is made from: one table, in code (no file to parse, and
//! the compiler checks every line). How it is read: `kante/docs/ARCHITECTURE.md`, "Regions in the code".
//!
//! A region is a country, or countries that come as one (Switzerland with Liechtenstein). It names its timetable
//! feeds, its stop registry, its live feeds, its map extracts, its address registers, its terrain model and its
//! search inputs, each as a path under the data directory, and what the engine says about it (bounds, credits, what
//! it can have). To add an input, add a line to the region's definition in this file,
//! in the list of its kind: the build's manifest then knows it (`kante-server`'s `manifest::step_for`), and
//! `kante/scripts/fetch/<region>.sh` fetches it.
//!
//! **A region is a region.** What a build reads, and what the engine built from it serves and credits, are the
//! selected regions' lines and nothing else: a step's raw inputs, the importer and the registry of a feed
//! ([`FeedSource::format`], [`Source::format`]), what must be there ([`FeedSource::required`],
//! [`Source::required`]), the terrain models, the credits. No step asks which region it is reading.
//!
//! **Paths.** Switzerland's inputs are straight under `raw/` (`raw/gtfs/gtfs.zip`, `raw/atlas`,
//! `raw/osm/switzerland-latest.osm.pbf`, …), where hosts have had them. Every other region's are under
//! `raw/<region>/<kind>/…` (`raw/de/gtfs/delfi.zip`), the kinds named as Switzerland's folders are: `gtfs`,
//! `registry`, `osm`, `register`, `dem`, `search`, `calendar`, `fares`, `occupancy`. One input is read by the running
//! engine, not the build, and is fetched while it runs: Switzerland's occupancy forecast, straight under the data
//! directory (`occupancy/occupancy.zip`), where hosts have had it.
//!
//! **Which regions.** `kante build --regions ch,de,at`, else `KANTE_REGIONS`, else [`DEFAULT`]: [`select`]. The order
//! is the table's, whatever the option's, so that a timetable's stops and trips do not depend on how the option was
//! written. A running engine does not read the option: it covers the regions whose feeds its timetable was made from
//! ([`of_feed`]).

use crate::{geo::LatLon, Mode};
use std::sync::OnceLock;

/// The credit of every region's calendar ([`Region::calendar`]): OpenHolidays' data, laid on OpenStreetMap's
/// boundaries; both ODbL, and so what the engine serves of them (GetHolidays).
pub const HOLIDAYS_CREDIT: &str = "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)";
const OSM_CREDIT: &str = "Walking network: © OpenStreetMap contributors (ODbL)";

/// How the journeys of a region, or of a part of it, get a fare ([`Region::fare_networks`]; per region in the API's
/// `Meta.regions[].fare_networks`, the networks the engine prices). docs/regions.md, "Fares and passes".
#[derive(Debug)]
pub struct FareNetwork {
    /// "mvv": `Meta.regions[].fare_networks`, `Fare.network`.
    pub id: &'static str,
    /// For people: "MVV".
    pub name: &'static str,
    pub pricing: Pricing,
}

#[derive(Debug)]
#[allow(clippy::large_enum_variant)]
pub enum Pricing {
    /// An outside service the app asks for the fare of a journey; the engine has no part in it (Switzerland's:
    /// transport.opendata.ch, which prices a connection of its own timetable).
    Service { url: &'static str },
    /// A tariff of zones the engine prices (GetFare), from the stops' zones and its price lists.
    Zones(ZoneTariff),
}

/// A tariff of rings of zones round a middle (MVV's): a ticket pays every ring from the innermost to the outermost
/// one the journey's calls are in, each once, however often it crosses them; a stop on a border (in two rings)
/// counts in whichever makes the ticket cheaper. `kante_core::fares` prices it.
#[derive(Debug)]
pub struct ZoneTariff {
    /// The stops' zones: the `id` of a source of [`Region::fares`].
    pub stops: &'static str,
    /// The rings from the inside out ("M", "1", … "14"), as the stops' file names them.
    pub rings: &'static [&'static str],
    /// Rings that count as two zones ("M").
    pub double: &'static [&'static str],
    /// Rings that, the only one paid, count as two ("1": its price is that of M or of two zones).
    pub double_alone: &'static [&'static str],
    /// ISO 4217: "EUR".
    pub currency: &'static str,
    /// What the price is of, for people: "single ticket".
    pub product: &'static str,
    /// The trips a ticket holds on.
    pub trips: TripRule,
    /// Its price lists, the oldest first: a journey is priced by the list of the day it starts.
    pub prices: &'static [PriceList],
    /// A cheaper ticket for a short journey, whatever its zones (priced by [`PriceList::short`]); the cheaper of the
    /// two that holds is the fare.
    pub short_trip: Option<ShortTrip>,
    /// Where the tariff itself says a station's zone, for the stations its stops' file has not: by area.
    pub areas: &'static [ZoneArea],
}

/// An area the tariff puts in a ring as a whole (MVV's: "Tarifzone M für das Stadtgebiet von München"). A station of
/// it the stops' file lacks is in `ring`, or on that ring's border with one of `or_border` (as the file has many of
/// the area's stops): a journey through it is priced only where each of these readings gives the same ticket, and
/// otherwise has none, with the reason.
#[derive(Debug)]
pub struct ZoneArea {
    /// The area's stations: those whose key starts so ("de:09162:", the DHIDs of München's district).
    pub stations: &'static str,
    /// The area as the stops' file names its municipality ("München"), for the short trip's town rule.
    pub place: &'static str,
    pub ring: &'static str,
    pub or_border: &'static [&'static str],
}

/// A short trip: at most `stops` stops after boarding (every ride's together), of them at most `fast_stops` on fast
/// trips, and at most `minutes` from the first departure to the last arrival. The stops counted are the calls of
/// the timetable: a stop a train passes without calling is not in it.
#[derive(Debug)]
pub struct ShortTrip {
    /// What the price is of, for people: "short trip".
    pub product: &'static str,
    pub stops: u32,
    pub fast_stops: u32,
    /// Fast trips: of these modes, or buses of a line whose name starts with one of `fast_lines` (MVV's ExpressBus,
    /// "X30").
    pub fast_modes: &'static [Mode],
    pub fast_lines: &'static [&'static str],
    pub minutes: u32,
    /// A journey of one bus ride (not a fast one) that stays in one municipality is a short trip whatever its stops,
    /// except in these municipalities (as the stops' file names them); None: there is no such rule.
    pub town_bus_except: Option<&'static [&'static str]>,
}

/// The trips a tariff holds on: of these modes, and not of these route types (GTFS, both included) or categories
/// (`Line::category`): long-distance trains, coaches.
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

/// A tariff's prices from a day on, as its publisher lists them.
#[derive(Debug)]
pub struct PriceList {
    /// The first day it holds: "2027-01-01".
    pub from: &'static str,
    /// Where it was read, for people (the document and its date).
    pub source: &'static str,
    /// A ticket's price in cents by the zones counted: one zone, two, …; the last for as many or more.
    pub cents: &'static [u32],
    /// How long a ticket holds by the zones counted: `(from this many zones, hours)`, in order. A journey longer
    /// than its ticket holds is not priced.
    pub hours: &'static [(u32, u32)],
    /// A short trip's price in cents ([`ZoneTariff::short_trip`]); None: the list has none.
    pub short: Option<u32>,
}

/// A raw input: a file, or a folder read as all its files, under the data directory.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Source {
    /// Names it in the build's log and in reports: "atlas", "zhv", "nordrhein-westfalen".
    pub id: &'static str,
    /// Under the data directory: "raw/de/registry/zhv.zip".
    pub path: &'static str,
    /// How it is read, for the step that reads it to choose its reader: "atlas", "zhv", "pbf", "pbf-cuts", …
    pub format: &'static str,
    /// The step that reads it fails without it (the doors step without Switzerland's address register, unless
    /// `--without-register`); otherwise its absence is said and the step goes on without.
    pub required: bool,
    /// The credit line it asks for; empty when the region's own credits cover it.
    pub credit: &'static str,
}

/// A timetable feed (GTFS).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FeedSource {
    /// `kante_core::Feed::id`: short and stable, `[a-z0-9-]+`, unique over all regions.
    pub id: &'static str,
    /// Who publishes it, for people.
    pub name: &'static str,
    /// Under the data directory.
    pub path: &'static str,
    /// How its stops are named, for the importer to choose its reader and its registry's: "gtfs-sloid" (stations
    /// are GTFS parents, boarding points ATLAS SLOIDs; its registry is of format "atlas") or "gtfs-ifopt" (stop
    /// ids are DHIDs or IFOPT ids; its registry "zhv" or "mvo-stops").
    pub format: &'static str,
    /// The timetable step fails without its file; otherwise the timetable is made without it, and that is said
    /// (a feed behind a login a host may not have).
    pub required: bool,
    /// The countries whose stations it owns (registry id prefixes, lowercase ISO 3166-1 alpha-2).
    pub countries: &'static [&'static str],
    pub timezone: &'static str,
    pub credit: &'static str,
    /// Its in-seat continuations may be inferred where it does not state them: from its blocks (`block_id`) and
    /// from a train it gives in parts, end to end (kante/docs/JOIN.md, "In-seat continuations"). `false` for a feed whose
    /// continuations are all in its `transfers.txt` (the Swiss one): it is tied as it says, and no further.
    pub infer_continuations: bool,
}

/// A list of line colours: the colour each line of a timetable feed is known by, for the lines the feed does not
/// colour itself (its own `route_color` wins). Read by the timetable step (`kante_gtfs`, `colours.rs`, which says
/// the formats); the lists of a feed count in the table's order.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ColourSource {
    /// Names it in the build's log and in reports.
    pub id: &'static str,
    /// The feed whose lines it colours ([`FeedSource::id`], of the same region).
    pub feed: &'static str,
    /// Under the data directory, like every input of the build: the timetable step is made again when it changes.
    pub path: &'static str,
    /// How it is read: "kante-colours", "traewelling", "gtfs-routes".
    pub format: &'static str,
    pub credit: &'static str,
}

/// A live feed: where the running engine polls it, and how. Not an input of the build.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LiveSource {
    /// Names it in `Meta` and in logs: "siri-et", "gtfs-rt", "delfi-rt".
    pub id: &'static str,
    /// The timetable feed whose trips it reports on ([`FeedSource::id`]).
    pub feed: &'static str,
    /// "siri-et" or "gtfs-rt".
    pub format: &'static str,
    /// Its address.
    pub url: &'static str,
    pub credit: &'static str,
    /// Where its key comes from, tried in this order: `(environment variable, field of <data>/secrets/otd.json)`.
    /// Empty: it needs none. A source that needs a key and has none is not polled.
    pub key: &'static [(&'static str, &'static str)],
    /// How often it may be asked.
    pub poll: PollLimits,
    /// Its documents name the static timetable version they refer to (GTFS-RT `FeedHeader.feed_version`); where it
    /// is not the loaded timetable's, its trip ids are not used.
    pub check_version: bool,
    /// Environment variables of the running engine for this source, each empty where it has none: a document to
    /// replay instead of polling, another address, and `0` to switch it off.
    pub replay_env: &'static str,
    pub url_env: &'static str,
    pub off_env: &'static str,
}

/// The polling limits of a live source ([`LiveSource::poll`]): what its publisher allows.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PollLimits {
    /// Seconds between the starts of two successful polls.
    pub interval_s: u32,
    /// Seconds at least between any two requests.
    pub min_interval_s: u32,
    /// Requests in any 24 hours.
    pub per_day: u32,
}

/// Every live source of the table, in its order: what the bits of `TripLive::sources` stand for ([`live_bit`]).
pub fn live_sources() -> impl Iterator<Item = &'static LiveSource> {
    ALL.iter().flat_map(|r| r.live.iter())
}

/// The bit of `TripLive::sources` that says live source `id` reported (its place in [`live_sources`]): the Swiss
/// SIRI-ET 1 (`SOURCE_SIRI_ET`), the Swiss GTFS-RT 2 (`SOURCE_GTFS_RT`), then the others. `0`: no such source.
pub fn live_bit(id: &str) -> u8 {
    live_sources().position(|l| l.id == id).filter(|&i| i < 8).map_or(0, |i| 1 << i)
}

/// What a region can have (`Region::features`, and per region in the API's `Meta.regions[].features`): the engine
/// lists one for a region when the region can have it *and* the data for it is loaded. The app hides what a region
/// lacks (docs/regions.md, "What each region has"). Names, so that one is added without a schema change:
pub mod feature {
    /// Live times for its trips.
    pub const LIVE: &str = "live";
    /// Boarding points with their own position (platforms, stop edges), not only stops.
    pub const PLATFORMS: &str = "platforms";
    /// Coach order (formation) of its trains.
    pub const FORMATION: &str = "formation";
    /// Occupancy forecasts.
    pub const OCCUPANCY: &str = "occupancy";
    /// A fare for a journey.
    pub const FARE: &str = "fare";
    /// A walking network (door-to-door journeys, walks).
    pub const WALK: &str = "walk";
    /// Doors of buildings from an official address register.
    pub const ADDRESSES: &str = "addresses";
    /// Slopes from a terrain model.
    pub const HILLS: &str = "hills";
    /// Places and addresses in the search, beside the stations.
    pub const SEARCH: &str = "search";
}

/// Properties of the source data used when building a place index.
/// The defaults also describe a standalone map with no register.
#[derive(Clone, Copy, Debug)]
pub struct SearchPolicy {
    /// Different postcodes can distinguish otherwise identical town and street names.
    pub streets_by_postcode: bool,
    /// Collapse repeated house points on the same street below this distance.
    pub house_merge_m: f32,
    /// Keep OSM spacing and case for otherwise equal register numbers.
    pub map_number_spelling: bool,
    /// Include unnamed banks, restaurants and cafés in searches by kind.
    pub unnamed_services: bool,
    /// Generate postcode centres from addresses with this many digits.
    pub postcode_digits: Option<usize>,
    /// Register place names can have administrative titles after a comma.
    pub municipal_titles: bool,
    /// A failed register can be discarded in full, leaving map addresses only.
    pub allow_register_failure: bool,
    /// State codes and corresponding map and register file stems.
    pub file_groups: &'static [(&'static str, &'static [&'static str])],
    /// Optional stable ownership boundaries for a large regional map.
    /// The first [east, north] strictly above and to the right owns a
    /// point. The final partition covers the rest.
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
    /// "ch", "de", "at": the option's word, the folder under `raw/` (but Switzerland's), `Meta.regions[].id`.
    pub id: &'static str,
    /// For people (English; the app has its own words): "Switzerland and Liechtenstein".
    pub name: &'static str,
    /// Its countries, lowercase ISO 3166-1 alpha-2.
    pub countries: &'static [&'static str],
    /// A box round it: west, south, east, north, in degrees. What the app takes as "covered" until something finer
    /// is served; neighbours' boxes overlap.
    pub bounds: [f64; 4],
    /// The timetable step's, in the order they are joined.
    pub feeds: &'static [FeedSource],
    /// The colours of their lines, from outside the feeds (the timetable step's).
    pub colours: &'static [ColourSource],
    /// Stops and platforms: ATLAS, zHV.
    pub registries: &'static [Source],
    /// What the running engine polls.
    pub live: &'static [LiveSource],
    /// The map: what the osm, doors, shapes-net and search-places steps read.
    pub extracts: &'static [Source],
    /// Building address registers (doors, search-places).
    pub registers: &'static [Source],
    /// The terrain models (elevation), in the order they are asked.
    pub terrain: &'static [Source],
    /// The search's own inputs (localities, names, pictures).
    pub search: &'static [Source],
    /// Its countries' public and school holidays: a folder of OpenHolidays' calendars (`<cc>/…`, format
    /// "openholidays"), laid on the areas of its map extracts' boundaries (`kante_core::holidays`).
    pub calendar: &'static [Source],
    /// The stops' fare zones of its zone networks ([`Pricing::Zones`]): a folder each, with the network's file and
    /// `SOURCE` (what it is, its date and the day it was taken, which its credit names).
    pub fares: &'static [Source],
    /// How its journeys get a fare: an outside service or networks of zones ([`FareNetwork`]). The region lists
    /// [`feature::FARE`] when one of them can price: a service always, a network while its zones are loaded.
    pub fare_networks: &'static [FareNetwork],
    /// How full its trips are expected to be: files the running engine reads (and reads again when they change),
    /// each by its `format` (`kante-server`'s `occupancy.rs`). The region lists [`feature::OCCUPANCY`] while one is
    /// loaded; its credit is given while it is, with its `SOURCE` where it has one.
    pub occupancy: &'static [Source],
    /// Address, map and register conventions for the places index.
    pub search_policy: SearchPolicy,
    /// Set where a ride wholly inside the region is offered on trips of the region's own feeds alone. A trip of
    /// another region's feed may bring a passenger in, take one out or carry one through; it is not offered for
    /// getting on and getting off inside. (Switzerland forbids cabotage: a foreign coach may not carry passengers
    /// between two places in the country, and the national timetable is the list of what may. A train both feeds
    /// have that the join did not make one is in the answer once, as the region's own.) The territory is what
    /// "inside" means: the countries' ground, not the box and not the stops' ids ([`Territory`]). The rule holds
    /// in an engine built with the region; the import writes it into the timetable (`kante_core::PATTERN_INLAND`,
    /// `inland_of`), the router keeps it. kante/docs/JOIN.md, "Rides inside a region".
    pub inland: Option<&'static Territory>,
    /// What it can have ([`feature`]).
    pub features: &'static [&'static str],
    /// Credit lines the engine always gives for it, beside its sources' own.
    pub credits: &'static [&'static str],
}

impl Region {
    /// Its raw inputs beside the feeds, by kind: "registry", "extract", "register", "terrain", "search", "calendar",
    /// "fares", "occupancy".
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

    /// Its tariffs of zones, with their networks.
    pub fn zone_tariffs(&self) -> impl Iterator<Item = (&'static FareNetwork, &'static ZoneTariff)> {
        self.fare_networks.iter().filter_map(|n| match &n.pricing {
            Pricing::Zones(t) => Some((n, t)),
            Pricing::Service { .. } => None,
        })
    }

    /// Every credit line of it, each once, in the table's order.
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

/// Every region there is, in the order they are built and joined.
pub static ALL: &[&Region] = &[&CH, &DE, &AT];
/// The regions of an engine built without saying which.
pub const DEFAULT: &str = "ch";
/// The environment variable that names the regions when `--regions` does not.
pub const ENV: &str = "KANTE_REGIONS";

pub fn by_id(id: &str) -> Option<&'static Region> {
    ALL.iter().copied().find(|r| r.id == id)
}

/// The regions a list names ("ch,de,at"; spaces and empty items are passed over), in the table's order, each once.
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

/// The regions to build: the option's (`--regions`), else `KANTE_REGIONS`, else [`DEFAULT`].
pub fn select(option: Option<&str>) -> Result<Vec<&'static Region>, String> {
    let env = std::env::var(ENV).ok().filter(|s| !s.trim().is_empty());
    parse(option.or(env.as_deref()).unwrap_or(DEFAULT))
}

/// The number a region's territory has in the timetable ([`Region::inland`]; `kante_core::inland_of`): its place in
/// [`ALL`], from 1; 0 for a region without the rule. Fifteen at most (a test holds the table to that).
pub fn inland_code(region: &Region) -> u8 {
    match (region.inland, ALL.iter().position(|r| r.id == region.id)) {
        (Some(_), Some(i)) => i as u8 + 1,
        _ => 0,
    }
}

/// The region and the table's line of a timetable feed.
pub fn of_feed(feed_id: &str) -> Option<(&'static Region, &'static FeedSource)> {
    ALL.iter().find_map(|r| r.feeds.iter().find(|f| f.id == feed_id).map(|f| (*r, f)))
}

/// The region a country belongs to ("li": Switzerland's).
pub fn of_country(code: &str) -> Option<&'static Region> {
    ALL.iter().copied().find(|r| r.countries.contains(&code))
}

/// Every credit line of `regions`, each once, in the table's order: what an engine built for them gives as a
/// whole.
pub fn credit_lines(regions: &[&Region]) -> Vec<&'static str> {
    dedup_credits(regions.iter().flat_map(|r| r.credit_lines()))
}

// ------------------------------------------------------------------ territory

const TERR_MAGIC: &[u8; 8] = b"KTERR1\0\0";
/// Bands of latitude a country's edges are sorted into, so that a point is tested against the few that pass its own.
const BANDS: usize = 4096;

/// Where a region is, exactly: the territory of its countries, as rings of the national border, read from its file
/// when first asked.
///
/// A region's box ([`Region::bounds`]) overlaps its neighbours', a stop's registry id says who numbers the
/// stop (the Swiss registry numbers thousands of stops abroad, coaches' stops have no registry id at all), and a
/// stop's feed says who publishes it. None of them says on whose ground the stop stands; the border does. A region
/// that needs to know ([`Region::inland`]) carries it: a file beside the region's list, made by
/// `kante/scripts/territory.py` from the national survey's data (Switzerland and Liechtenstein: swisstopo's
/// swissBOUNDARIES3D, every vertex of it; Büsingen and Campione d'Italia are holes in Switzerland's ring).
///
/// The file, little-endian: `"KTERR1\0\0"`, `u32` countries; per country its ISO code (2 bytes, lowercase) and
/// `u16` rings; per ring `u32` points and the points (`i32` latitude, `i32` longitude, degrees × 1e7; not closed).
/// A point is in a country when it is inside an odd number of its rings.
pub struct Territory {
    raw: &'static [u8],
    countries: OnceLock<Vec<Country>>,
}

struct Country {
    code: [u8; 2],
    /// South, west, north, east: degrees × 1e7.
    bounds: [i32; 4],
    /// Per band of latitude (`BANDS` of them from south to north): its edges are `edges[off[b]..off[b + 1]]`.
    off: Vec<u32>,
    /// (lat, lon) of both ends, degrees.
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

    /// The country `p` stands in ("ch", "li"), `None` outside all of the territory's.
    pub fn country(&self, p: LatLon) -> Option<[u8; 2]> {
        if p.is_none() {
            return None;
        }
        self.countries().iter().find(|c| c.contains(p)).map(|c| c.code)
    }

    pub fn contains(&self, p: LatLon) -> bool {
        self.country(p).is_some()
    }

    /// Its countries' codes, in the file's order.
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
            // (even-odd: the edges a ray to the east crosses; an end on the ray's latitude counts for the edge above)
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
        // every edge into every band its latitudes span
        let mut banded: Vec<(u32, [f64; 4])> = Vec::new();
        for ring in &rings {
            for (i, &a) in ring.iter().enumerate() {
                let b = ring[(i + 1) % ring.len()];
                if a.0 == b.0 {
                    continue; // along the ray: crosses nothing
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

/// The ground of Switzerland and of Liechtenstein: swisstopo's swissBOUNDARIES3D, edition 2026-01, every vertex
/// (`kante/scripts/territory.py` wrote the file).
static CH_TERRITORY: Territory = Territory::new(include_bytes!("region/ch.territory"));
/// As the terms of use ask ("Datenquelle: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at", read
/// on 14 December 2026 at the address the catalogue gives for every data set).
const MVO_CREDIT: &str = "Timetable: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at";

/// Switzerland and Liechtenstein. Its inputs are straight under `raw/`, where hosts have had them, not under
/// `raw/ch/`. ATLAS, the building address register, the LV95 terrain model, the occupancy forecast and the coach
/// order are Switzerland's own formats and services: its lines say so by their `format` and its `features`.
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
    registries: &[src("atlas", "raw/atlas", "atlas", "")],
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
        src("switzerland", "raw/osm/switzerland-latest.osm.pbf", "pbf", ""),
        src("liechtenstein", "raw/osm/liechtenstein-latest.osm.pbf", "pbf", ""),
        // the countries around, cut round the timetable's stops by `kante clip`: a folder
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
    // the cantons' and Liechtenstein's public and school holidays (`ch/`, `li/`; scripts/fetch-data.sh)
    calendar: &[src("openholidays", "raw/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    fares: &[],
    // opentransportdata.swiss's occupancy forecast, its daily ZIP (scripts/fetch-data.sh --occupancy; on a host,
    // deploy/refresh-data.sh every day); credited with the timetable
    occupancy: &[src("forecast", "occupancy/occupancy.zip", "otd-occupancy", "")],
    // the fare of a journey: transport.opendata.ch's, which the app asks (src/app/journey-actions.ts)
    fare_networks: &[FareNetwork { id: "ch", name: "transport.opendata.ch", pricing: Pricing::Service { url: "https://transport.opendata.ch/v1/fare" } }],
    inland: Some(&CH_TERRITORY),
    features: &[
        feature::LIVE, feature::PLATFORMS, feature::FORMATION, feature::OCCUPANCY, feature::FARE,
        feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH,
    ],
    credits: &["Timetable and real-time data: opentransportdata.swiss", OSM_CREDIT, "Base map and heights: © swisstopo"],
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

/// Germany. The sources are in docs/regions.md.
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
    colours: &[ColourSource { id: "traewelling", feed: "delfi", path: "raw/de/colours/line-colors.csv", format: "traewelling", credit: "Line colours: Träwelling (CC0)" }],
    // zHV: the stops and platforms. Then the stations' railway numbers (EVA), in this order, the first that has a
    // station's number giving it (kante_gtfs's `numbers`): DB InfraGO's OpenStation (CC0, about 5,700 DB stations,
    // by DHID), then Wikidata's IBNR (P954, CC0) for the stations it leaves, matched by place and name. Both CC0:
    // no credit asked.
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
        // a keyless community mirror: politely
        poll: PollLimits { interval_s: 60, min_interval_s: 30, per_day: 1800 },
        check_version: false,
        replay_env: "KANTE_RT_DELFI_FILE",
        url_env: "KANTE_RT_DELFI_URL",
        off_env: "KANTE_RT_DELFI",
    }],
    // Geofabrik's extract of Germany, whole (scripts/fetch/de.sh fetches it)
    extracts: &[src("osm", "raw/de/osm/germany-latest.osm.pbf", "pbf", "")],
    // a folder of the states' house coordinates, a zip a state named by its code (bb, be, bw, hb, he, hh,
    // mv, ni, nw, rp, sh, sl, sn, st, th; kante_link::register, scripts/fetch/de.sh); Lower Saxony's and
    // Thuringia's are their INSPIRE addresses. Bavaria publishes none: OpenStreetMap's doors and addresses there
    // (docs/regions.md, "Germany"). North Rhine-Westphalia's and Berlin's are dl-de/zero-2-0 and Hesse's free of
    // licence; the others ask to be named.
    registers: &[src(
        "hauskoordinaten",
        "raw/de/register",
        "de-register",
        "Addresses: © GeoBasis-DE / LGL BW, LVermGeo RP, GeoSN, LVermGeo LSA, LGV HH, GeoInformation Bremen, LAiV MV, LVermGeo SH, LGB, LVGL, LGLN (2026) (dl-de/by-2-0, CC BY 4.0); © GDI-Th (CC BY 4.0)",
    )],
    // Mapterhorn's Terrarium tiles: the file holds the archive's URL; the heights the walks read are kept beside it
    // (terrain.bin; kante_elevation::step)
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
        // The national extract has more addresses along the Rhine and Ruhr.
        // Preserve these boundaries and their order for existing address ids.
        large_map_cuts: &[[10.0, 49.6], [180., 49.6], [8.0, 51.2], [8.0, 52.0], [11.5, 52.0], [180., 52.0], [10.8, 90.]],
    },
    search: &[src("pictures", "raw/de/search/pictures.tsv", "wikidata-pictures", "")],
    // the states' public and school holidays (`de/`; scripts/fetch/de.sh)
    calendar: &[src("openholidays", "raw/de/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    // MVV's stops with their fare zones (Haltestellen_Tarifzonen_*.csv and SOURCE; scripts/fetch/de.sh). Its terms ask
    // for the publisher's name, the data's date and the day it was taken: the credit has SOURCE's words after it.
    fares: &[src("mvv-zones", "raw/de/fares/mvv", "mvv-zones", "Fare zones: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY")],
    fare_networks: &[MVV],
    // MVV's regional buses: how full each was between two stops, counted over a year (*.csv and SOURCE;
    // scripts/fetch/de.sh), the load of a bus of the same line, day type and time
    occupancy: &[src("mvv-regionalbus", "raw/de/occupancy/mvv-regionalbus", "mvv-load", "Occupancy of regional buses: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY 4.0")],
    // no coach order (docs/regions.md, "What each region has"); occupancy on MVV's regional buses, a fare inside its
    // network
    inland: None,
    features: &[
        feature::LIVE, feature::PLATFORMS, feature::OCCUPANCY, feature::FARE,
        feature::WALK, feature::ADDRESSES, feature::HILLS, feature::SEARCH,
    ],
    credits: &[OSM_CREDIT],
};

/// Austria. The sources are in docs/regions.md.
///
/// The national timetable (Mobilitätsverbünde Österreich) needs an account that has accepted its data licence: its
/// files are the host's to put under `raw/at/gtfs/` (scripts/fetch/at.sh fetches them), and none of them is required:
/// the timetable is made from those that are there.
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
    colours: &[ColourSource { id: "wienerlinien", feed: "mvo-vor", path: "raw/at/colours/wienerlinien.zip", format: "gtfs-routes", credit: "Line colours of Vienna: Wiener Linien (CC BY 4.0)" }],
    // The national stop register (the account's, as the feeds): a station's locality, and which stations have
    // tracks. The quays and their places come with the feeds, which are made from it (`kante_gtfs`'s registry).
    // Then the stations' railway numbers (EVA), in this order, the first that has a station's number giving it
    // (kante_gtfs's `numbers`): the register's own (`extids_obb`, where it is one), then Wikidata's IBNR (P954, CC0:
    // no credit asked) for the stations it leaves, matched by place and name. ÖBB-Infrastruktur's tracks and least
    // change times at its stations, a file a timetable year (kante_gtfs's `infra`): the label of a quay trains call
    // at, and the official change time between two tracks.
    registries: &[
        src("mvo-stops", "raw/at/registry/mvo-stops.csv.zip", "mvo-stops", "Stops: Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at"),
        src("oebb-infra", "raw/at/registry/oebb-infra.zip", "netex-oebb-infra", "Tracks and change times: Data source: ÖBB-Infrastruktur AG (CC BY 3.0 AT)"),
        src("ibnr", "raw/at/registry/ibnr.tsv", "wikidata-ibnr", ""),
    ],
    // no open live data for Austria
    live: &[],
    // Geofabrik's extract of Austria, whole (scripts/fetch/at.sh fetches it)
    extracts: &[src("osm", "raw/at/osm/austria-latest.osm.pbf", "pbf", "")],
    registers: &[src("bev", "raw/at/register/Adresse_Relationale_Tabellen_Stichtagsdaten.zip", "at-bev", "Addresses: © BEV (CC BY 4.0)")],
    // Mapterhorn's Terrarium tiles, as Germany's (kante_elevation::step)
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
    // the states' public and school holidays (`at/`; scripts/fetch/at.sh)
    calendar: &[src("openholidays", "raw/at/calendar/openholidays", "openholidays", HOLIDAYS_CREDIT)],
    fares: &[],
    occupancy: &[],
    fare_networks: &[],
    // no live data, no coach order, no occupancy, no fare for a journey (docs/regions.md, "What each region has")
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

    /// Each live source has a bit of its own, the Swiss ones those `TripLive::sources` has always given them; each
    /// reports on a feed of its own region, in a format the engine reads, within its publisher's limits.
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
        // the feed that states its continuations is not given more
        assert!(!CH.feeds[0].infer_continuations && DE.feeds[0].infer_continuations && AT.feeds.iter().all(|f| f.infer_continuations));
    }

    /// Ids are unique, and a path belongs to one region: under `raw/<region>/`, or (Switzerland's) straight under
    /// `raw/` and in no region's folder; Switzerland's occupancy forecast, which the running engine reads, under
    /// `occupancy/`.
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

    /// A tariff's stops are one of its region's fare sources; its price lists are in order, each with a price a zone
    /// count and the hours for the fewest; its rings are named once.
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
                    // a short trip is priced by every list where there is one, and costs less than a zone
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
        // Switzerland's fare is the outside service's, as it always was; Germany's MVV the engine's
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
        // one calendar a region, each a folder of OpenHolidays' countries
        assert!(ALL.iter().all(|r| r.calendar.len() == 1 && r.calendar[0].format == "openholidays" && r.calendar[0].credit == HOLIDAYS_CREDIT));
        // an engine's credits are its regions', whichever they are: no line of a region it was not built for
        assert_eq!(credit_lines(&[&CH]), CH.credit_lines());
        let de_at = credit_lines(&[&DE, &AT]);
        assert!(de_at.iter().all(|c| !c.contains("swiss")), "{de_at:?}");
        // (the map's credit once; the holidays' names the map's boundaries in its own line)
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

    /// On whose ground the stops at the border stand.
    #[test]
    fn stops_at_the_border() {
        let t = CH.inland.expect("a territory");
        assert_eq!(t.country(LatLon::NONE), None);
        for &(lat, lon, want) in &[
            // inside Switzerland
            (46.9480, 7.4474, Some(*b"ch")), // Bern
            (47.380855, 8.537436, Some(*b"ch")), // the coaches' "Zurich Bus Station" (no registry id)
            (47.545929, 7.588816, Some(*b"ch")), // "Basel SBB (Meret Oppenheim-Street)"
            (47.567309, 7.606916, Some(*b"ch")), // Basel Badischer Bahnhof: German railway, Swiss ground
            (47.581254, 7.592148, Some(*b"ch")), // Basel, Kleinhüningen
            (47.652550, 9.169077, Some(*b"ch")), // Kreuzlingen
            (47.654892, 9.173335, Some(*b"ch")), // Kreuzlingen, Hauptzoll: 54 m from Konstanz
            (47.698284, 8.632756, Some(*b"ch")), // Schaffhausen
            (47.745627, 8.702169, Some(*b"ch")), // Thayngen
            (47.541610, 7.948842, Some(*b"ch")), // Stein-Säckingen
            (45.832170, 9.031446, Some(*b"ch")), // Chiasso
            (46.053252, 6.949879, Some(*b"ch")), // Le Châtelard-Frontière
            (46.232723, 6.112038, Some(*b"ch")), // Genève-Aéroport
            (47.168414, 9.478637, Some(*b"ch")), // Buchs SG, across the Rhine
            // Liechtenstein, the region's other country
            (47.139365, 9.511041, Some(*b"li")), // the coaches' "Vaduz (Rheinparkstadion)", 160 m from the Rhine
            (47.168292, 9.507796, Some(*b"li")), // Schaan-Vaduz (an Austrian number, 8101243)
            // outside
            (47.658752, 9.177315, None), // Konstanz
            (47.696150, 8.687697, None), // Büsingen am Hochrhein: Germany, with Switzerland all round
            (45.969394, 8.970603, None), // Campione d'Italia
            (46.215819, 10.165677, None), // Tirano: a Swiss number (ch:1:sloid:9369), Italian ground
            (47.654886, 8.575372, None), // Jestetten: a Swiss number, German ground
            (47.5990, 7.5320, None), // EuroAirport: France
            (47.593965, 7.608416, None), // Weil am Rhein
            (47.621371, 8.219522, None), // Waldshut
            (47.240979, 9.604104, None), // Feldkirch
            (47.503003, 9.739624, None), // Bregenz
            (46.199344, 6.236401, None), // Annemasse
            (48.1400, 11.5580, None), // München
        ] {
            assert_eq!(t.country(LatLon::from_deg(lat, lon)), want, "{lat},{lon}");
        }
    }
}
