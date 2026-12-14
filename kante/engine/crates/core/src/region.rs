//! The regions an engine can be built for, and what each is made from: one table, in code (no file to parse, and
//! the compiler checks every line). `docs/dach/contracts.md` says who owns which part.
//!
//! A region is a country, or countries that come as one (Switzerland with Liechtenstein). It names its timetable
//! feeds, its stop registry, its live feeds, its map extracts, its address registers, its terrain model and its
//! search inputs, each as a path under the data directory, and what the engine says about it (bounds, credits, what
//! it can have). To add an input, add a line to the region's file (`region/ch.rs`, `region/de.rs`, `region/at.rs`),
//! in the list of its kind: the build's manifest then knows it (`kante-server`'s `manifest::step_for`), and
//! `kante/scripts/fetch/<region>.sh` fetches it.
//!
//! **Paths.** Switzerland's inputs are where they always were, straight under `raw/` (`raw/gtfs/gtfs.zip`,
//! `raw/atlas`, `raw/osm/switzerland-latest.osm.pbf`, …): hosts have their data there. Every other region's are under
//! `raw/<region>/<kind>/…` (`raw/de/gtfs/delfi.zip`), the kinds named as Switzerland's folders are: `gtfs`,
//! `registry`, `osm`, `register`, `dem`, `search`.
//!
//! **Which regions.** `kante build --regions ch,de,at`, else `KANTE_REGIONS`, else Switzerland alone ([`DEFAULT`]):
//! [`select`]. The order is the table's, whatever the option's: Switzerland first, so that its stops and trips keep
//! their indices (docs/dach/plan.md, 1). A running engine does not read the option: it covers the regions whose
//! feeds its timetable was made from ([`of_feed`]).

mod at;
mod ch;
mod de;
mod territory;

pub use at::AT;
pub use ch::CH;
pub use de::DE;
pub use territory::Territory;

/// A raw input: a file, or a folder read as all its files, under the data directory.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Source {
    /// Names it in the build's log and in reports: "atlas", "zhv", "nordrhein-westfalen".
    pub id: &'static str,
    /// Under the data directory: "raw/de/registry/zhv.zip".
    pub path: &'static str,
    /// How it is read, for the step that reads it to choose its reader: "atlas", "zhv", "pbf", "pbf-cuts", …
    pub format: &'static str,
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
    /// The countries whose stations it owns (registry id prefixes, lowercase ISO 3166-1 alpha-2).
    pub countries: &'static [&'static str],
    pub timezone: &'static str,
    pub credit: &'static str,
}

/// A live feed: where the running engine polls it. Not an input of the build.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LiveSource {
    /// Names it in `Meta` and in logs: "siri-et", "gtfs-rt", "delfi-rt".
    pub id: &'static str,
    /// The timetable feed whose trips it reports on ([`FeedSource::id`]).
    pub feed: &'static str,
    /// "siri-et" or "gtfs-rt".
    pub format: &'static str,
    /// Its address; empty where the engine's configuration gives it (a key, another host).
    pub url: &'static str,
    pub credit: &'static str,
}

/// What a region can have (`Region::features`, and per region in the API's `Meta.regions[].features`): the engine
/// lists one for a region when the region can have it *and* the data for it is loaded. The app hides what a region
/// lacks (docs/dach/plan.md, 12). Names, so that a stream adds one without a schema change; these are agreed:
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

    // ---- stream A: the timetable step
    /// In the order they are joined.
    pub feeds: &'static [FeedSource],
    /// Stops and platforms: ATLAS, zHV.
    pub registries: &'static [Source],

    // ---- stream C: the running engine
    pub live: &'static [LiveSource],

    // ---- stream D: the map steps (osm, doors, shapes; the search reads `extracts` too)
    pub extracts: &'static [Source],

    // ---- stream F: doors and search, elevation, search
    /// Building address registers.
    pub registers: &'static [Source],
    /// The terrain model.
    pub terrain: &'static [Source],
    /// The search's own inputs (localities, names, pictures).
    pub search: &'static [Source],
    /// Address, map and register conventions for the places index.
    pub search_policy: SearchPolicy,

    // ---- the timetable step and the router
    /// Set where a ride wholly inside the region is offered on trips of the region's own feeds alone. A trip of
    /// another region's feed may bring a passenger in, take one out or carry one through; it is not offered for
    /// getting on and getting off inside. (Switzerland forbids cabotage: a foreign coach may not carry passengers
    /// between two places in the country, and the national timetable is the list of what may. A train both feeds
    /// have that the join did not make one is in the answer once, as the region's own.) The territory is what
    /// "inside" means: the countries' ground, not the box and not the stops' ids ([`Territory`]). The rule holds
    /// in an engine built with the region; the import writes it into the timetable (`kante_core::PATTERN_INLAND`,
    /// `inland_of`), the router keeps it. docs/dach/join.md, "Rides inside a region".
    pub inland: Option<&'static Territory>,

    /// What it can have ([`feature`]).
    pub features: &'static [&'static str],
    /// Credit lines the engine always gives for it, beside its sources' own.
    pub credits: &'static [&'static str],
}

/// The kinds of raw input a build step may read from a region.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Feeds,
    Registries,
    Extracts,
    Registers,
    Terrain,
    Search,
}

impl Region {
    /// The paths of its raw inputs of this kind, as the table lists them.
    pub fn paths(&self, kind: Kind) -> Vec<&'static str> {
        let of = |v: &'static [Source]| v.iter().map(|s| s.path).collect();
        match kind {
            Kind::Feeds => self.feeds.iter().map(|f| f.path).collect(),
            Kind::Registries => of(self.registries),
            Kind::Extracts => of(self.extracts),
            Kind::Registers => of(self.registers),
            Kind::Terrain => of(self.terrain),
            Kind::Search => of(self.search),
        }
    }

    /// Every credit line of it, each once, in the table's order.
    pub fn credit_lines(&self) -> Vec<&'static str> {
        let mut out: Vec<&'static str> = Vec::new();
        let sources = [self.registries, self.extracts, self.registers, self.terrain, self.search];
        let all = self.credits.iter().copied().chain(self.feeds.iter().map(|f| f.credit)).chain(self.live.iter().map(|l| l.credit)).chain(sources.iter().flat_map(|v| v.iter().map(|s| s.credit)));
        for c in all {
            if !c.is_empty() && !out.contains(&c) {
                out.push(c);
            }
        }
        out
    }
}

/// Every region there is, in the order they are built and joined. Switzerland first.
pub static ALL: &[&Region] = &[&CH, &DE, &AT];

/// The regions of an engine built without saying which: Switzerland and Liechtenstein, as before there were others.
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

/// Whether these are the regions of an engine built without saying which.
pub fn is_default(regions: &[&Region]) -> bool {
    regions.len() == 1 && regions[0].id == DEFAULT
}

/// The region and the table's line of a timetable feed.
pub fn of_feed(feed_id: &str) -> Option<(&'static Region, &'static FeedSource)> {
    ALL.iter().find_map(|r| r.feeds.iter().find(|f| f.id == feed_id).map(|f| (*r, f)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_default_is_switzerland_alone() {
        let r = parse(DEFAULT).unwrap();
        assert!(is_default(&r));
        assert_eq!(r[0].id, "ch");
        assert_eq!(r[0].countries, ["ch", "li"]);
    }

    #[test]
    fn regions_come_in_the_tables_order() {
        let ids = |l: &str| parse(l).map(|v| v.iter().map(|r| r.id).collect::<Vec<_>>());
        assert_eq!(ids("at, ch,de,ch").unwrap(), ["ch", "de", "at"]);
        assert_eq!(ids("de").unwrap(), ["de"]);
        assert!(ids("ch,fr").unwrap_err().contains("\"fr\""));
        assert!(ids(" , ").is_err());
        assert!(!is_default(&parse("ch,de").unwrap()));
    }

    /// Ids are unique, and a path belongs to one region: Switzerland's straight under `raw/`, the others' under
    /// `raw/<region>/`.
    #[test]
    fn the_table_is_well_formed() {
        let mut feeds = std::collections::HashSet::new();
        let mut paths = std::collections::HashSet::new();
        for r in ALL {
            assert!(r.bounds[0] < r.bounds[2] && r.bounds[1] < r.bounds[3], "{}", r.id);
            assert!(inland_code(r) <= 15 && (inland_code(r) != 0) == r.inland.is_some(), "{}", r.id);
            for f in r.feeds {
                assert!(feeds.insert(f.id), "feed {} twice", f.id);
                assert!(f.id.bytes().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-'), "{}", f.id);
                assert_eq!(of_feed(f.id).map(|(r, _)| r.id), Some(r.id));
            }
            for l in r.live {
                assert!(r.feeds.iter().any(|f| f.id == l.feed), "{}: live feed {} of no timetable feed", r.id, l.id);
            }
            for k in [Kind::Feeds, Kind::Registries, Kind::Extracts, Kind::Registers, Kind::Terrain, Kind::Search] {
                for p in r.paths(k) {
                    assert!(paths.insert(p), "{p} twice");
                    let own = format!("raw/{}/", r.id);
                    if r.id == DEFAULT {
                        assert!(p.starts_with("raw/") && !ALL.iter().any(|o| p.starts_with(&format!("raw/{}/", o.id))), "{p}");
                    } else {
                        assert!(p.starts_with(&own), "{p} is not under {own}");
                    }
                }
            }
        }
    }

    #[test]
    fn credits_once_each() {
        assert_eq!(
            CH.credit_lines(),
            ["Timetable and real-time data: opentransportdata.swiss", "Walking network: © OpenStreetMap contributors (ODbL)", "Base map and heights: © swisstopo"]
        );
    }
}
