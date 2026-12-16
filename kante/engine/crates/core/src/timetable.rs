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

/// Cache schema tag; bump on any layout or import output change (`kante build` tracks tags, not code).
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
    /// API / tile string name.
    pub fn as_str(self) -> &'static str { match self { Self::Edge => "edge", Self::EdgeAtStation => "edge-at-station", Self::Station => "station" } }
}

/// Origin of `Stop::pos` (`Timetable::stop_source`), for credits, join reports, and source priority (kante/docs/ARCHITECTURE.md, "Several feeds in one timetable").
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[repr(u8)]
pub enum PosSource {
    #[default] Unknown = 0, // unrecorded / hand-made
    Feed = 1,               // feed `stops.txt`
    Atlas = 2,              // CH ATLAS boarding point / sector centroid
    ZhvQuay = 3,            // DE zHV quay (Steig)
    Osm = 4,                // OSM `ref:IFOPT` or matched platform
    Override = 5,           // checked-in join override
}

impl PosSource {
    pub fn as_str(self) -> &'static str {
        match self { Self::Unknown => "", Self::Feed => "feed", Self::Atlas => "atlas", Self::ZhvQuay => "zhv", Self::Osm => "osm", Self::Override => "override" }
    }
}

/// Source feed metadata (`Timetable::feeds`): API region meta, join ownership, and live matching (`id` prefixes non-first feed ids).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Feed {
    pub id: String,            // stable `[a-z0-9-]+` (`FeedSource::id`), e.g. "ch", "delfi", "mvo-rail"
    pub name: String,          // publisher name
    pub version: String,       // `feed_info.txt` version or file date
    pub countries: Vec<String>,// lowercase ISO 3166-1 alpha-2 codes whose stations this feed canonically owns
    pub start_date: Date,
    pub end_date: Date,
    pub attribution: String,   // required credit line
    pub timezone: String,      // IANA tz ("Europe/Zurich")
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
    /// GTFS `stop_id` (in [`Timetable::meta_strings`]; may be generated, e.g. `…_gen:…_pf:5A-C`).
    pub gtfs_id: StrIdx,
    /// Boarding-point registry id in [`Timetable::meta_strings`] (CH SLOID, DE DHID, AT IFOPT; 0 if none), join key to registry & live.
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
    pub precision: Precision, pub access: QuayAccess, pub pad: [u8; 2],
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Station {
    /// GTFS id of the parent (or of the stop itself if it has no parent), in [`Timetable::meta_strings`].
    pub gtfs_id: StrIdx,
    /// Display name, in [`Timetable::meta_strings`].
    pub name: StrIdx,
    pub pos: LatLon,
    /// DiDok/BPUIC number, 0 if unknown (CH, or joined foreign stations); see [`Timetable::station_key`] / [`Timetable::station_country`].
    pub didok: u32,
    /// Search ranking weight: departures over the feed, weighted by mode.
    pub weight: u32,
    pub modes: u16,
    pub pad: u16,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Agency { pub gtfs_id: StrIdx, pub name: StrIdx }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Line {
    pub gtfs_route_id: StrIdx,
    /// Public line name: "IC 1", "S3", "10", "N17" (GTFS `route_short_name`), in [`Timetable::meta_strings`].
    pub name: StrIdx,
    /// Swiss product category from `route_desc`: IC, IR, RE, S, T, B, BAT, FUN, PB, GB, SL …, in [`Timetable::meta_strings`].
    pub category: StrIdx,
    pub agency: u32,
    pub route_type: u16, pub mode: Mode, pub pad: u8,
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
    /// [`PATTERN_INLAND`] or 0 (reuses former padding, preserving layout).
    pub marks: u16,
}

/// One `(pattern, position)` call at a stop ([`Timetable::stop_patterns`]).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct StopPattern { pub pattern: PatternIdx, pub pos: u16, pub pad: u16 }

impl StopPattern {
    #[inline] pub const fn new(pattern: PatternIdx, pos: u16) -> Self { StopPattern { pattern, pos, pad: 0 } }
}

pub const FLAG_NO_PICKUP: u8 = 1;
pub const FLAG_NO_DROPOFF: u8 = 2;
pub const FLAG_PICKUP_ON_REQUEST: u8 = 4;
pub const FLAG_DROPOFF_ON_REQUEST: u8 = 8;
/// Upper 4 bits of call flags: 1-based `region::inland_code` when a foreign/continued trip calls inside an inland-restricted region (0 otherwise).
pub const FLAG_INLAND_SHIFT: u8 = 4;
/// `Pattern::marks`: pattern has at least one call with an inland code (patterns without it scan unchanged).
pub const PATTERN_INLAND: u16 = 1;

/// Inland region code from call flags (`0` = none).
#[inline(always)] pub const fn inland_of(flags: u8) -> u8 { flags >> FLAG_INLAND_SHIFT }

/// Whether a seated ride boarding at `board` and alighting at `alight` is refused (both inside the same inland region while riding a `foreign` trip).
#[inline(always)] pub const fn inland_ride(board: u8, alight: u8, foreign: bool) -> bool { inland_refuses(inland_of(board), foreign, alight) }

/// [`inland_ride`] given the boarding call's inland code `entry` (`0` = outside).
#[inline(always)] pub const fn inland_refuses(entry: u8, foreign: bool, alight: u8) -> bool { foreign && entry != 0 && entry == inland_of(alight) }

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
/// Remainder of a trip cut by the join (kante/docs/JOIN.md, "Who carries what"); id is `<raw>#<from>-<to>` ([`Timetable::trip_raw_id`] strips suffix).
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
    /// Index into [`Timetable::feeds`] (0 in single-feed timetables; reuses former padding byte).
    pub feed: FeedIdx,
}

/// Stretch of a kept trip standing in for a deduplicated losing trip's live id ([`Timetable::trip_aliases`]; kante/docs/JOIN.md, "Which trips are the same journey" / "Who carries what").
/// `id` is the losing feed's raw id (`strings`), `service` restricts kept-trip days (`NONE` = all), `from..=to` are inclusive pattern positions (`0..=WHOLE` = full trip), `days` is `kept_date - losing_date`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct TripAlias {
    pub id: StrIdx, pub trip: TripIdx, pub service: ServiceIdx,
    pub from: u16, pub to: u16, pub feed: FeedIdx, pub days: i8, pub pad: [u8; 2],
}

impl TripAlias {
    /// `to` value covering through the kept trip's last stop.
    pub const WHOLE: u16 = u16::MAX;
}

/// Non-canonical station id from another feed (`id` in `strings`, what follows `"st:"` in the API) mapping to canonical `station`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct StationAlias { pub id: StrIdx, pub station: StationIdx, pub feed: FeedIdx, pub pad: [u8; 3] }

/// Alternate station name (`name` in `strings`, `kind`: [`NAME_OTHER_FEED`] or [`NAME_AS_WRITTEN`]; kante/docs/JOIN.md, "Names and towns").
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct StationName { pub name: StrIdx, pub station: StationIdx, pub feed: FeedIdx, pub kind: u8, pub pad: [u8; 2] }

/// Name used by a non-owning feed (e.g. CH "Wien Hbf" for AT "Wien Hauptbahnhof"); searchable standalone.
pub const NAME_OTHER_FEED: u8 = 0;
/// Owning feed's unprefixed name (e.g. "Hauptbahnhof" for "Stuttgart Hauptbahnhof"); searchable with town / local map labels.
pub const NAME_AS_WRITTEN: u8 = 1;

/// Platform (`stop`) named by another `feed` at kept `trip` position `pos` on `service` days (`NONE` = all; kante/docs/JOIN.md, "Who carries what").
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct CallStop { pub trip: TripIdx, pub stop: StopIdx, pub service: ServiceIdx, pub pos: u16, pub feed: FeedIdx, pub pad: u8 }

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

/// Scope of one side of a [`Guarantee`]: `Stop` (`id == NONE`), `Line` (`LineIdx`), or `Trip` (`TripIdx`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[repr(u8)]
pub enum GuaranteeScope { Stop = 0, Line = 1, Trip = 2 }

/// Guaranteed connection (`transfers.txt` type 1 / timed transfer): arriving `from_scope`/`from` at `from_stop` catches `to_scope`/`to` at `to_stop`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct Guarantee {
    pub from_stop: StopIdx, pub to_stop: StopIdx, pub from: u32, pub to: u32,
    pub from_scope: GuaranteeScope, pub to_scope: GuaranteeScope, pub pad: [u8; 2],
}

impl Guarantee {
    /// Sort key of [`Timetable::guarantees`].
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
    pub pad: u16,
}

/// Platform sector sign ([`Timetable::sector_points`]); `name` is NUL-padded ASCII (e.g. `"A"`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[repr(C)]
pub struct SectorPoint { pub stop: StopIdx, pub pos: LatLon, pub name: [u8; 4] }

impl SectorPoint {
    pub fn name(&self) -> &str { std::str::from_utf8(&self.name).unwrap_or("").trim_end_matches('\0') }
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
    /// Guaranteed connections across all feeds, deduplicated and sorted by [`Guarantee::key`].
    pub guarantees: Arr<Guarantee>,

    // ---- multi-feed & optional tables (kante/docs/ARCHITECTURE.md, "Several feeds in one timetable"); read via methods so empty arrays fall back cleanly.
    /// Joined feeds in table order (CH first when present); indexed by `Trip::feed`, `stop_feed`, `station_feed`.
    pub feeds: Vec<Feed>,
    pub stop_feed: Arr<FeedIdx>,
    pub stop_source: Arr<PosSource>,
    pub station_feed: Arr<FeedIdx>,
    /// Per-station lowercase ISO 3166-1 alpha-2 country (`[0, 0]` if unknown).
    pub station_country: Arr<[u8; 2]>,
    /// Per-station registry key (SLOID / 3-field DHID or IFOPT; empty if none).
    pub station_keys: Strs,
    /// Sorted by `(trip, feed, from)` / `(station, feed)`.
    pub trip_aliases: Arr<TripAlias>,
    pub station_aliases: Arr<StationAlias>,
    /// Per-line `[has_bg, r, g, b, has_fg, r, g, b]` from feed or region colour table (`Timetable::line_color`).
    pub line_colors: Arr<[u8; 8]>,
    /// Platform sector signs sorted by `(stop, name)` (`Timetable::sector_points_of`), attached to the first stop sharing the track's registry id.
    pub sector_points: Arr<SectorPoint>,
    /// Per-stop feed level in half-floors (`Level2`, `LEVEL_NONE` if absent; `Timetable::stop_level`).
    pub stop_levels: Arr<i8>,
    /// Alternate station names sorted by `(station, kind, feed)` (`Timetable::station_alt_names`).
    pub station_names: Arr<StationName>,
    /// Per-station registry town name (`Timetable::station_town`; empty if none).
    pub station_towns: Strs,
    /// Cross-feed call platform overrides sorted by `(trip, pos, service)` (`call_stops_of` / `call_stop_on`; unused by router).
    pub call_stops: Arr<CallStop>,
    /// Per-stop min transfer seconds for `Precision::Station` stops (walk + margin count against it; 0 elsewhere; `stop_change_secs`).
    pub stop_change_secs: Arr<u16>,
    /// Per-station EVA/IBNR railway number (0 if unknown; `station_number`; empty for CH-only timetables).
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

    #[inline] pub fn meta_str(&self, i: StrIdx) -> &str { self.meta_strings.get(i as usize).unwrap_or("") }

    /// Feed-reported floor of boarding point `s` (`0.0` = street, `-1.0` = one below; [`Timetable::stop_levels`]).
    pub fn stop_level(&self, s: StopIdx) -> Option<f32> {
        self.stop_levels.get(s as usize).filter(|&&l| l != crate::walk::LEVEL_NONE).map(|&l| l as f32 * 0.5)
    }

    /// Line background and text colours as `RRGGBB` hex or empty strings ([`Timetable::line_colors`]).
    pub fn line_color(&self, l: LineIdx) -> (String, String) {
        let hex = |c: &[u8]| if c[0] == 0 { String::new() } else { format!("{:02X}{:02X}{:02X}", c[1], c[2], c[3]) };
        self.line_colors.get(l as usize).map_or_else(Default::default, |c| (hex(&c[..4]), hex(&c[4..])))
    }

    /// Interns a string into [`Timetable::meta_strings`] (index 0 is always `""`).
    pub fn push_meta_str(&mut self, s: &str) -> StrIdx {
        if self.meta_strings.is_empty() { self.meta_strings.push(""); }
        if s.is_empty() { return 0; }
        let i = self.meta_strings.len() as StrIdx;
        self.meta_strings.push(s);
        i
    }

    #[inline]
    pub fn station_stops(&self, st: StationIdx) -> &[StopIdx] {
        let i = st as usize;
        if i + 1 >= self.station_stops_off.len() { return &[]; }
        &self.station_stops[self.station_stops_off[i] as usize..self.station_stops_off[i + 1] as usize]
    }

    /// Sets `station_stops_off` and `station_stops` CSR arrays from per-station stop lists.
    pub fn set_station_stops(&mut self, per_station: &[Vec<StopIdx>]) {
        let (mut off, mut flat) = (Vec::with_capacity(per_station.len() + 1), Vec::with_capacity(per_station.iter().map(Vec::len).sum()));
        for v in per_station { off.push(flat.len() as u32); flat.extend_from_slice(v); }
        off.push(flat.len() as u32);
        (self.station_stops_off, self.station_stops) = (off.into(), flat.into());
    }

    /// Rebuilds `station_stops_off` and `station_stops` CSR arrays from `stops[i].station`.
    pub fn rebuild_station_stops(&mut self) {
        let (n, mut counts) = (self.stations.len(), vec![0u32; self.stations.len() + 1]);
        for s in &self.stops { if (s.station as usize) < n { counts[s.station as usize + 1] += 1; } }
        for i in 0..n { counts[i + 1] += counts[i]; }
        let (mut cur, mut flat) = (counts.clone(), vec![0u32; counts[n] as usize]);
        for (i, s) in self.stops.iter().enumerate() {
            if (s.station as usize) < n { flat[cur[s.station as usize] as usize] = i as StopIdx; cur[s.station as usize] += 1; }
        }
        (self.station_stops_off, self.station_stops) = (counts.into(), flat.into());
    }

    #[inline] pub fn trip_line_idx(&self, t: TripIdx) -> LineIdx { self.patterns[self.trips[t as usize].pattern as usize].line }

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

    /// Whether riding pattern `p` from `from` to `to` is allowed under inland cabotage rules ([`inland_ride`]).
    #[inline]
    pub fn ride_offered(&self, p: PatternIdx, from: usize, to: usize) -> bool {
        let pat = &self.patterns[p as usize];
        pat.marks & PATTERN_INLAND == 0 || {
            let f = self.pattern_flags(p);
            let foreign = pat.n_trips == 0 || self.trip_foreign_to(pat.trips_off, inland_of(f[from])); // pattern's trips share one feed
            !inland_ride(f[from], f[to], foreign)
        }
    }

    /// Inland code of feed `f`'s region (`region::inland_code`), or 0.
    pub fn feed_inland_code(&self, f: FeedIdx) -> u8 {
        self.feed(f).and_then(|x| crate::region::of_feed(&x.id)).map_or(0, |(r, _)| crate::region::inland_code(r))
    }

    /// Whether trip `t` does not belong to the region with inland `code` (false for `code == 0`).
    pub fn trip_foreign_to(&self, t: TripIdx, code: u8) -> bool { code != 0 && self.feed_inland_code(self.trip_feed(t)) != code }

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
        range_by(&self.continuations, t, |c| c.from)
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
    pub fn feed(&self, f: FeedIdx) -> Option<&Feed> { self.feeds.get(f as usize) }
    pub fn feed_by_id(&self, id: &str) -> Option<FeedIdx> { self.feeds.iter().position(|f| f.id == id).map(|i| i as FeedIdx) }
    #[inline] pub fn trip_feed(&self, t: TripIdx) -> FeedIdx { self.trips[t as usize].feed }

    /// Trip id as delivered by its own feed (strips `<feed>:` prefix on non-first feeds and `#<from>-<to>` on [`TRIP_PIECE`]).
    pub fn trip_raw_id(&self, t: TripIdx) -> &str {
        let mut id = self.trip_gtfs_id(t);
        if self.trips[t as usize].flags & TRIP_PIECE != 0 { id = id.rsplit_once('#').map_or(id, |(w, _)| w); }
        match self.trip_feed(t) {
            0 => id,
            f => self.feed(f).and_then(|f| id.strip_prefix(f.id.as_str())?.strip_prefix(':')).unwrap_or(id),
        }
    }

    /// Scoped timetable id for feed `feed` (`raw` for feed 0, else `"{feed_id}:{raw}"`).
    pub fn feed_scoped_id(feed: FeedIdx, feed_id: &str, raw: &str) -> String {
        if feed == 0 { raw.to_string() } else { format!("{feed_id}:{raw}") }
    }

    /// Station's ISO country (`"ch"`, `"de"`), or `""` if unknown.
    pub fn station_country(&self, st: StationIdx) -> &str {
        self.station_country.get(st as usize).filter(|c| c[0] != 0).and_then(|c| std::str::from_utf8(c).ok()).unwrap_or("")
    }

    /// Cross-feed platform override at position `pos` of trip `t` active on `date`.
    pub fn call_stop_on(&self, t: TripIdx, pos: usize, date: Date) -> Option<&CallStop> {
        self.call_stops_of(t).iter().find(|c| c.pos as usize == pos && (c.service == NONE || self.service_active(c.service, date)))
    }
}

macro_rules! meta_str_getters {
    ($($fn:ident($idx:ty) => $arr:ident.$field:ident),* $(,)?) => {
        impl Timetable { $(#[inline] pub fn $fn(&self, i: $idx) -> &str { self.meta_str(self.$arr[i as usize].$field) })* }
    };
}
meta_str_getters!(
    station_gtfs_id(StationIdx) => stations.gtfs_id, station_name(StationIdx) => stations.name,
    stop_gtfs_id(StopIdx) => stops.gtfs_id, stop_sloid(StopIdx) => stops.sloid,
    stop_label(StopIdx) => stops.label, stop_sectors(StopIdx) => stops.sectors,
    line_gtfs_id(LineIdx) => lines.gtfs_route_id, line_name(LineIdx) => lines.name, line_category(LineIdx) => lines.category,
);

macro_rules! opt_getters {
    (agency: [$($afn:ident => $afield:ident),*]; copy: [$($cfn:ident($cidx:ty) -> $cty:ty => $carr:ident),*];
     strs: [$($sfn:ident($sidx:ty) => $sarr:ident),*]; range: [$($rfn:ident($ridx:ty) -> $rty:ty => $rarr:ident.$rkey:ident),*];) => {
        impl Timetable {
            $(#[inline] pub fn $afn(&self, a: u32) -> &str { self.agencies.get(a as usize).map_or("", |ag| self.meta_str(ag.$afield)) })*
            $(#[inline] pub fn $cfn(&self, i: $cidx) -> $cty { self.$carr.get(i as usize).copied().unwrap_or_default() })*
            $(pub fn $sfn(&self, i: $sidx) -> &str { self.$sarr.get(i as usize).unwrap_or("") })*
            $(pub fn $rfn(&self, k: $ridx) -> &[$rty] { range_by(&self.$rarr, k, |x| x.$rkey) })*
        }
    };
}
opt_getters! {
    agency: [agency_gtfs_id => gtfs_id, agency_name => name];
    copy: [stop_feed(StopIdx) -> FeedIdx => stop_feed, stop_source(StopIdx) -> PosSource => stop_source,
        station_feed(StationIdx) -> FeedIdx => station_feed, stop_change_secs(StopIdx) -> u16 => stop_change_secs,
        station_number(StationIdx) -> u32 => station_numbers];
    strs: [station_key(StationIdx) => station_keys, station_town(StationIdx) => station_towns];
    range: [sector_points_of(StopIdx) -> SectorPoint => sector_points.stop, guarantees_from(StopIdx) -> Guarantee => guarantees.from_stop,
        aliases_of_trip(TripIdx) -> TripAlias => trip_aliases.trip, aliases_of_station(StationIdx) -> StationAlias => station_aliases.station,
        station_alt_names(StationIdx) -> StationName => station_names.station, call_stops_of(TripIdx) -> CallStop => call_stops.trip];
}

/// Subslice of sorted `s` where `f(x) == k` (kept tiny so `continuations_from` inlines in the router hot loop; larger body costs ~2%).
#[inline]
fn range_by<T, K: Ord>(s: &[T], k: K, f: impl Fn(&T) -> K) -> &[T] {
    &s[s.partition_point(|x| f(x) < k)..s.partition_point(|x| f(x) <= k)]
}

/// Extracts `(registry_key, country)` from a feed station id (`Parent`/`P` prefix and `_gen`/`_G` suffix stripped: 4 fields for SLOID, 3 for DHID/IFOPT; else UIC country from `didok`).
pub fn station_key_of(id: &str, didok: u32) -> (String, [u8; 2]) {
    let id = id.strip_prefix("Parent").or_else(|| id.strip_prefix('P').filter(|r| r.as_bytes().get(2) == Some(&b':'))).unwrap_or(id);
    let id = id.split('_').next().unwrap_or("");
    let b = id.as_bytes();
    if b.len() > 3 && b[2] == b':' && b[0].is_ascii_lowercase() && b[1].is_ascii_lowercase() {
        let n = if id.split(':').nth(2) == Some("sloid") { 4 } else { 3 };
        let key: Vec<&str> = id.split(':').take(n).collect();
        if key.len() == n && key.iter().all(|f| !f.is_empty()) { return (key.join(":"), [b[0], b[1]]); }
    }
    (String::new(), uic_country(didok))
}

/// Country code of a 7-digit UIC station number (first two digits), or `[0, 0]`.
pub fn uic_country(uic: u32) -> [u8; 2] {
    if !(1_000_000..10_000_000).contains(&uic) { return [0, 0]; }
    *match uic / 100_000 {
        51 => b"pl", 54 => b"cz", 55 => b"hu", 56 => b"sk", 70 => b"gb", 71 => b"es",
        74 => b"se", 76 => b"no", 78 => b"hr", 79 => b"si", 80 => b"de", 81 => b"at",
        82 => b"lu", 83 => b"it", 84 => b"nl", 85 => b"ch", 86 => b"dk", 87 => b"fr", 88 => b"be",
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
        // DELFI (kante/docs/JOIN.md): "_G" twin is the station; area may be empty; non-DHID ids have no key.
        let cases = [
            ("Parentch:1:sloid:7000", 8507000, "ch:1:sloid:7000", "ch"), ("ch:1:sloid:7000:1:2", 0, "ch:1:sloid:7000", "ch"),
            ("ch:1:sloid:1234", 8501234, "ch:1:sloid:1234", "ch"), ("ch:1:sloid:91187_gen:missingSLOID_pf:1", 0, "ch:1:sloid:91187", "ch"),
            ("Parent8014584", 8014584, "", "de"), ("8101236", 8101236, "", "at"), ("x", 0, "", ""),
            ("de:11000:900003201:2:8", 0, "de:11000:900003201", "de"), ("de:11000:900003201", 0, "de:11000:900003201", "de"),
            ("Pat:49:1349", 0, "at:49:1349", "at"), ("at:49:1349:0:1", 0, "at:49:1349", "at"), ("de:11000", 0, "", ""),
            ("de:06412:10_G", 0, "de:06412:10", "de"), ("de:06412:10_G_G", 0, "de:06412:10", "de"),
            ("de:08111:6115::3", 0, "de:08111:6115", "de"), ("000000000012", 0, "", ""),
            ("cz_55206:", 0, "", ""), ("p:1:2", 0, "", ""), ("NL:1:2", 0, "", ""),
        ];
        for (id, didok, want_k, want_c) in cases {
            let (k, c) = station_key_of(id, didok);
            assert_eq!((k.as_str(), String::from_utf8_lossy(&c).trim_matches('\0')), (want_k, want_c), "{id}");
        }
    }

    #[test]
    fn feeds_aliases_and_trip_layout() {
        let mut tt = Timetable { strings: ["", "t1", "delfi:77"].into_iter().collect(), ..Default::default() };
        let trip = |gtfs_id, feed| Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, headway_s: 0, flags: 0, feed };
        tt.trips = vec![trip(1, 0), trip(2, 1)].into();
        assert_eq!((tt.stop_feed(3), tt.station_feed(3), tt.station_key(3), tt.station_country(3), tt.stop_source(3)), (0, 0, "", "", PosSource::Unknown));
        assert!(tt.feed(0).is_none() && tt.aliases_of_trip(0).is_empty() && tt.aliases_of_station(0).is_empty());
        assert_eq!(tt.trip_raw_id(1), "delfi:77"); // no feed table: id as-is
        tt.feeds = vec![Feed { id: "ch".into(), ..Default::default() }, Feed { id: "delfi".into(), ..Default::default() }];
        assert_eq!((tt.trip_raw_id(0), tt.trip_raw_id(1), tt.feed_by_id("delfi")), ("t1", "77", Some(1)));
        assert_eq!((Timetable::feed_scoped_id(1, "delfi", "77"), Timetable::feed_scoped_id(0, "ch", "t1")), ("delfi:77".into(), "t1".into()));
        tt.station_country = vec![*b"ch", [0, 0]].into();
        tt.station_keys = ["ch:1:sloid:7000", ""].into_iter().collect();
        assert_eq!((tt.station_country(0), tt.station_country(1), tt.station_key(0), tt.station_key(1)), ("ch", "", "ch:1:sloid:7000", ""));
        tt.trip_aliases = vec![TripAlias { id: 2, trip: 0, service: NONE, from: 0, to: TripAlias::WHOLE, feed: 1, days: 0, pad: [0; 2] }].into();
        assert_eq!((tt.aliases_of_trip(0).len(), tt.aliases_of_trip(1).len()), (1, 0));

        // The record's bytes are what they were before `pad` became `feed`: a cache's trips read as they did.
        let t = Trip { pattern: 1, service: 2, headsign: 3, short_name: 4, gtfs_id: 5, sjyid: 6, headway_s: 7, flags: 8, feed: 0 };
        assert_eq!(std::mem::size_of::<Trip>(), 28);
        // SAFETY: Trip is Flat (no padding).
        let b = unsafe { std::slice::from_raw_parts(&t as *const Trip as *const u8, 28) };
        assert_eq!(b[26..], [8, 0]);
    }
}
