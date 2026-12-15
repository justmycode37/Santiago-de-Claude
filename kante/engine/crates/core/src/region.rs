//! The regions an engine can be built for, and what each is made from: one table, in code (no file to parse, and
//! the compiler checks every line). How it is read: `kante/docs/ARCHITECTURE.md`, "Regions in the code".
//!
//! A region is a country, or countries that come as one (Switzerland with Liechtenstein). It names its timetable
//! feeds, its stop registry, its live feeds, its map extracts, its address registers, its terrain model and its
//! search inputs, each as a path under the data directory, and what the engine says about it (bounds, credits, what
//! it can have). To add an input, add a line to the region's file (`region/ch.rs`, `region/de.rs`, `region/at.rs`),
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

mod at;
mod ch;
mod de;
mod territory;

pub use at::AT;
pub use ch::CH;
pub use de::DE;
pub use territory::Territory;

/// The credit of every region's calendar ([`Region::calendar`]): OpenHolidays' data, laid on OpenStreetMap's
/// boundaries; both ODbL, and so what the engine serves of them (GetHolidays).
pub const HOLIDAYS_CREDIT: &str = "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)";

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
    pub fast_modes: &'static [crate::Mode],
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
    pub modes: &'static [crate::Mode],
    pub not_route_types: &'static [(u16, u16)],
    pub not_categories: &'static [&'static str],
}

impl TripRule {
    pub fn takes(&self, mode: crate::Mode, route_type: u16, category: &str) -> bool {
        self.modes.contains(&mode) && !self.not_route_types.iter().any(|&(a, b)| (a..=b).contains(&route_type)) && !self.not_categories.contains(&category)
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
        let mut out: Vec<&'static str> = Vec::new();
        let all = self.credits.iter().copied().chain(self.feeds.iter().map(|f| f.credit)).chain(self.colours.iter().map(|c| c.credit)).chain(self.live.iter().map(|l| l.credit)).chain(self.sources().into_iter().flat_map(|(_, v)| v.iter().map(|s| s.credit)));
        for c in all {
            if !c.is_empty() && !out.contains(&c) {
                out.push(c);
            }
        }
        out
    }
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
    let mut out: Vec<&'static str> = Vec::new();
    for c in regions.iter().flat_map(|r| r.credit_lines()) {
        if !out.contains(&c) {
            out.push(c);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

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
        let ids: Vec<&str> = live_sources().map(|l| l.id).collect();
        assert!(ids.len() <= 8);
        for (i, l) in live_sources().enumerate() {
            assert!(!ids[..i].contains(&l.id), "{} twice", l.id);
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
        let mut feeds = std::collections::HashSet::new();
        let mut paths = std::collections::HashSet::new();
        for r in ALL {
            assert!(r.bounds[0] < r.bounds[2] && r.bounds[1] < r.bounds[3], "{}", r.id);
            assert!(inland_code(r) <= 15 && (inland_code(r) != 0) == r.inland.is_some(), "{}", r.id);
            assert!(of_country(r.countries[0]).is_some_and(|o| o.id == r.id), "{}", r.id);
            for f in r.feeds {
                assert!(["gtfs-sloid", "gtfs-ifopt"].contains(&f.format), "{}: {}", f.id, f.format);
                assert!(feeds.insert(f.id), "feed {} twice", f.id);
                assert!(f.id.bytes().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-'), "{}", f.id);
                assert_eq!(of_feed(f.id).map(|(r, _)| r.id), Some(r.id));
            }
            for l in r.live {
                assert!(r.feeds.iter().any(|f| f.id == l.feed), "{}: live feed {} of no timetable feed", r.id, l.id);
            }
            for c in r.colours {
                assert!(r.feeds.iter().any(|f| f.id == c.feed), "{}: colours {} of no timetable feed", r.id, c.id);
                assert!(["kante-colours", "traewelling", "gtfs-routes"].contains(&c.format), "{}: {}", c.id, c.format);
                assert!(!c.path.is_empty(), "{}", c.id);
            }
            {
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
    }

    /// A tariff's stops are one of its region's fare sources; its price lists are in order, each with a price a zone
    /// count and the hours for the fewest; its rings are named once.
    #[test]
    fn tariffs_are_well_formed() {
        let mut ids = std::collections::HashSet::new();
        for r in ALL {
            for n in r.fare_networks {
                assert!(ids.insert(n.id), "fare network {} twice", n.id);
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
            ["Timetable and real-time data: opentransportdata.swiss", "Walking network: © OpenStreetMap contributors (ODbL)", "Base map and heights: © swisstopo", HOLIDAYS_CREDIT]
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
}
