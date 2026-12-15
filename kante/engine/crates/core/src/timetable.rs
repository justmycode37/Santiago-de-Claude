//! The national timetable in routing-ready form.
//!
//! Vocabulary
//! - **Stop**: the routing unit. Wherever the feed allows it this is one
//!   *boarding point* (atlas "Haltekante": a bus bay, a tram edge, a rail
//!   track, a pier) with its own coordinate. When the feed only names the
//!   stop, the Stop is the stop-level fallback (`Precision::Station`).
//! - **Station**: the group of Stops that share a GTFS parent (one DiDok
//!   number), e.g. "Bern, Bahnhof" with bays A–Z. Used for search and display.
//! - **Pattern**: trips of one line with the identical stop sequence and
//!   pickup/drop-off flags, in which no trip overtakes another (RAPTOR "route").
//! - **Trip**: one scheduled run, valid on the dates of its service calendar.
//!
//! All times are service-day seconds (see [`crate::time`]).

use crate::flat::{Arr, Strs};
use crate::geo::LatLon;
use crate::time::{Date, Secs};
use serde::{Deserialize, Serialize};

pub type StopIdx = u32;
pub type StationIdx = u32;
pub type PatternIdx = u32;
pub type TripIdx = u32;
pub type LineIdx = u32;
pub type ServiceIdx = u32;
pub type StrIdx = u32;
/// Index into [`Timetable::feeds`]. 0 is the first feed: the Swiss one wherever it is loaded (kante/docs/JOIN.md, "Order").
pub type FeedIdx = u8;

pub const NONE: u32 = u32::MAX;

/// Schema tag for the cache file; bump on any change in this module's layout or in what the import writes into it
/// (a cache of the old tag is built again: `kante build` does not see code changes otherwise).
pub const TIMETABLE_SCHEMA: &str = "timetable-v10";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum Mode {
    Rail = 0,
    Tram = 1,
    Bus = 2,
    Metro = 3,
    Boat = 4,
    Funicular = 5,
    /// Aerial tramway, gondola, chairlift (GTFS 1300); `Line::category` keeps PB/GB/SL.
    Cableway = 6,
    RackRail = 7,
    Lift = 8,
    /// Fixed-stop on-demand bus and taxi services.
    OnDemand = 9,
    Other = 10,
}

impl Mode {
    pub fn bit(self) -> u16 {
        1 << (self as u8)
    }
    pub fn as_str(self) -> &'static str {
        match self {
            Mode::Rail => "rail",
            Mode::Tram => "tram",
            Mode::Bus => "bus",
            Mode::Metro => "metro",
            Mode::Boat => "boat",
            Mode::Funicular => "funicular",
            Mode::Cableway => "cableway",
            Mode::RackRail => "rack",
            Mode::Lift => "lift",
            Mode::OnDemand => "ondemand",
            Mode::Other => "other",
        }
    }
    pub const ALL: [Mode; 11] = [
        Mode::Rail,
        Mode::Tram,
        Mode::Bus,
        Mode::Metro,
        Mode::Boat,
        Mode::Funicular,
        Mode::Cableway,
        Mode::RackRail,
        Mode::Lift,
        Mode::OnDemand,
        Mode::Other,
    ];
}

/// How well we know where a Stop physically is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum Precision {
    /// An individual boarding point with its own coordinate.
    Edge = 0,
    /// The boarding point is identified, but the registry has no coordinate of
    /// its own for it (or it equals the stop point); `pos` is the stop point.
    EdgeAtStation = 1,
    /// The feed only names the stop; `pos` is the stop point.
    Station = 2,
}

impl Precision {
    /// The word for it, as the API's answers and tiles say it.
    pub fn as_str(self) -> &'static str {
        match self {
            Precision::Edge => "edge",
            Precision::EdgeAtStation => "edge-at-station",
            Precision::Station => "station",
        }
    }
}

/// Where a Stop's position (`Stop::pos`) comes from: [`Timetable::stop_source`]. How well it is known is
/// [`Precision`]; this says who said so, for the map's credits, for the join's reports and for choosing between two
/// sources of the same boarding point (kante/docs/ARCHITECTURE.md, "Several feeds in one timetable").
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum PosSource {
    /// Not recorded (a timetable from before the feed table, a hand-made one).
    #[default]
    Unknown = 0,
    /// The timetable feed's own `stops.txt` coordinate.
    Feed = 1,
    /// ATLAS (Switzerland): the boarding point's coordinate, or the centroid of its sectors.
    Atlas = 2,
    /// zHV (Germany): the quay's (Steig) coordinate.
    ZhvQuay = 3,
    /// OpenStreetMap: an object that names the boarding point (`ref:IFOPT`, a platform matched by name and place).
    Osm = 4,
    /// A checked-in correction (the join's override file).
    Override = 5,
}

impl PosSource {
    pub fn as_str(self) -> &'static str {
        match self {
            PosSource::Unknown => "",
            PosSource::Feed => "feed",
            PosSource::Atlas => "atlas",
            PosSource::ZhvQuay => "zhv",
            PosSource::Osm => "osm",
            PosSource::Override => "override",
        }
    }
}

/// One timetable feed of those the timetable was made from ([`Timetable::feeds`]): what the engine says about it
/// (the API's per-region meta) and what the join and the live data need to know of it.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Feed {
    /// Short and stable, `[a-z0-9-]+`: "ch", "delfi", "mvo-rail" (`kante_core::region`'s `FeedSource::id`). Names the
    /// feed in the API and in the live feeds' configuration, and prefixes the ids of every feed but the first
    /// ([`Timetable::trip_raw_id`]).
    pub id: String,
    /// Who publishes it, for people: "opentransportdata.swiss".
    pub name: String,
    /// The feed's own version (`feed_info.txt`), else the day its file was written.
    pub version: String,
    /// The countries whose stations it owns, as the registries' id prefixes (lowercase ISO 3166-1 alpha-2): "ch",
    /// "li". The station of the feed that owns an id's country is the canonical one where feeds are joined.
    pub countries: Vec<String>,
    /// The first and the last service date it covers itself (the timetable's `start_date` and `n_days` span every
    /// feed's).
    pub start_date: Date,
    pub end_date: Date,
    /// The credit line it asks for.
    pub attribution: String,
    /// The IANA time zone its times are in ("Europe/Zurich"; Germany and Austria keep the same clock).
    pub timezone: String,
}

/// Getting from the platform into the vehicle (atlas `prm-platform`,
/// `vehicleAccess`). This is about boarding, not about reaching the platform.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum QuayAccess {
    Unknown = 0,
    /// Level boarding without help.
    Autonomous = 1,
    /// Boarding with staff assistance.
    Assisted = 2,
    /// Boarding with assistance that must be booked in advance.
    AssistedOnNotice = 3,
    NotAccessible = 4,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Stop {
    /// GTFS `stop_id` (in [`Timetable::meta_strings`]; may be a generated id such as `…_gen:…_pf:5A-C`).
    pub gtfs_id: StrIdx,
    /// The boarding point's id in its country's registry, as delivered (in [`Timetable::meta_strings`]):
    /// in the Swiss feed GTFS `original_stop_id`, the atlas SLOID of the boarding point or stop (a plain number
    /// for some foreign stops); in a German feed the quay's DHID (`de:06412:10:20:1`), in an Austrian one its
    /// IFOPT (`at:49:1349:0:1`); index 0 (empty) when the feed has none. Join key to the registry and to real
    /// time. (Named for the Swiss one: not renamed.)
    pub sloid: StrIdx,
    pub station: StationIdx,
    /// Best known position: sector centroid > atlas boarding point > GTFS.
    pub pos: LatLon,
    /// Passenger-facing label without sectors (in [`Timetable::meta_strings`]): "K1", "7", "" if unsigned.
    pub label: StrIdx,
    /// Sector part of a rail platform code (in [`Timetable::meta_strings`]): "A-C", "" if none.
    pub sectors: StrIdx,
    /// Atlas compass direction of the edge in degrees, -1 if unknown.
    pub compass: i16,
    /// Bitmask of [`Mode::bit`] over the lines that call here.
    pub modes: u16,
    pub precision: Precision,
    pub access: QuayAccess,
    /// Zero.
    pub pad: [u8; 2],
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Station {
    /// GTFS id of the parent (or of the stop itself if it has no parent), in [`Timetable::meta_strings`].
    pub gtfs_id: StrIdx,
    /// Display name, in [`Timetable::meta_strings`].
    pub name: StrIdx,
    pub pos: LatLon,
    /// DiDok/BPUIC number, 0 if unknown (Swiss feed; a station of another feed has one only where the join found
    /// it). The station's key in its own registry is [`Timetable::station_key`], its country
    /// [`Timetable::station_country`].
    pub didok: u32,
    /// Search ranking weight: departures over the feed, weighted by mode.
    pub weight: u32,
    pub modes: u16,
    /// Zero.
    pub pad: u16,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Agency {
    pub gtfs_id: StrIdx,
    pub name: StrIdx,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Line {
    pub gtfs_route_id: StrIdx,
    /// Public line name: "IC 1", "S3", "10", "N17" (GTFS `route_short_name`), in [`Timetable::meta_strings`].
    pub name: StrIdx,
    /// Swiss product category from `route_desc`: IC, IR, RE, S, T, B, BAT, FUN, PB, GB, SL …, in [`Timetable::meta_strings`].
    pub category: StrIdx,
    pub agency: u32,
    pub route_type: u16,
    pub mode: Mode,
    /// Zero.
    pub pad: u8,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Pattern {
    pub line: LineIdx,
    /// Offset into `Timetable::pattern_stops` / `pattern_flags`.
    pub stops_off: u32,
    /// Trips of this pattern are `trips_off .. trips_off + n_trips`, sorted so
    /// that for every stop position times are non-decreasing (no overtaking).
    pub trips_off: u32,
    pub n_trips: u32,
    pub n_stops: u16,
    /// [`PATTERN_INLAND`], or zero. (This was the record's padding, always zero: the layout is as it was.)
    pub marks: u16,
}

/// One `(pattern, position)` call at a stop ([`Timetable::stop_patterns`]).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct StopPattern {
    pub pattern: PatternIdx,
    pub pos: u16,
    /// Zero.
    pub pad: u16,
}

impl StopPattern {
    #[inline]
    pub const fn new(pattern: PatternIdx, pos: u16) -> Self {
        StopPattern { pattern, pos, pad: 0 }
    }
}

pub const FLAG_NO_PICKUP: u8 = 1;
pub const FLAG_NO_DROPOFF: u8 = 2;
pub const FLAG_PICKUP_ON_REQUEST: u8 = 4;
pub const FLAG_DROPOFF_ON_REQUEST: u8 = 8;
/// The upper four bits of a call's flags ([`inland_of`]): the call is inside a region that keeps the rides wholly
/// inside it for its own feeds' trips (`region::Region::inland`), and the trip is of another region's feed, or of
/// the region's own and stayed seated through with such a trip. The number is the region's
/// (`region::inland_code`, from 1); zero everywhere else, and in every timetable of one region. The rule
/// ([`inland_ride`]) is said of a seated ride: the stretch from boarding a vehicle to getting off it, across every
/// trip the traveller stays seated through. Such a ride that boards and gets off inside a region is offered only if
/// every trip it rides is of the region's own feeds.
pub const FLAG_INLAND_SHIFT: u8 = 4;
/// `Pattern::marks`: some call of the pattern has an inland number. The router's scan of a pattern without the
/// mark is as it always was.
pub const PATTERN_INLAND: u16 = 1;

/// The inland number of a call's flags ([`FLAG_INLAND_SHIFT`]), 0 for none.
#[inline(always)]
pub const fn inland_of(flags: u8) -> u8 {
    flags >> FLAG_INLAND_SHIFT
}

/// The rule of the rides inside a region, the one place it is said. A seated ride is the stretch from boarding a
/// vehicle to getting off it, across every trip the traveller stays seated through. Such a ride that boards and
/// gets off inside a region is offered only if every trip it rides is of the region's own feeds. So: whether the
/// seated ride that boards at a call with flags `board` and gets off at a call with flags `alight` is not offered,
/// `foreign` being whether some trip it rides is not of the own feeds of the region `board` is inside
/// ([`Timetable::trip_foreign_to`]).
#[inline(always)]
pub const fn inland_ride(board: u8, alight: u8, foreign: bool) -> bool {
    inland_refuses(inland_of(board), foreign, alight)
}

/// [`inland_ride`] for a seated ride that boarded inside the region with number `entry` (0: outside every one).
#[inline(always)]
pub const fn inland_refuses(entry: u8, foreign: bool, alight: u8) -> bool {
    foreign && entry != 0 && entry == inland_of(alight)
}

/// Trip materialised from a `frequencies.txt` template (cableways etc.):
/// times are representative, the service runs every `headway_s`.
pub const TRIP_FREQUENCY: u8 = 1;
/// What the timetable (HRDF codes on the whole trip) says about bikes: `(flags & TRIP_BIKES) >> TRIP_BIKES_SHIFT`, one
/// of the `BIKES_*` below, numbered as `Bikes` in the API; 0 where it says nothing.
pub const TRIP_BIKES_SHIFT: u8 = 1;
pub const TRIP_BIKES: u8 = 3 << TRIP_BIKES_SHIFT;
pub const BIKES_ALLOWED: u8 = 1;
pub const BIKES_RESERVATION: u8 = 2;
pub const BIKES_NONE: u8 = 3;
/// What is left of a trip the join cut (kante/docs/JOIN.md, "Who carries what"): another feed's trip carries the rest of the journey.
/// Its id is the feed's id of the whole trip, then `#<from>-<to>`, the calls of that trip it runs
/// ([`Timetable::trip_raw_id`] gives the feed's id).
pub const TRIP_PIECE: u8 = 8;

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct Trip {
    pub pattern: PatternIdx,
    pub service: ServiceIdx,
    pub headsign: StrIdx,
    /// Train / course number (`trip_short_name`), empty string if none.
    pub short_name: StrIdx,
    pub gtfs_id: StrIdx,
    /// Swiss journey id (`original_trip_id`, `ch:1:sjyid:…`); join key to real time
    /// together with the operating day. Empty string if absent.
    pub sjyid: StrIdx,
    /// Real headway in seconds for `TRIP_FREQUENCY` trips, else 0.
    pub headway_s: u16,
    pub flags: u8,
    /// The feed it is from: an index into [`Timetable::feeds`] (0, the first feed, in a timetable of one). This
    /// byte was the record's padding, always zero: the layout is as it was.
    pub feed: FeedIdx,
}

/// A duplicate's id that now means another trip ([`Timetable::trip_aliases`]): the same train in two feeds is kept
/// once (kante/docs/JOIN.md, "Which trips are the same journey"), and the losing feed's live data still names it by the losing id.
///
/// Feeds cut the same train at different places (kante/docs/JOIN.md, "Who carries what": the Swiss feed at the border, DELFI where
/// the operator changes), so one losing trip may be stood for by several kept trips, a stretch each, and keep a
/// stretch of its own: an alias is one such stretch. A losing id has as many aliases as kept trips stand for it,
/// and what is left of the losing trip is a trip (or trips) of its own, with ids of their own and an alias each
/// from the id the feed gave (`from` and `to` then span the whole trip).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct TripAlias {
    /// The losing trip's id as its own feed gives it (no feed prefix), in the string pool.
    pub id: StrIdx,
    /// The trip that was kept (or the piece left of the losing trip itself).
    pub trip: TripIdx,
    /// The days the alias holds: those on which the kept trip stands for the losing one (the losing trip may keep
    /// days of its own, as a trip with its own id), or `NONE`: every day the kept trip runs.
    pub service: ServiceIdx,
    /// The stretch of the kept trip that stands for the losing one: stop positions in the kept trip's pattern,
    /// both included. `0` and [`TripAlias::WHOLE`]: all of it.
    pub from: u16,
    pub to: u16,
    /// The losing trip's feed.
    pub feed: FeedIdx,
    /// Where the two feeds put the run on different operating days: the kept trip's service date is the losing
    /// trip's (the day its feed's live data names) plus this many days. `service` counts the kept trip's days.
    pub days: i8,
    /// Zero.
    pub pad: [u8; 2],
}

impl TripAlias {
    /// `to` of an alias that holds to the kept trip's last stop.
    pub const WHOLE: u16 = u16::MAX;
}

/// Another id of a station ([`Timetable::station_aliases`]): where feeds name the same station, one station is kept
/// under the id of the feed that owns its country, and the ids the others gave it (and the ones links and saved
/// journeys hold) still find it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct StationAlias {
    /// The other id, as `Station::gtfs_id` would hold it (what follows "st:" in the API), in the string pool.
    pub id: StrIdx,
    pub station: StationIdx,
    /// The feed that id is from.
    pub feed: FeedIdx,
    /// Zero.
    pub pad: [u8; 3],
}

/// Another name of a station ([`Timetable::station_names`]). `Station::name` is the name shown; these are the names
/// people may type instead (kante/docs/JOIN.md, "Names and towns").
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct StationName {
    /// The name, in the string pool ([`Timetable::str`]).
    pub name: StrIdx,
    pub station: StationIdx,
    /// The feed that writes it so.
    pub feed: FeedIdx,
    /// [`NAME_OTHER_FEED`] or [`NAME_AS_WRITTEN`].
    pub kind: u8,
    /// Zero.
    pub pad: [u8; 2],
}

/// What a feed that does not own the station calls it: the Swiss feed's "Wien Hbf" for ÖBB's "Wien Hauptbahnhof".
/// A name of the whole station, as good to search by as the name shown.
pub const NAME_OTHER_FEED: u8 = 0;
/// The owning feed's name as it writes it, where the name shown has the town put in front: "Hauptbahnhof" for
/// "Stuttgart Hauptbahnhof". Not a name to find the station by on its own (hundreds of stations share it): it is
/// what a label may read where the town is plain (a map of that town), and what matches together with the town.
pub const NAME_AS_WRITTEN: u8 = 1;

/// The platform another feed names at a call where the trip's own feed names none
/// ([`Timetable::call_stops`]; kante/docs/JOIN.md, "Who carries what"): the Swiss feed's train
/// calls at "München Hbf", and DELFI's copy of the same train, which the join dropped, says "Gleis 12".
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct CallStop {
    pub trip: TripIdx,
    /// The boarding point the other feed names: a stop of the same station as the trip's own stop at `pos`.
    pub stop: StopIdx,
    /// The days it holds (the days the other feed's trip runs, as days of this trip), or `NONE`: every day the
    /// trip runs.
    pub service: ServiceIdx,
    /// The call: a stop position in the trip's pattern.
    pub pos: u16,
    /// The feed that names the platform.
    pub feed: FeedIdx,
    /// Zero.
    pub pad: u8,
}

/// Where a trip's stop times are: its running times `Timetable::times[off ..]`, plus `start`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct TripTimes {
    pub off: u32,
    pub start: Secs,
}

/// A trip's stop times, `[arr₀, dep₀, arr₁, dep₁, …]` ([`Timetable::trip_times`]).
#[derive(Clone, Copy, Debug)]
pub struct Times<'a> {
    /// From the start.
    pub rel: &'a [Secs],
    pub start: Secs,
}

impl<'a> Times<'a> {
    #[inline]
    pub fn len(&self) -> usize {
        self.rel.len()
    }
    #[inline]
    pub fn is_empty(&self) -> bool {
        self.rel.is_empty()
    }
    /// Value `i` (`2 * pos` the arrival at position `pos`, `2 * pos + 1` the departure).
    #[inline]
    pub fn get(&self, i: usize) -> Secs {
        self.rel[i] + self.start
    }
    #[inline]
    pub fn arr(&self, pos: usize) -> Secs {
        self.get(2 * pos)
    }
    #[inline]
    pub fn dep(&self, pos: usize) -> Secs {
        self.get(2 * pos + 1)
    }
    #[inline]
    pub fn last(&self) -> Option<Secs> {
        self.rel.last().map(|&t| t + self.start)
    }
    pub fn iter(&self) -> impl DoubleEndedIterator<Item = Secs> + ExactSizeIterator + 'a {
        let start = self.start;
        self.rel.iter().map(move |&t| t + start)
    }
    pub fn to_vec(&self) -> Vec<Secs> {
        self.iter().collect()
    }
}

/// "Stay seated": `from` ends where `to` starts and the vehicle runs through.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[repr(C)]
pub struct Continuation {
    pub from: TripIdx,
    pub to: TripIdx,
    /// Calendar restricting the link, or `NONE` when it always applies.
    pub service: ServiceIdx,
}

/// What one side of a guaranteed connection names ([`Guarantee`]).
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum GuaranteeScope {
    /// Any vehicle at the stop (`id` is `NONE`).
    Stop = 0,
    /// A vehicle of the line `id` (a feed's `route_id`; every line the import made of that route).
    Line = 1,
    /// The trip `id`.
    Trip = 2,
}

/// A guaranteed connection (`transfers.txt` type 1, GTFS's "timed transfer": the departing vehicle waits for the
/// arriving one). Who arrives at `from_stop` with what `from_scope`/`from` name catches, at `to_stop`, what
/// `to_scope`/`to` name. Every feed's rows, read by one rule; the router's use of them is its own (see
/// `Timetable::guarantees`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Guarantee {
    pub from_stop: StopIdx,
    pub to_stop: StopIdx,
    pub from: u32,
    pub to: u32,
    pub from_scope: GuaranteeScope,
    pub to_scope: GuaranteeScope,
    /// Zero.
    pub pad: [u8; 2],
}

impl Guarantee {
    /// The order of [`Timetable::guarantees`].
    pub fn key(&self) -> (StopIdx, StopIdx, GuaranteeScope, u32, GuaranteeScope, u32) {
        (self.from_stop, self.to_stop, self.from_scope, self.from, self.to_scope, self.to)
    }
}

/// Official minimum transfer time between two Stops (`transfers.txt` type 2).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct OfficialTransfer {
    pub from: StopIdx,
    pub to: StopIdx,
    pub secs: u16,
    /// Zero.
    pub pad: u16,
}

/// A sector sign of a platform ([`Timetable::sector_points`]).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct SectorPoint {
    pub stop: StopIdx,
    pub pos: LatLon,
    /// What the sign says ("A"), ASCII, zeros after it.
    pub name: [u8; 4],
}

impl SectorPoint {
    pub fn name(&self) -> &str {
        std::str::from_utf8(&self.name).unwrap_or("").trim_end_matches('\0')
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Timetable {
    pub feed_version: String,
    /// First service date covered.
    pub start_date: Date,
    /// Number of service dates covered (bits per service calendar).
    pub n_days: u32,

    /// String pool for agencies, lines, stations and stops; index 0 is the empty string.
    pub meta_strings: Strs,
    pub agencies: Arr<Agency>,
    pub lines: Arr<Line>,
    pub stations: Arr<Station>,
    /// CSR: station `st`'s stops are `station_stops[station_stops_off[st] .. station_stops_off[st+1]]`.
    pub station_stops_off: Arr<u32>,
    pub station_stops: Arr<StopIdx>,
    pub stops: Arr<Stop>,

    pub patterns: Arr<Pattern>,
    pub pattern_stops: Arr<StopIdx>,
    pub pattern_flags: Arr<u8>,

    pub trips: Arr<Trip>,
    /// Per trip, where its stop times are: [`Timetable::trip_times`].
    pub trip_times: Arr<TripTimes>,
    /// The trips' running times: for a trip, `2 * n_stops` values (arr₀, dep₀, arr₁, dep₁, …) from its start, once
    /// for all the trips that run the same (2.7 million trips have 114,000 different ones).
    pub times: Arr<Secs>,

    /// String pool for trip attributes; index 0 is the empty string.
    pub strings: Strs,

    /// Service calendars as bitsets, `service_words` u64 per service; bit `d`
    /// is set when the service runs on `start_date + d`.
    pub service_words: u32,
    pub service_bits: Arr<u64>,

    /// CSR: for stop `s`, `stop_patterns[stop_pattern_off[s] .. stop_pattern_off[s+1]]`
    /// lists every (pattern, position) that calls at `s`.
    pub stop_pattern_off: Arr<u32>,
    pub stop_patterns: Arr<StopPattern>,

    /// Sorted by `from`.
    pub continuations: Arr<Continuation>,
    /// Sorted by `(from, to)`.
    pub official_transfers: Arr<OfficialTransfer>,
    /// Guaranteed connections, of every feed; sorted by [`Guarantee::key`], without duplicates.
    pub guarantees: Arr<Guarantee>,

    // ---- several feeds in one timetable (kante/docs/ARCHITECTURE.md, "Several feeds in one timetable"). Everything below is read through the methods
    // (`trip_feed`, `stop_feed`, `station_key`, …): an array left empty (a hand-made timetable, a test's) answers
    // as a timetable of one feed does.
    /// The feeds the timetable was made from, in the order they were joined: the Swiss one first where it is
    /// loaded. `Trip::feed`, `stop_feed` and `station_feed` index it.
    pub feeds: Vec<Feed>,
    /// Per stop: the feed it is from (the first that has it, where two feeds name the same boarding point).
    pub stop_feed: Arr<FeedIdx>,
    /// Per stop: where its position comes from.
    pub stop_source: Arr<PosSource>,
    /// Per station: the feed whose station it is (the one that owns its country, where feeds were joined).
    pub station_feed: Arr<FeedIdx>,
    /// Per station: its country, two lowercase letters (ISO 3166-1 alpha-2: `*b"ch"`), `[0, 0]` where not known.
    pub station_country: Arr<[u8; 2]>,
    /// Per station: its id in its country's registry, as delivered: a SLOID (`ch:1:sloid:7000`), the first three
    /// fields of a DHID or IFOPT (`de:11000:900003201`, `at:49:1349`); empty where the feed gives none.
    pub station_keys: Strs,
    /// Sorted by `(trip, feed, from)`.
    pub trip_aliases: Arr<TripAlias>,
    /// Sorted by `(station, feed)`.
    pub station_aliases: Arr<StationAlias>,
    /// Per line: its colour and the colour of text on it, as its feed gives them (`route_color`,
    /// `route_text_color`), else as its region's list does (`kante_gtfs`, `colours.rs`): `[1, r, g, b, 1, r, g, b]`,
    /// with a 0 in front and zeros where none is given. Empty when no line has one. [`Timetable::line_color`] reads it.
    pub line_colors: Arr<[u8; 8]>,
    /// The sector signs of platforms, where a registry places them (the Swiss one: "A", "B", … along a track),
    /// sorted by `(stop, name)`: [`Timetable::sector_points_of`]. A track's signs are on one boarding point of
    /// it, the first that has the registry id they hang on; its other parts ("5A-C", "5D-F") are the stops of the
    /// same station with the same label.
    pub sector_points: Arr<SectorPoint>,
    /// Per stop: the floor its feed says it is on (`stops.txt`'s `level_id`, `levels.txt`'s `level_index`), in
    /// half floors as [`crate::walk::Level2`] counts them (0 the street, -2 one floor below), and
    /// [`crate::walk::LEVEL_NONE`] where the feed says nothing. Empty when no stop has one (the Swiss feed's have
    /// none: their floors come from the map). [`Timetable::stop_level`] reads it.
    pub stop_levels: Arr<i8>,
    /// The other names of stations, sorted by `(station, kind, feed)`: [`Timetable::station_alt_names`]. Empty
    /// for a timetable of one feed without towns (Switzerland alone).
    pub station_names: Arr<StationName>,
    /// Per station: the town it is in as its country's registry says it ("Stuttgart", "Frankfurt am Main",
    /// "Wien"), empty where none is known. No entries at all when no station has one (Switzerland alone).
    /// [`Timetable::station_town`] reads it.
    pub station_towns: Strs,
    /// The platforms other feeds name at calls of kept trips, sorted by `(trip, pos, service)`:
    /// [`Timetable::call_stops_of`], [`Timetable::call_stop_on`]. The router does not read it.
    pub call_stops: Arr<CallStop>,
    /// Per stop: the least seconds between arriving and leaving again in a change at it, where the stop stands
    /// for a whole station whose platforms the feed does not name (`Precision::Station`: two trains "at the same
    /// point" may be ten platforms apart), and 0 for every other stop. In place of the way the map cannot give:
    /// the walk and the traveller's margin count against it, they are not added to it. Empty when no stop has one
    /// (Switzerland alone). [`Timetable::stop_change_secs`] reads it.
    pub stop_change_secs: Arr<u16>,
    /// Per station: its railway station number (EVA, IBNR: `8000105` for Frankfurt (Main) Hbf, `8103000` for Wien
    /// Hbf), 0 where none is known, as the region's station registries give it (kante_gtfs's `numbers`): what
    /// ticket and timetable links take. Empty when no station has one: a Swiss station's number is in its id
    /// (its SLOID), so the timetable of Switzerland alone has none. [`Timetable::station_number`] reads it.
    pub station_numbers: Arr<u32>,
}

/// The trips of one service date, grouped by pattern (same order as within
/// the pattern, i.e. sorted by time). Cheap to build (one pass over trips).
#[derive(Clone, Debug)]
pub struct DayIndex {
    pub date: Date,
    /// `trips[pat_off[p] .. pat_off[p+1]]` are the active trips of pattern `p`.
    pub pat_off: Vec<u32>,
    pub trips: Vec<TripIdx>,
}

impl DayIndex {
    #[inline]
    pub fn pattern_trips(&self, p: PatternIdx) -> &[TripIdx] {
        &self.trips[self.pat_off[p as usize] as usize..self.pat_off[p as usize + 1] as usize]
    }
}

impl Timetable {
    /// Changes whenever the boarding points do (their ids, order and places): ties caches that refer to stops by
    /// index to the timetable they were made for.
    pub fn stops_fingerprint(&self) -> u64 {
        let mut h: u64 = 0xcbf2_9ce4_8422_2325;
        let mut mix = |v: u64| h = (h ^ v).wrapping_mul(0x0000_0100_0000_01b3);
        mix(self.stops.len() as u64);
        for (i, s) in self.stops.iter().enumerate() {
            for b in self.stop_gtfs_id(i as StopIdx).bytes() {
                mix(b as u64);
            }
            mix(((s.pos.lat as u32 as u64) << 32) | s.pos.lon as u32 as u64);
        }
        h
    }

    #[inline]
    pub fn str(&self, i: StrIdx) -> &str {
        &self.strings[i as usize]
    }

    #[inline]
    pub fn meta_str(&self, i: StrIdx) -> &str {
        self.meta_strings.get(i as usize).unwrap_or("")
    }

    /// The sector signs on boarding point `s` ([`Timetable::sector_points`]).
    pub fn sector_points_of(&self, s: StopIdx) -> &[SectorPoint] {
        let lo = self.sector_points.partition_point(|p| p.stop < s);
        let hi = self.sector_points.partition_point(|p| p.stop <= s);
        &self.sector_points[lo..hi]
    }

    /// The floor boarding point `s` is on as its feed says it (0 the street, -1 one below), `None` where the feed
    /// says nothing ([`Timetable::stop_levels`]).
    pub fn stop_level(&self, s: StopIdx) -> Option<f32> {
        self.stop_levels.get(s as usize).filter(|l| **l != crate::walk::LEVEL_NONE).map(|l| *l as f32 * 0.5)
    }

    /// A line's colour and the colour of text on it, each as `RRGGBB` or empty where it has none
    /// ([`Timetable::line_colors`]).
    pub fn line_color(&self, l: LineIdx) -> (String, String) {
        let hex = |c: &[u8]| if c[0] == 0 { String::new() } else { format!("{:02X}{:02X}{:02X}", c[1], c[2], c[3]) };
        self.line_colors.get(l as usize).map_or_else(Default::default, |c| (hex(&c[..4]), hex(&c[4..])))
    }

    /// Interns a string into [`Timetable::meta_strings`] (index 0 is always `""`).
    pub fn push_meta_str(&mut self, s: &str) -> StrIdx {
        if self.meta_strings.is_empty() {
            self.meta_strings.push("");
        }
        if s.is_empty() {
            return 0;
        }
        let i = self.meta_strings.len() as StrIdx;
        self.meta_strings.push(s);
        i
    }

    #[inline]
    pub fn station_gtfs_id(&self, st: StationIdx) -> &str {
        self.meta_str(self.stations[st as usize].gtfs_id)
    }

    #[inline]
    pub fn station_name(&self, st: StationIdx) -> &str {
        self.meta_str(self.stations[st as usize].name)
    }

    #[inline]
    pub fn station_stops(&self, st: StationIdx) -> &[StopIdx] {
        let i = st as usize;
        if i + 1 >= self.station_stops_off.len() {
            return &[];
        }
        &self.station_stops[self.station_stops_off[i] as usize..self.station_stops_off[i + 1] as usize]
    }

    /// Sets [`Timetable::station_stops_off`] and [`Timetable::station_stops`] from per-station stop lists.
    pub fn set_station_stops(&mut self, per_station: &[Vec<StopIdx>]) {
        let mut off = Vec::with_capacity(per_station.len() + 1);
        let total: usize = per_station.iter().map(Vec::len).sum();
        let mut flat = Vec::with_capacity(total);
        for v in per_station {
            off.push(flat.len() as u32);
            flat.extend_from_slice(v);
        }
        off.push(flat.len() as u32);
        self.station_stops_off = off.into();
        self.station_stops = flat.into();
    }

    /// Rebuilds [`Timetable::station_stops_off`] and [`Timetable::station_stops`] from `stops[i].station`.
    pub fn rebuild_station_stops(&mut self) {
        let n = self.stations.len();
        let mut counts = vec![0u32; n + 1];
        for s in &self.stops {
            if (s.station as usize) < n {
                counts[s.station as usize + 1] += 1;
            }
        }
        for i in 0..n {
            counts[i + 1] += counts[i];
        }
        let mut cur = counts.clone();
        let mut flat = vec![0u32; counts[n] as usize];
        for (i, s) in self.stops.iter().enumerate() {
            if (s.station as usize) < n {
                flat[cur[s.station as usize] as usize] = i as StopIdx;
                cur[s.station as usize] += 1;
            }
        }
        self.station_stops_off = counts.into();
        self.station_stops = flat.into();
    }

    #[inline]
    pub fn stop_gtfs_id(&self, s: StopIdx) -> &str {
        self.meta_str(self.stops[s as usize].gtfs_id)
    }

    #[inline]
    pub fn stop_sloid(&self, s: StopIdx) -> &str {
        self.meta_str(self.stops[s as usize].sloid)
    }

    #[inline]
    pub fn stop_label(&self, s: StopIdx) -> &str {
        self.meta_str(self.stops[s as usize].label)
    }

    #[inline]
    pub fn stop_sectors(&self, s: StopIdx) -> &str {
        self.meta_str(self.stops[s as usize].sectors)
    }

    #[inline]
    pub fn line_gtfs_id(&self, l: LineIdx) -> &str {
        self.meta_str(self.lines[l as usize].gtfs_route_id)
    }

    #[inline]
    pub fn line_name(&self, l: LineIdx) -> &str {
        self.meta_str(self.lines[l as usize].name)
    }

    #[inline]
    pub fn line_category(&self, l: LineIdx) -> &str {
        self.meta_str(self.lines[l as usize].category)
    }

    #[inline]
    pub fn agency_gtfs_id(&self, a: u32) -> &str {
        self.agencies.get(a as usize).map_or("", |ag| self.meta_str(ag.gtfs_id))
    }

    #[inline]
    pub fn agency_name(&self, a: u32) -> &str {
        self.agencies.get(a as usize).map_or("", |ag| self.meta_str(ag.name))
    }

    #[inline]
    pub fn trip_line_idx(&self, t: TripIdx) -> LineIdx {
        self.patterns[self.trips[t as usize].pattern as usize].line
    }

    #[inline]
    pub fn pattern_stops(&self, p: PatternIdx) -> &[StopIdx] {
        let pat = &self.patterns[p as usize];
        &self.pattern_stops[pat.stops_off as usize..pat.stops_off as usize + pat.n_stops as usize]
    }

    #[inline]
    pub fn pattern_flags(&self, p: PatternIdx) -> &[u8] {
        let pat = &self.patterns[p as usize];
        &self.pattern_flags[pat.stops_off as usize..pat.stops_off as usize + pat.n_stops as usize]
    }

    /// Whether a ride on a trip of pattern `p` from position `from` to position `to`, getting off there, is one the
    /// timetable offers: not one wholly inside a region that keeps those for its own feeds' trips ([`inland_ride`]).
    #[inline]
    pub fn ride_offered(&self, p: PatternIdx, from: usize, to: usize) -> bool {
        let pat = &self.patterns[p as usize];
        pat.marks & PATTERN_INLAND == 0 || {
            let f = &self.pattern_flags[pat.stops_off as usize..pat.stops_off as usize + pat.n_stops as usize];
            // (a pattern's trips are of one feed)
            let foreign = pat.n_trips == 0 || self.trip_foreign_to(pat.trips_off, inland_of(f[from]));
            !inland_ride(f[from], f[to], foreign)
        }
    }

    /// The number of the region feed `f` is of, if that region keeps its inland rides (`region::inland_code`); 0
    /// for none.
    pub fn feed_inland_code(&self, f: FeedIdx) -> u8 {
        self.feed(f).and_then(|x| crate::region::of_feed(&x.id)).map_or(0, |(r, _)| crate::region::inland_code(r))
    }

    /// Whether trip `t` is not of the own feeds of the region with inland number `code` ([`inland_ride`]); never for
    /// `code` 0.
    pub fn trip_foreign_to(&self, t: TripIdx, code: u8) -> bool {
        code != 0 && self.feed_inland_code(self.trip_feed(t)) != code
    }

    /// `[arr₀, dep₀, arr₁, dep₁, …]` of a trip.
    #[inline]
    pub fn trip_times(&self, t: TripIdx) -> Times<'_> {
        let n = 2 * self.patterns[self.trips[t as usize].pattern as usize].n_stops as usize;
        let TripTimes { off, start } = self.trip_times[t as usize];
        Times { rel: &self.times[off as usize..off as usize + n], start }
    }

    #[inline]
    pub fn arr(&self, t: TripIdx, pos: usize) -> Secs {
        self.trip_times(t).arr(pos)
    }

    #[inline]
    pub fn dep(&self, t: TripIdx, pos: usize) -> Secs {
        self.trip_times(t).dep(pos)
    }

    /// Sets the stop times of every trip from `all`: those of trip 0, then trip 1, … (`2 * n_stops` each; `patterns`
    /// and `trips` set already). Trips that run the same share their running times.
    pub fn set_times(&mut self, all: &[Secs]) {
        let mut seen: rustc_hash::FxHashMap<Vec<Secs>, u32> = rustc_hash::FxHashMap::default();
        let mut times: Vec<Secs> = Vec::new();
        let mut trip_times = Vec::with_capacity(self.trips.len());
        let mut rel = Vec::new();
        let mut at = 0;
        for trip in self.trips.iter() {
            let n = 2 * self.patterns[trip.pattern as usize].n_stops as usize;
            let t = &all[at..at + n];
            at += n;
            let start = t[0];
            rel.clear();
            rel.extend(t.iter().map(|&x| x - start));
            let off = match seen.get(rel.as_slice()) {
                Some(&off) => off,
                None => {
                    let off = times.len() as u32;
                    times.extend_from_slice(&rel);
                    seen.insert(rel.clone(), off);
                    off
                }
            };
            trip_times.push(TripTimes { off, start });
        }
        assert_eq!(at, all.len(), "set_times: the stop times do not match the trips");
        self.trip_times = trip_times.into();
        self.times = times.into();
    }

    #[inline]
    pub fn trip_line(&self, t: TripIdx) -> &Line {
        &self.lines[self.patterns[self.trips[t as usize].pattern as usize].line as usize]
    }

    #[inline]
    pub fn stop_patterns(&self, s: StopIdx) -> &[StopPattern] {
        &self.stop_patterns[self.stop_pattern_off[s as usize] as usize..self.stop_pattern_off[s as usize + 1] as usize]
    }

    /// Does `service` run on `date`?
    #[inline]
    pub fn service_active(&self, service: ServiceIdx, date: Date) -> bool {
        let d = date - self.start_date;
        if d < 0 || d as u32 >= self.n_days || service == NONE {
            return false;
        }
        let w = self.service_bits[service as usize * self.service_words as usize + (d as usize >> 6)];
        (w >> (d as usize & 63)) & 1 == 1
    }

    #[inline]
    pub fn trip_active(&self, t: TripIdx, date: Date) -> bool {
        self.service_active(self.trips[t as usize].service, date)
    }

    pub fn end_date(&self) -> Date {
        self.start_date + self.n_days as Date - 1
    }

    pub fn day_index(&self, date: Date) -> DayIndex {
        let mut pat_off = Vec::with_capacity(self.patterns.len() + 1);
        let mut trips = Vec::new();
        let in_range = date >= self.start_date && date <= self.end_date();
        for pat in &self.patterns {
            pat_off.push(trips.len() as u32);
            if in_range {
                for t in pat.trips_off..pat.trips_off + pat.n_trips {
                    if self.trip_active(t, date) {
                        trips.push(t);
                    }
                }
            }
        }
        pat_off.push(trips.len() as u32);
        DayIndex { date, pat_off, trips }
    }

    /// In-seat continuations starting from `t`.
    pub fn continuations_from(&self, t: TripIdx) -> &[Continuation] {
        let lo = self.continuations.partition_point(|c| c.from < t);
        let hi = self.continuations.partition_point(|c| c.from <= t);
        &self.continuations[lo..hi]
    }

    /// The guaranteed connections from stop `s` ([`Guarantee`]).
    pub fn guarantees_from(&self, s: StopIdx) -> &[Guarantee] {
        let lo = self.guarantees.partition_point(|g| g.from_stop < s);
        let hi = self.guarantees.partition_point(|g| g.from_stop <= s);
        &self.guarantees[lo..hi]
    }

    /// Official minimum transfer time between two stops, if the feed has one.
    pub fn official_transfer(&self, from: StopIdx, to: StopIdx) -> Option<u16> {
        self.official_transfers
            .binary_search_by(|o| (o.from, o.to).cmp(&(from, to)))
            .ok()
            .map(|i| self.official_transfers[i].secs)
    }

    /// Stable public id of a trip instance, used in the HTTP API.
    pub fn trip_gtfs_id(&self, t: TripIdx) -> &str {
        self.str(self.trips[t as usize].gtfs_id)
    }

    // ---- several feeds (kante/docs/ARCHITECTURE.md, "Several feeds in one timetable")

    /// The feed table's entry, None for a timetable without one (or an index it has not got).
    pub fn feed(&self, f: FeedIdx) -> Option<&Feed> {
        self.feeds.get(f as usize)
    }

    /// The feed with this id.
    pub fn feed_by_id(&self, id: &str) -> Option<FeedIdx> {
        self.feeds.iter().position(|f| f.id == id).map(|i| i as FeedIdx)
    }

    #[inline]
    pub fn trip_feed(&self, t: TripIdx) -> FeedIdx {
        self.trips[t as usize].feed
    }

    /// A trip's id as its own feed gives it: what that feed's live data names it by. The first feed's ids are kept
    /// as delivered; every other feed's are `<feed id>:<id>` in the timetable, so that two feeds' ids cannot meet.
    /// A piece of a trip the join cut ([`TRIP_PIECE`]) has the id of the trip it is a piece of.
    pub fn trip_raw_id(&self, t: TripIdx) -> &str {
        let mut id = self.trip_gtfs_id(t);
        if self.trips[t as usize].flags & TRIP_PIECE != 0 {
            id = id.rsplit_once('#').map_or(id, |(whole, _)| whole);
        }
        match self.trip_feed(t) {
            0 => id,
            f => self.feed(f).and_then(|f| id.strip_prefix(f.id.as_str())?.strip_prefix(':')).unwrap_or(id),
        }
    }

    /// The id a trip (or a line, an agency, a stop without a registry id) of feed `feed` has in the timetable.
    pub fn feed_scoped_id(feed: FeedIdx, feed_id: &str, raw: &str) -> String {
        if feed == 0 {
            raw.to_string()
        } else {
            format!("{feed_id}:{raw}")
        }
    }

    #[inline]
    pub fn stop_feed(&self, s: StopIdx) -> FeedIdx {
        self.stop_feed.get(s as usize).copied().unwrap_or(0)
    }

    #[inline]
    pub fn stop_source(&self, s: StopIdx) -> PosSource {
        self.stop_source.get(s as usize).copied().unwrap_or_default()
    }

    #[inline]
    pub fn station_feed(&self, st: StationIdx) -> FeedIdx {
        self.station_feed.get(st as usize).copied().unwrap_or(0)
    }

    /// The station's key in its country's registry, "" where it has none.
    pub fn station_key(&self, st: StationIdx) -> &str {
        self.station_keys.get(st as usize).unwrap_or("")
    }

    /// The station's country ("ch", "de"), "" where not known.
    pub fn station_country(&self, st: StationIdx) -> &str {
        match self.station_country.get(st as usize) {
            Some(c) if c[0] != 0 => std::str::from_utf8(c).unwrap_or(""),
            _ => "",
        }
    }

    /// The ids of losing duplicates that mean trip `t`.
    pub fn aliases_of_trip(&self, t: TripIdx) -> &[TripAlias] {
        let lo = self.trip_aliases.partition_point(|a| a.trip < t);
        let hi = self.trip_aliases.partition_point(|a| a.trip <= t);
        &self.trip_aliases[lo..hi]
    }

    /// The other ids of station `st`.
    pub fn aliases_of_station(&self, st: StationIdx) -> &[StationAlias] {
        let lo = self.station_aliases.partition_point(|a| a.station < st);
        let hi = self.station_aliases.partition_point(|a| a.station <= st);
        &self.station_aliases[lo..hi]
    }

    /// The other names of station `st` ([`StationName`]); the name itself is [`Timetable::str`] of `name`.
    pub fn station_alt_names(&self, st: StationIdx) -> &[StationName] {
        let lo = self.station_names.partition_point(|n| n.station < st);
        let hi = self.station_names.partition_point(|n| n.station <= st);
        &self.station_names[lo..hi]
    }

    /// The town station `st` is in, "" where none is known ([`Timetable::station_towns`]).
    pub fn station_town(&self, st: StationIdx) -> &str {
        self.station_towns.get(st as usize).unwrap_or("")
    }

    /// The platforms other feeds name at calls of trip `t` ([`Timetable::call_stops`]).
    pub fn call_stops_of(&self, t: TripIdx) -> &[CallStop] {
        let lo = self.call_stops.partition_point(|c| c.trip < t);
        let hi = self.call_stops.partition_point(|c| c.trip <= t);
        &self.call_stops[lo..hi]
    }

    /// The platform another feed names at position `pos` of trip `t` when it runs on service day `date`.
    pub fn call_stop_on(&self, t: TripIdx, pos: usize, date: Date) -> Option<&CallStop> {
        self.call_stops_of(t).iter().find(|c| c.pos as usize == pos && (c.service == NONE || self.service_active(c.service, date)))
    }

    /// The least seconds a change at stop `s` takes from arriving to leaving, 0 where the footpaths say it
    /// ([`Timetable::stop_change_secs`]).
    pub fn stop_change_secs(&self, s: StopIdx) -> u16 {
        self.stop_change_secs.get(s as usize).copied().unwrap_or(0)
    }

    /// Station `st`'s railway station number, 0 where none is known ([`Timetable::station_numbers`]).
    pub fn station_number(&self, st: StationIdx) -> u32 {
        self.station_numbers.get(st as usize).copied().unwrap_or(0)
    }
}

/// A station's registry key and country from the id a feed gives it (its parent's id, or its own): an id that starts
/// with a country and a colon gives its first three fields and that country (`de:11000:900003201:2:8` and
/// `Pat:49:1349` are `("de:11000:900003201", "de")` and `("at:49:1349", "at")`), a SLOID, whose third field is the
/// word "sloid", its first four (`Parentch:1:sloid:7000` and `ch:1:sloid:7000:1:2` are `("ch:1:sloid:7000", "ch")`).
/// A station the Swiss feed knows by its UIC number only (`Parent8014584`, DiDok 8014584) has no key, and the
/// country of the number's first two digits.
pub fn station_key_of(id: &str, didok: u32) -> (String, [u8; 2]) {
    let id = id.strip_prefix("Parent").or_else(|| id.strip_prefix('P').filter(|r| r.as_bytes().get(2) == Some(&b':'))).unwrap_or(id);
    // (a generated id, "ch:1:sloid:7000_gen:…", names the stop before the underscore; so does DELFI's twin of a
    // station, "de:06412:10_G")
    let id = id.split('_').next().unwrap_or("");
    let b = id.as_bytes();
    if b.len() > 3 && b[2] == b':' && b[0].is_ascii_lowercase() && b[1].is_ascii_lowercase() {
        let n = if id.split(':').nth(2) == Some("sloid") { 4 } else { 3 };
        let key: Vec<&str> = id.split(':').take(n).collect();
        if key.len() == n && key.iter().all(|f| !f.is_empty()) {
            return (key.join(":"), [b[0], b[1]]);
        }
    }
    (String::new(), uic_country(didok))
}

/// The country of a UIC station number (7 digits: the first two are the UIC country code), `[0, 0]` for one this
/// table has not got.
pub fn uic_country(uic: u32) -> [u8; 2] {
    if !(1_000_000..10_000_000).contains(&uic) {
        return [0, 0];
    }
    *match uic / 100_000 {
        51 => b"pl",
        54 => b"cz",
        55 => b"hu",
        56 => b"sk",
        70 => b"gb",
        71 => b"es",
        74 => b"se",
        76 => b"no",
        78 => b"hr",
        79 => b"si",
        80 => b"de",
        81 => b"at",
        82 => b"lu",
        83 => b"it",
        84 => b"nl",
        85 => b"ch",
        86 => b"dk",
        87 => b"fr",
        88 => b"be",
        _ => return [0, 0],
    }
}

crate::flat_enum!(Mode: u8);
crate::flat_enum!(Precision: u8);
crate::flat_enum!(QuayAccess: u8);
crate::flat_enum!(PosSource: u8);
crate::flat_enum!(GuaranteeScope: u8);
crate::flat_struct!(Stop: u32, u32, u32, LatLon, u32, u32, i16, u16, Precision, QuayAccess, [u8; 2]);
crate::flat_struct!(Station: u32, u32, LatLon, u32, u32, u16, u16);
crate::flat_struct!(Agency: u32, u32);
crate::flat_struct!(Line: u32, u32, u32, u32, u16, Mode, u8);
crate::flat_struct!(Pattern: u32, u32, u32, u32, u16, u16);
crate::flat_struct!(StopPattern: u32, u16, u16);
crate::flat_struct!(OfficialTransfer: u32, u32, u16, u16);
crate::flat_struct!(Guarantee: u32, u32, u32, u32, GuaranteeScope, GuaranteeScope, [u8; 2]);
crate::flat_struct!(Trip: u32, u32, u32, u32, u32, u32, u16, u8, u8);
crate::flat_struct!(TripAlias: u32, u32, u32, u16, u16, u8, i8, [u8; 2]);
crate::flat_struct!(StationAlias: u32, u32, u8, [u8; 3]);
crate::flat_struct!(StationName: u32, u32, u8, u8, [u8; 2]);
crate::flat_struct!(CallStop: u32, u32, u32, u16, u8, u8);
crate::flat_struct!(SectorPoint: u32, LatLon, [u8; 4]);
crate::flat_struct!(Continuation: u32, u32, u32);
crate::flat_struct!(TripTimes: u32, i32);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn station_keys_from_ids() {
        let key = |id: &str, didok: u32| {
            let (k, c) = station_key_of(id, didok);
            (k, String::from_utf8_lossy(&c).trim_matches('\0').to_string())
        };
        assert_eq!(key("Parentch:1:sloid:7000", 8507000), ("ch:1:sloid:7000".into(), "ch".into()));
        assert_eq!(key("ch:1:sloid:7000:1:2", 0), ("ch:1:sloid:7000".into(), "ch".into()));
        assert_eq!(key("ch:1:sloid:1234", 8501234), ("ch:1:sloid:1234".into(), "ch".into()));
        assert_eq!(key("ch:1:sloid:91187_gen:missingSLOID_pf:1", 0), ("ch:1:sloid:91187".into(), "ch".into()));
        assert_eq!(key("Parent8014584", 8014584), (String::new(), "de".into()));
        assert_eq!(key("8101236", 8101236), (String::new(), "at".into()));
        assert_eq!(key("x", 0), (String::new(), String::new()));
        assert_eq!(key("de:11000:900003201:2:8", 0), ("de:11000:900003201".into(), "de".into()));
        assert_eq!(key("de:11000:900003201", 0), ("de:11000:900003201".into(), "de".into()));
        assert_eq!(key("Pat:49:1349", 0), ("at:49:1349".into(), "at".into()));
        assert_eq!(key("at:49:1349:0:1", 0), ("at:49:1349".into(), "at".into()));
        assert_eq!(key("de:11000", 0), (String::new(), String::new()));
        // DELFI (kante/docs/JOIN.md, "Stops and stations of a feed with registry ids"): the "_G" twin of a station is the station; an area may be empty; ids
        // that are no DHID (numbers, typos) have no key
        assert_eq!(key("de:06412:10_G", 0), ("de:06412:10".into(), "de".into()));
        assert_eq!(key("de:06412:10_G_G", 0), ("de:06412:10".into(), "de".into()));
        assert_eq!(key("de:08111:6115::3", 0), ("de:08111:6115".into(), "de".into()));
        assert_eq!(key("000000000012", 0), (String::new(), String::new()));
        assert_eq!(key("cz_55206:", 0), (String::new(), String::new()));
        assert_eq!(key("p:1:2", 0), (String::new(), String::new()));
        assert_eq!(key("NL:1:2", 0), (String::new(), String::new()));
    }

    #[test]
    fn a_timetable_without_a_feed_table_answers_as_one_feed() {
        let mut tt = Timetable { strings: ["", "t1", "delfi:77"].into_iter().collect(), ..Default::default() };
        tt.trips = vec![
            Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 1, sjyid: 0, headway_s: 0, flags: 0, feed: 0 },
            Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 2, sjyid: 0, headway_s: 0, flags: 0, feed: 1 },
        ]
        .into();
        assert_eq!((tt.stop_feed(3), tt.station_feed(3), tt.station_key(3), tt.station_country(3)), (0, 0, "", ""));
        assert_eq!(tt.stop_source(3), PosSource::Unknown);
        assert!(tt.feed(0).is_none() && tt.aliases_of_trip(0).is_empty() && tt.aliases_of_station(0).is_empty());
        // no feed table: the id as it is
        assert_eq!(tt.trip_raw_id(1), "delfi:77");
        tt.feeds = vec![Feed { id: "ch".into(), ..Default::default() }, Feed { id: "delfi".into(), ..Default::default() }];
        assert_eq!((tt.trip_raw_id(0), tt.trip_raw_id(1)), ("t1", "77"));
        assert_eq!(Timetable::feed_scoped_id(1, "delfi", "77"), "delfi:77");
        assert_eq!(Timetable::feed_scoped_id(0, "ch", "t1"), "t1");
        assert_eq!(tt.feed_by_id("delfi"), Some(1));
        tt.station_country = vec![*b"ch", [0, 0]].into();
        tt.station_keys = ["ch:1:sloid:7000", ""].into_iter().collect();
        assert_eq!((tt.station_country(0), tt.station_country(1), tt.station_key(0), tt.station_key(1)), ("ch", "", "ch:1:sloid:7000", ""));
        tt.trip_aliases = vec![TripAlias { id: 2, trip: 0, service: NONE, from: 0, to: TripAlias::WHOLE, feed: 1, days: 0, pad: [0; 2] }].into();
        assert_eq!(tt.aliases_of_trip(0).len(), 1);
        assert!(tt.aliases_of_trip(1).is_empty());
    }

    /// The record's bytes are what they were before `pad` became `feed`: a cache's trips read as they did.
    #[test]
    fn a_trip_of_the_first_feed_has_the_bytes_it_had() {
        let t = Trip { pattern: 1, service: 2, headsign: 3, short_name: 4, gtfs_id: 5, sjyid: 6, headway_s: 7, flags: 8, feed: 0 };
        assert_eq!(std::mem::size_of::<Trip>(), 28);
        // SAFETY: Trip is Flat (no padding).
        let b = unsafe { std::slice::from_raw_parts(&t as *const Trip as *const u8, 28) };
        assert_eq!(b[26..], [8, 0]);
    }
}
