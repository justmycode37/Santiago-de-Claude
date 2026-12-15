//! The engine's answers and requests as its own code builds and reads them. They go out and come in as the API's
//! messages (kante/proto) through `wire.rs`.

#[derive(Clone, Debug, Default)]
pub struct LineBadge {
    pub name: String,
    pub category: String,
    pub mode: &'static str,
    pub operator: String,
    /// The line's colour and the colour of text on it, `RRGGBB`; empty where the timetable has none
    /// (`Timetable::line_colors`).
    pub color: String,
    pub text_color: String,
}

#[derive(Clone, Debug, Default)]
pub struct Place {
    pub id: String,
    pub kind: &'static str,
    pub name: String,
    pub detail: Option<String>,
    pub lat: f64,
    pub lon: f64,
    pub modes: Option<Vec<&'static str>>,
    pub dist_m: Option<u32>,
    /// `Search`: what to draw for it ("station", "address", or for a place "restaurant", "museum" …;
    /// the keys are listed in kante/docs/SEARCH.md).
    pub icon: Option<String>,
    /// `Search`, places: their category ("Restaurant"), also the first part of `detail`.
    pub category: Option<String>,
    /// `Search`, places: cuisine, opening hours, website, phone, photo, Wikidata items, when mapped.
    pub info: Option<kante_search::PoiInfo>,
    /// `Search`, places: how well known, 0…100 (an index with places by kind).
    pub prominence: Option<u32>,
    /// `Search`, places: the OpenStreetMap tag that makes it this kind ("amenity:pharmacy").
    pub tag: Option<String>,
}

pub struct SearchResponse {
    pub results: Vec<Place>,
}

#[derive(Clone, Debug)]
pub struct QuaySide {
    pub street: String,
    pub side: &'static str,
    pub of: &'static str,
    pub text: String,
}

#[derive(Clone, Debug)]
pub struct Quay {
    pub id: String,
    pub sloid: String,
    pub station_id: String,
    pub station_name: String,
    pub label: String,
    pub sectors: Option<String>,
    pub noun: &'static str,
    pub lat: f64,
    pub lon: f64,
    pub precision: &'static str,
    pub level: Option<f32>,
    pub side: Option<QuaySide>,
    pub access: Option<&'static str>,
    pub modes: Vec<&'static str>,
    /// Its station's railway number where `station_id` does not say it (engine.proto, `Quay.station_number`).
    pub station_number: Option<u32>,
}

#[derive(Clone, Debug)]
pub struct PlanOptions {
    pub walk_speed: f32,
    pub stairs: String,
    pub escalators: bool,
    pub wheelchair: bool,
    /// How much hills matter for the way taken: "ignore" (the quickest way, hills or not), "normal" (a flatter way
    /// when it is little longer), "avoid" (a flatter way even when it is a few minutes longer). Walking times count
    /// hills whatever this says.
    pub hills: String,
    /// At a change with time to spare, walk a flatter way (as "avoid" would) when it still leaves a minute in
    /// hand. Not with `hills: "ignore"` or `"avoid"` (that walks the flatter way anyway).
    pub flatter_changes: bool,
    /// Seconds added to every change, on top of the walk between the two boarding points (0: a change takes that
    /// walk and no more).
    pub transfer_margin_s: i32,
    /// The longest walk to the first stop and from the last. A journey with a longer one (up to twice as long) is
    /// offered beside the others where it has half an hour on them, and where nothing can be reached within it
    /// (`App::plan`); it carries a `long-walk` alert.
    pub max_walk_min: f32,
    pub modes: Option<Vec<String>>,
    /// The most changes a journey may have; left out: as many as the planner can follow (`kante_raptor::MAX_RIDES`
    /// rides).
    pub max_transfers: Option<u8>,
}

impl Default for PlanOptions {
    fn default() -> Self {
        PlanOptions {
            walk_speed: 1.3,
            stairs: "ok".into(),
            escalators: true,
            wheelchair: false,
            hills: "normal".into(),
            flatter_changes: true,
            transfer_margin_s: 0,
            max_walk_min: 20.0,
            modes: None,
            max_transfers: None,
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct PlaceRef {
    pub id: Option<String>,
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub name: Option<String>,
    /// `PlanWalk` only: a boarding point (quay id or SLOID). The walk then starts or ends on that
    /// platform or bay, on its floor, as a change in a journey does; `lat`/`lon` are ignored.
    pub quay: Option<String>,
    /// `PlanWalk` only: the point as it is (where a station model's own paths begin), not the door of the
    /// building it lies in.
    pub exact: bool,
    /// `PlanWalk`, `from` only: which way the walker is going there (degrees, 0 = north, clockwise; a walk asked
    /// again from where GPS has someone on the move). A way that turns back on it counts more in route choice, so
    /// of two ways about as long the one straight on is taken (`kante_walk::Heading`). Its time is never changed.
    pub heading: Option<f32>,
}

#[derive(Clone, Debug)]
pub struct OnboardRef {
    pub trip_id: String,
    pub service_date: String,
    pub next_seq: Option<u16>,
}

#[derive(Clone, Debug)]
pub struct PlanRequest {
    pub from: Option<PlaceRef>,
    pub to: PlaceRef,
    pub time: Option<crate::moment::Moment>,
    pub arrive_by: bool,
    pub onboard: Option<OnboardRef>,
    pub options: PlanOptions,
    pub page: Option<crate::plan::Page>,
}

#[derive(Clone, Debug)]
pub struct WalkRequest {
    pub from: PlaceRef,
    pub to: PlaceRef,
    pub options: PlanOptions,
    /// The walk this walker prefers when it takes at most this many seconds, else the quickest (a change asked
    /// again: what there is time for).
    pub limit_s: Option<f32>,
    /// When the walk sets out (Unix seconds): ways closed then (opening hours) are avoided. Without it every way is
    /// open, and the walk is timed from now.
    pub time: Option<crate::moment::Moment>,
}

pub struct PlanResponse {
    pub from: Place,
    pub to: Place,
    pub journeys: Vec<Journey>,
    pub walk_only: Option<Journey>,
    pub earlier: Option<String>,
    pub later: Option<String>,
    pub took_ms: f64,
    pub realtime: bool,
}

#[derive(Clone)]
pub struct Journey {
    pub id: String,
    pub dep: i64,
    pub arr: i64,
    pub duration_s: i64,
    pub transfers: u8,
    pub walk_s: i64,
    pub walk_m: u32,
    pub legs: Vec<Leg>,
    pub alerts: Vec<JourneyAlert>,
}

#[derive(Clone)]
pub struct JourneyAlert {
    pub severity: &'static str,
    pub kind: &'static str,
    pub leg: Option<usize>,
    pub text: String,
}

#[derive(Clone)]
pub enum Leg {
    Ride(RideLeg),
    Walk(WalkLeg),
}

#[derive(Clone)]
pub struct RideLeg {
    pub line: LineBadge,
    pub headsign: String,
    pub number: Option<String>,
    pub trip_id: String,
    pub service_date: String,
    pub from: StopCall,
    pub to: StopCall,
    pub intermediate: Vec<StopCall>,
    pub geometry: Vec<[f64; 2]>,
    /// The way the vehicle takes, on the rails and roads (`geometry` is the straight line through the stops): from
    /// where it stands at the first call (beside the boarding point) to where it stands at the last. Empty where not
    /// known.
    pub path: Vec<[f64; 2]>,
    /// Per call: its vertex in `path`.
    pub path_at: Vec<u32>,
    /// The hops (by the index of the call they start at) where `path` is a straight line: a stop off the map.
    pub straight_hops: Vec<u16>,
    pub stay_on_board: bool,
    pub onboard: bool,
    pub headway_s: Option<u16>,
    pub cancelled: bool,
    pub live: &'static str,
    pub towards: Option<String>,
    pub bearing: Option<f32>,
    /// Other ways to do this ride that keep the rest of the journey as it is (`alternatives.rs`): soonest there first.
    pub other_ways: Vec<OtherWay>,
    /// Where else the change from this ride to the next one works, in the order this ride gets there; the planned
    /// one among them. Empty when there is no other.
    pub change_stops: Vec<ChangeStop>,
    /// Bikes on the trip, as the timetable marks it: a `kante_core::BIKES_*`, 0 where it says nothing.
    pub bikes: u8,
    /// Timetable feed id (`""` for the engine's first feed).
    pub feed: String,
}

/// Another way to do a ride: from where the traveller is before it (the origin, or where the ride before left them)
/// to where the journey goes on after it (the next ride's boarding point in time for it, or the destination at
/// about the same time).
#[derive(Clone)]
pub struct OtherWay {
    /// `ride`: another vehicle (another line, or a later one of the same); `stay`: stay on the ride before to
    /// `alight` and walk on from there; `walk`: walk.
    pub kind: &'static str,
    pub line: Option<LineBadge>,
    pub headsign: Option<String>,
    pub trip_id: Option<String>,
    pub service_date: Option<String>,
    /// Where a ride is boarded.
    pub board: Option<StopCall>,
    /// Where you get off: the ride's stop, or for `stay` the stop of the ride before.
    pub alight: Option<StopCall>,
    /// Seconds on foot in all: to the boarding point and on from where you get off, or the whole walk.
    pub walk_s: i64,
    /// When you set off (unix, live): the ride leaves, you get off the ride before (`stay`), or you start walking.
    pub dep: i64,
    /// When you are where the journey goes on (unix, live): ready at the next ride's boarding point, or at the
    /// destination.
    pub arr: i64,
}

/// A stop two rides of a change share, and whether the change works there (`spare_s` ≥ 0).
#[derive(Clone)]
pub struct ChangeStop {
    /// Getting off the first ride, and boarding the second.
    pub alight: StopCall,
    pub board: StopCall,
    /// The walk between the two (0: the same boarding point).
    pub walk_s: i64,
    /// Time to spare there, after the walk and the traveller's extra change time; negative where the second ride
    /// leaves too soon.
    pub spare_s: i64,
    /// The change the journey makes.
    pub planned: bool,
}

#[derive(Clone)]
pub struct StopCall {
    pub seq: u16,
    pub quay: Quay,
    pub arr: Option<i64>,
    pub dep: Option<i64>,
    pub arr_delay_s: Option<i32>,
    pub dep_delay_s: Option<i32>,
    pub planned_label: Option<String>,
    pub skipped: bool,
    pub on_request: bool,
    /// The times here come from a live feed (reported, or carried on from an
    /// earlier report), not from the timetable. Delays are only live where this is set.
    pub live: bool,
    /// Trains: the occupancy forecast from here on, (first class, second class), 1 low … 3 high, 0 not known.
    pub occupancy: Option<(u8, u8)>,
}

#[derive(Clone)]
pub struct WalkPoint {
    pub name: String,
    pub lat: f64,
    pub lon: f64,
    pub quay: Option<Quay>,
}

#[derive(Clone)]
pub struct WalkLeg {
    pub kind: &'static str,
    pub from: WalkPoint,
    pub to: WalkPoint,
    pub dep: i64,
    pub arr: i64,
    pub duration_s: i64,
    pub distance_m: u32,
    /// Metres climbed and descended (from the terrain model; 0 without one).
    pub climb_m: u32,
    pub descent_m: u32,
    /// A change walked a flatter way than the quickest, because there is time for it.
    pub flatter: Option<FlatterWay>,
    pub stairs_up: u16,
    pub stairs_down: u16,
    pub lifts: u8,
    pub escalators: u8,
    pub step_free: bool,
    pub unmapped_level_changes: u8,
    /// Metres on ways closed at the walk's time (opening hours), taken because no open way would do.
    pub closed_m: u32,
    pub slack_s: Option<i64>,
    pub official_min_s: Option<u16>,
    pub approximate: bool,
    pub geometry: Vec<[f64; 2]>,
    pub levels: Vec<Option<f32>>,
    pub steps: Vec<WalkStep>,
    /// The door of the destination building the walk ends at (its last vertex).
    pub door: Option<WalkDoor>,
    /// The door of the building the walk starts in.
    pub start_door: Option<WalkDoor>,
    /// Vertex ranges under a roof: arcades, passages through buildings, underpasses, indoors.
    pub covered: Vec<WalkCovered>,
    /// Vertices `0 ..= approxStart` are a guess (a straight line across open ground, or out of a building
    /// through no known door); likewise `approxEnd ..` at the end.
    pub approx_start: Option<u32>,
    pub approx_end: Option<u32>,
    /// Vertices `network[0] ..= network[1]` are on the walking network; the others are the straight lines from the
    /// point (into its building's door and out of it) and to the door or point at the end.
    pub network: Option<[u32; 2]>,
    /// Step-free: the destination building has doors, but none is step-free.
    pub no_step_free_door: bool,
    /// A change the timetable guarantees (`Leg::Transfer::guaranteed`).
    pub guaranteed: bool,
    /// It starts or ends with a line through a building or onto another floor (not sent: a journey's alert says so).
    pub unsure_end: bool,
    /// The seconds of the walk drawn (not sent): a journey's first and last walks are timed by it.
    pub drawn_s: Option<i64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FlatterWay {
    /// Seconds longer than the quickest way.
    pub extra_s: i64,
    /// Metres less climbed than on the quickest way.
    pub less_climb_m: u32,
}

#[derive(Clone)]
pub struct WalkDoor {
    pub lat: f64,
    pub lon: f64,
    /// OSM `entrance=*` (main, yes, shop, service, …), or `addr` for a point of the building address register.
    pub kind: &'static str,
    pub addr: Option<String>,
    pub wheelchair: Option<&'static str>,
}

#[derive(Clone)]
pub struct WalkCovered {
    pub kind: &'static str,
    pub from: u32,
    pub to: u32,
}

#[derive(Clone)]
pub struct WalkStep {
    pub kind: &'static str,
    pub text: String,
    pub dist_m: u32,
    pub dur_s: u32,
    pub name: Option<String>,
    pub level: Option<f32>,
    pub to_level: Option<f32>,
    pub from: u32,
    pub to: u32,
}

pub struct DeparturesResponse {
    pub station: Place,
    pub quays: Vec<Quay>,
    pub departures: Vec<Departure>,
    pub realtime: bool,
    /// Asked with `top_up` (api::DepParams): quay id, its own next departures not in `departures`.
    pub top_ups: Vec<(String, Vec<Departure>)>,
}

pub struct Departure {
    pub line: LineBadge,
    pub headsign: String,
    pub number: Option<String>,
    pub trip_id: String,
    pub service_date: String,
    pub seq: u16,
    pub dep: i64,
    pub live: bool,
    pub delay_s: Option<i32>,
    pub cancelled: bool,
    pub quay_id: String,
    pub planned_label: Option<String>,
    pub towards: Option<String>,
    pub bearing: Option<f32>,
    pub headway_s: Option<u16>,
    /// Timetable feed id (`""` for the engine's first feed).
    pub feed: String,
}

pub struct TripResponse {
    pub trip_id: String,
    pub service_date: String,
    pub line: LineBadge,
    pub headsign: String,
    pub number: Option<String>,
    pub calls: Vec<StopCall>,
    pub geometry: Vec<[f64; 2]>,
    /// The way the vehicle takes, on the rails and roads (`geometry` is the straight line through the stops): from
    /// where it stands at the first call (beside the boarding point) to where it stands at the last. Empty where not
    /// known.
    pub path: Vec<[f64; 2]>,
    /// Per call: its vertex in `path`.
    pub path_at: Vec<u32>,
    /// The hops (by the index of the call they start at) where `path` is a straight line: a stop off the map.
    pub straight_hops: Vec<u16>,
    pub live: &'static str,
    pub cancelled: bool,
    pub headway_s: Option<u16>,
    pub live_info: LiveInfo,
    pub position: Option<Position>,
    pub extra: bool,
    /// Timetable feed id (`""` for the engine's first feed).
    pub feed: String,
}

pub struct VehiclesResponse {
    pub t: i64,
    pub vehicles: Vec<Vehicle>,
}

pub struct Vehicle {
    pub trip_id: String,
    pub service_date: String,
    pub line: LineBadge,
    pub headsign: String,
    pub from: [f64; 2],
    pub to: [f64; 2],
    pub dep: i64,
    pub arr: i64,
    pub next_stop: String,
    pub next_seq: u16,
    pub live: &'static str,
    pub frac: f32,
    pub basis: &'static str,
    pub live_info: LiveInfo,
    pub extra: bool,
    /// As on `Position`.
    pub hop_path: Option<String>,
    pub hop_straight: bool,
    /// As on `Position`: `Vehicles` sends only the part of a long hop's way near the window asked about.
    pub hop_span: Option<[f32; 2]>,
    pub point: Option<[f64; 2]>,
    pub heading: Option<f32>,
    /// How it moves on the hop: [accel, brake, cruise] (m/s², m/s², m/s): from `dep`, speeding up at `accel` to
    /// `cruise`, running at it, braking at `brake` into the stop at `arr`. Absent: at an even pace.
    pub motion: Option<[f32; 3]>,
    /// The hop's length on its way, metres (with `motion`).
    pub hop_len: Option<f32>,
    /// The hop after this one: from the stop it stands at (or is heading for, `nextSeq`) on to the next it serves.
    pub onward: Option<Onward>,
    /// The hop before: the way it came along into the stop it stands at (or has left, `seq`), so a page can draw its
    /// whole length on its way.
    pub behind: Option<Behind>,
}

/// The way of the hop a vehicle came along (`Vehicle::behind`): as `hopPath` / `hopSpan` are for the hop it is on.
pub struct Behind {
    pub hop_path: String,
    pub hop_span: Option<[f32; 2]>,
}

/// The hop a vehicle drives after the one it is on (`Vehicle::onward`).
pub struct Onward {
    /// The stop it is heading for then, and its boarding point.
    pub next_seq: u16,
    pub to: [f64; 2],
    /// When it leaves the stop it stands at or is heading for, and reaches `nextSeq` (as `dep`/`arr` are timed).
    pub dep: i64,
    pub arr: i64,
    /// Its way, as `hopPath` / `hopStraight` / `hopSpan` are for the hop it is on.
    pub hop_path: Option<String>,
    pub hop_straight: bool,
    pub hop_span: Option<[f32; 2]>,
    /// How it moves on the hop: [accel, brake, cruise] (m/s², m/s², m/s): from `dep`, speeding up at `accel` to
    /// `cruise`, running at it, braking at `brake` into the stop at `arr`. Absent: at an even pace.
    pub motion: Option<[f32; 3]>,
    /// The hop's length on its way, metres (with `motion`).
    pub hop_len: Option<f32>,
}

pub struct MetaResponse {
    pub feed_version: String,
    pub valid_from: String,
    pub valid_to: String,
    pub walk_bbox: [f64; 4],
    pub realtime: RealtimeMeta,
    /// Optional parts this engine has (see docs/LIVE-API.md).
    pub features: Vec<&'static str>,
    pub counts: Counts,
    pub attribution: Vec<String>,
    /// The commit this engine was built from: `KANTE_COMMIT` at `cargo build`; null for a build without it (a plain
    /// `cargo build`).
    pub commit: Option<&'static str>,
    /// The release this process runs from: the name of the folder its executable is in (`deploy/` builds each
    /// release into a folder of its own, also the same commit again when the data is refreshed); null if the
    /// executable's path cannot be read.
    pub release: Option<String>,
    /// The regions this engine covers (`kante_core::region`): those whose feeds its timetable was made from.
    pub regions: Vec<Region>,
}

/// One region the engine covers (`Meta.regions`).
pub struct Region {
    pub id: &'static str,
    pub name: &'static str,
    pub countries: Vec<&'static str>,
    /// west, south, east, north
    pub bounds: [f64; 4],
    /// The earliest first day to the latest last day of its loaded feeds; empty with none loaded.
    pub valid_from: String,
    pub valid_to: String,
    pub features: Vec<&'static str>,
    pub attribution: Vec<String>,
    pub feeds: Vec<FeedInfo>,
    /// The tariffs of zones it has loaded (GetFare), by id.
    pub fare_networks: Vec<&'static str>,
}

pub struct FeedInfo {
    pub id: String,
    pub name: String,
    pub version: String,
    pub valid_from: String,
    pub valid_to: String,
    /// None: the feed has no live data.
    pub realtime: Option<RealtimeMeta>,
}

#[derive(Clone, Default)]
pub struct RealtimeMeta {
    pub enabled: bool,
    pub source: Option<String>,
    pub updated_at: Option<i64>,
    pub trips: Option<usize>,
    /// Journeys that are not in the timetable (replacement buses, extra trains).
    pub extras: Option<usize>,
    pub error: Option<String>,
    pub feeds: Vec<FeedStatus>,
}

#[derive(Clone)]
pub struct FeedStatus {
    pub name: &'static str,
    /// The live source of the region table ("siri-et", "gtfs-rt", "delfi-rt"): its bit in `TripLive::sources`.
    pub source: &'static str,
    /// The feed's own timestamp of its last document.
    pub updated_at: Option<i64>,
    /// When that document was fetched and parsed.
    pub polled_at: Option<i64>,
    pub journeys: Option<usize>,
    pub matched: Option<usize>,
    pub error: Option<String>,
}

pub struct Counts {
    pub stations: usize,
    pub quays: usize,
    pub trips: usize,
    pub walk_edges: usize,
    /// Doors of buildings the walks may start or end at (0 without `doors.bin`).
    pub doors: usize,
    /// ... of which placed from the official building address register (0 when it was not there at build time).
    pub register_doors: usize,
    /// Walk edges with a slope from the terrain model (0 without `slopes.bin`: walks timed as if flat).
    pub sloped_edges: usize,
}

// ------------------------------------------------------------------ live data (see docs/LIVE-API.md)

/// How sure a trip's live times are.
#[derive(Clone, Debug)]
pub struct LiveInfo {
    /// `observed`, `predicted`, `timetable` or `stale`.
    pub state: &'static str,
    pub source: Option<&'static str>,
    pub observed_seq: Option<u16>,
    /// `arr`, `dep` or `arr+dep`.
    pub observed_kind: Option<&'static str>,
    pub updated_at: Option<i64>,
    pub age_s: Option<i64>,
    pub inaccurate: bool,
    pub congestion: bool,
}

/// Where a vehicle is at `t`.
#[derive(Clone, Debug)]
pub struct Position {
    /// `before-start`, `at`, `between` or `ended`.
    pub state: &'static str,
    pub seq: u16,
    pub from: [f64; 2],
    pub to: [f64; 2],
    pub frac: f32,
    /// `observed-stop`, `forecast` or `timetable`.
    pub basis: &'static str,
    pub t: i64,
    /// `between`: the stop it is heading for (`seq` + 1, or later when stops are skipped).
    pub next_seq: Option<u16>,
    /// The times the position is timed by: `between` → leaving `seq` and reaching
    /// `nextSeq` (so a page can move the vehicle on from `frac` at `t`); `at` → its
    /// arrival and departure at `seq`.
    pub dep: Option<i64>,
    pub arr: Option<i64>,
    /// `between`: the way from `from` to `to` on the rails and roads (Google encoded polyline, precision 5),
    /// from where the vehicle stands at `seq` to where it stands at `nextSeq`. Absent where only the straight line
    /// is known.
    pub hop_path: Option<String>,
    /// Some of `hopPath` is a straight line (a stop off the map).
    pub hop_straight: bool,
    /// When `hopPath` is only part of the hop's way: the shares of the whole way's length (0..1) it starts and ends
    /// at. The vehicle is at `frac` of the whole way: on the part at (`frac` − start) / (end − start).
    pub hop_span: Option<[f32; 2]>,
    /// Where the vehicle is at `t` on its track or road: `between`, as far along `hopPath` as `motion` takes it in
    /// `frac` of the hop's time; otherwise
    /// where it stands at `seq` (beside its boarding point). Absent where not known.
    pub point: Option<[f64; 2]>,
    /// `between`: the direction it drives in at `point`, degrees from north.
    pub heading: Option<f32>,
    /// How it moves on the hop: [accel, brake, cruise] (m/s², m/s², m/s): from `dep`, speeding up at `accel` to
    /// `cruise`, running at it, braking at `brake` into the stop at `arr`. Absent: at an even pace.
    pub motion: Option<[f32; 3]>,
    /// The hop's length on its way, metres (with `motion`).
    pub hop_len: Option<f32>,
}

pub struct MatchRef {
    pub trip_id: String,
    pub service_date: String,
    pub from_seq: u16,
    /// Where the ride ends on this trip; absent when it ends on a trip this one
    /// continues as (`then`).
    pub to_seq: Option<u16>,
    /// Trips this one continues as, in order, when the ride stays seated into
    /// them (e.g. a train that changes its number on the way). The last one has `toSeq`.
    pub then: Vec<MatchNext>,
}

#[derive(Clone)]
pub struct MatchNext {
    pub trip_id: String,
    pub service_date: String,
    pub to_seq: Option<u16>,
}

pub struct MatchResponse {
    pub matched: Option<MatchRef>,
    pub candidates: usize,
    /// `unique`, `ambiguous` or `none`.
    pub reason: &'static str,
}

pub struct DueResponse {
    pub t: i64,
    /// Nothing is missing: not cut at `limit`, a window of at most two hours, and every live feed answered within the last 5 minutes.
    pub complete: bool,
    /// More trips were due than `limit`.
    pub truncated: bool,
    pub due: Vec<Due>,
}

pub struct Due {
    pub trip_id: String,
    pub service_date: String,
    pub seq: u16,
    pub line: LineBadge,
    pub headsign: String,
    pub number: Option<String>,
    pub vias: Vec<String>,
    pub quay_id: String,
    pub quay_label: String,
    pub planned_label: Option<String>,
    pub arr: Option<i64>,
    pub dep: Option<i64>,
    pub delay_s: Option<i32>,
    pub cancelled: bool,
    pub approach_bearing: Option<f32>,
    pub depart_bearing: Option<f32>,
    /// `approaching`, `at-stop` or `departed`.
    pub state: &'static str,
    pub eta_s: i64,
    pub live_info: LiveInfo,
    pub extra: bool,
    /// `arr`/`dep` come from the learned hop and dwell profiles after a measured stop, not the forecast.
    pub profiled: bool,
    /// Where `profiled`: the forecast's own times, before the profiles (to compare the two later).
    pub forecast_arr: Option<i64>,
    pub forecast_dep: Option<i64>,
    /// As timetabled.
    pub aimed_arr: Option<i64>,
    pub aimed_dep: Option<i64>,
    /// Riders may board here (false: it only sets down, or is skipped today).
    pub pickup: bool,
    /// With `to=`: whether it calls at that station after this stop and lets riders off there.
    pub serves_to: Option<bool>,
    /// The boarding points of the stop before and after this one (where it comes from and goes to); null at an end.
    pub prev_stop: Option<[f64; 2]>,
    pub next_stop: Option<[f64; 2]>,
}

// ------------------------------------------------------------------ Identify

pub struct IdentifyResponse {
    pub t: i64,
    /// `match`, `ambiguous` or `none`.
    pub result: &'static str,
    /// The winner's score, only for `match` (a ranking, not a probability).
    pub confidence: Option<f32>,
    /// Best first, at most five; for `match` the first is the match.
    pub candidates: Vec<IdentifyCandidate>,
}

pub struct IdentifyCandidate {
    pub trip_id: String,
    pub service_date: String,
    pub score: f32,
    pub line: LineBadge,
    pub headsign: String,
    /// The call the vehicle is at or heading for.
    pub seq: u16,
    /// The boarding point when the vehicle was found at a stop.
    pub quay_id: Option<String>,
    /// That call and the ones after it (skipped stops left out).
    pub downstream: Vec<DownstreamStop>,
    pub evidence: IdentifyEvidence,
    pub live_info: LiveInfo,
    pub extra: bool,
}

pub struct DownstreamStop {
    pub seq: u16,
    pub station: String,
    pub quay_id: String,
    /// Live arrival, unix seconds (scheduled where there is no live data).
    pub arr: Option<i64>,
}

pub struct IdentifyEvidence {
    /// `exact`, `confusable`, `unseen` (`contradicted` candidates are left out).
    pub line: &'static str,
    /// How well the destination text read fits the headsign or a via, 0…1; absent when none was read.
    pub text: Option<f32>,
    pub distance_m: u32,
    pub time_off_s: i64,
    pub bearing_diff: Option<f32>,
}
