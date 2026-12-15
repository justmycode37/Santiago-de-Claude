//! kante-raptor — query-time transit engine on a [`kante_core::Timetable`]:
//! journey search (range RAPTOR), departure boards, vehicles under way.
//! The public API is fixed in `docs/ARCHITECTURE.md`.
//!
//! Precomputed routing tables (`raptorindex.bin`: per-pattern and per-stop day
//! variants, spatial vehicle grid, lower-bound station graph, ALT landmarks,
//! and station footpath graphs) are built once by `kante build` and read in
//! place from disk with zero per-date heap memory and no cold-date stall.
//!
//! # Semantics worth knowing
//!
//! - **Rounds**: at most `min(max_transfers + 1, MAX_RIDES)` rides. An in-seat
//!   continuation does not count as a ride.
//! - **Range queries** (`window > 0`) run one RAPTOR iteration per distinct
//!   origin departure, latest first, keeping labels between iterations
//!   (rRAPTOR). The result is the Pareto set over (departure ↑, arrival ↓,
//!   rides ↓) of the journeys leaving inside the window. A journey that is
//!   beaten by simply walking to one of the access stops and boarding there is
//!   never returned, even when that better journey leaves after the window.
//! - **`window == 0`**: one earliest-arrival search from `from`; every returned
//!   journey reports the departure of its own first ride minus the access time.
//! - **Access stops** are taken as given: no footpath is walked before the
//!   first ride (the caller's access list is the complete set of first stops).
//!   A ride that passes an access stop at a time the traveller could have
//!   walked there and boarded the same vehicle ends there for the search:
//!   "ride one stop back to catch the bus that leaves from where you are" is
//!   never returned.
//! - **Rides inside a region** that keeps them for its own feeds' trips
//!   (`kante_core::region::Region::inland`): no ride from a call with an
//!   inland number to a call with the same number (`kante_core::inland_ride`).
//!   The rule is said of a seated ride, across every trip stayed seated
//!   through: one that boards and gets off inside a region is offered only if
//!   every trip it rides is of the region's own feeds. The ride of an on-board
//!   start is not judged (nobody knows where
//!   it began); the rides after it are. In every search: one departure, a
//!   range, a latest arrival. The lower bounds leave the rule out: it only
//!   takes rides away, so they stay bounds. Past an access stop a ride goes on
//!   when whoever boards there could not get off where its traveller may.
//!   `plan.rs` has how the scan of a pattern keeps this ("Rides inside a
//!   region").
//! - **Changes** use at most one footpath between two rides (no chaining).
//!   Walking seconds are `ceil(walk_secs(var_m, fix_s, speed))`.
//! - **Guaranteed connections** (`transfers.txt` type 1, `Timetable::guarantees`):
//!   no margin and no change time; between two named trips no walk either,
//!   else the footpath's walk. B must leave at or after A arrives (live).
//!   Such a change is `Leg::Transfer { guaranteed: true, .. }`. See `plan.rs`.
//! - **Live data**: times are scheduled + delay. Inside a pattern a trip is
//!   boarded by earliest live departure; trips are assumed to run at most
//!   [`EARLY_SLACK`] seconds early. When delays make trips of one pattern
//!   overtake each other *after* the boarding stop, the earlier-leaving trip
//!   is still the one taken (the result is feasible, in rare cases not the
//!   fastest). A trip that skips stops further on does not hide the following
//!   trips of its pattern. `TripLive::quay` (changed boarding point) is not
//!   used for routing.
//! - **On-board start**: `window` and `access` are ignored. The first leg is
//!   `Ride { onboard: true, from_pos: next_pos, dep: q.from, .. }` and
//!   `Journey::dep == q.from`. Arrival times of the on-board trip are clamped
//!   to `q.from` from below. A cancellation flag on the trip the traveller is
//!   sitting in is ignored (skipped positions are honoured).
//! - **Target pruning**: labels that cannot beat the best arrival found so far
//!   even on the fastest path to the destination are dropped (see
//!   `lower_bounds.rs`). That changes nothing, except where live times step
//!   back: an in-seat continuation is followed when its *scheduled* departure
//!   is not before the scheduled arrival, so with live data it can leave
//!   before the trip feeding it arrives (a late trip continuing as one the
//!   feed has no delay, or a smaller one, for). A journey that relies on
//!   such a step may be pruned.

mod days;
mod departures;
mod footpaths;
mod index;
mod live_cache;
mod lower_bounds;
mod plan;
#[cfg(feature = "stats")]
pub use plan::stats;
mod vehicles;

#[cfg(test)]
mod tests;
#[cfg(test)]
pub(crate) mod testutil;

use kante_core::geo::BBox;
use kante_core::time::{Date, Secs};
use kante_core::{Footpaths, LiveView, Mode, PatternIdx, StopIdx, Timetable, TimetableIndex, TripIdx};
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, OnceLock};

/// Zero-copy spatial bounds of pattern shapes (implemented by `kante-shapes::Shapes` over its mapped arrays).
pub trait ShapeBounds: Send + Sync {
    /// Bounding box of pattern `p`'s shape, if any.
    fn pattern_box(&self, p: PatternIdx) -> Option<BBox>;
    /// Whether the shape of the hop from stop `pos` to `pos + 1` of pattern `p` touches `bbox`.
    fn hop_hits(&self, p: PatternIdx, pos: usize, bbox: &BBox) -> bool;
}

pub use footpaths::crowfly_footpaths;
pub use index::{RaptorIndex, RAPTORINDEX_SCHEMA};

/// Upper limit on rides per journey (`max_transfers` is clamped to `MAX_RIDES - 1`). Remote places need many: two
/// town buses to the station, three trains and three valley buses are eight rides, and with seven the planner
/// answered with a journey a day later. A round is only run while the one before it still improved a stop that can
/// beat the best arrival, so the rounds a query does not need cost it nothing.
pub const MAX_RIDES: usize = 15;
/// With live data a trip is assumed to leave at most this many seconds before schedule.
pub const EARLY_SLACK: Secs = 300;
/// Bitmask with every [`Mode`] allowed.
pub const ALL_MODES: u16 = (1 << Mode::ALL.len()) - 1;

pub struct Router {
    tt: Arc<Timetable>,
    /// Prebuilt routing tables (mapped in place when loaded from `raptorindex.bin`).
    ix: RaptorIndex,
    /// Tiny cache of DST-aware service-day offsets.
    offsets: days::OffsetCache,
    /// Prebuilt or lazily built read-in-place id lookup tables.
    ids: OnceLock<Arc<TimetableIndex>>,
    /// The boxes around the ways vehicles take, read in place from `shapes.bin` (`set_shape_bounds`): a vehicle on
    /// a bend is found in a window its straight stop-to-stop line misses.
    shape_bounds: OnceLock<Arc<dyn ShapeBounds>>,
    /// Unique router id for caches derived from `self.ix` (`LiveFold`, `CachedWalks`).
    lb_id: u64,
    target_bounds: AtomicBool,
    /// Per feed of the timetable, the number of its region if that keeps its inland rides
    /// (`Timetable::feed_inland_code`).
    feed_inland: Box<[u8]>,
    /// Where the timetable's guaranteed connections start (`plan.rs`, "Guaranteed connections").
    guar: plan::GuarIndex,
}

impl Router {
    /// Build the precomputed routing tables (`raptorindex.bin`) for `tt` without footpath sets.
    pub fn index(tt: &Timetable) -> RaptorIndex {
        RaptorIndex::build(tt)
    }

    /// Build the precomputed routing tables (`raptorindex.bin`) for `tt` together with
    /// precomputed station-level footpath graphs and ALT landmarks for `fps`.
    pub fn index_with_footpaths(tt: &Timetable, fps: &[&Footpaths]) -> RaptorIndex {
        RaptorIndex::build_with_footpaths(tt, fps)
    }

    pub fn new(tt: Arc<Timetable>) -> Self {
        let ix = RaptorIndex::build(&tt);
        Self::from_parts(tt, ix)
    }

    /// Create a router backed by a prebuilt [`RaptorIndex`] (mapped in place
    /// from `raptorindex.bin`). Returns `None` if `ix` does not match `tt`.
    pub fn with_index(tt: Arc<Timetable>, ix: RaptorIndex) -> Option<Self> {
        ix.matches(&tt).then(|| Self::from_parts(tt, ix))
    }

    fn from_parts(tt: Arc<Timetable>, ix: RaptorIndex) -> Self {
        let feed_inland = (0..tt.feeds.len()).map(|f| tt.feed_inland_code(f as kante_core::FeedIdx)).collect();
        let guar = plan::GuarIndex::build(&tt);
        Router {
            tt,
            ix,
            offsets: days::OffsetCache::default(),
            ids: OnceLock::new(),
            shape_bounds: OnceLock::new(),
            lb_id: lower_bounds::next_graph_id(),
            target_bounds: AtomicBool::new(true),
            feed_inland,
            guar,
        }
    }

    /// `Timetable::trip_foreign_to`, from the router's table.
    #[inline]
    pub(crate) fn trip_foreign_to(&self, t: TripIdx, code: u8) -> bool {
        code != 0 && self.feed_inland.get(self.tt.trip_feed(t) as usize).copied().unwrap_or(0) != code
    }

    pub fn index_ref(&self) -> &RaptorIndex {
        &self.ix
    }

    #[inline]
    pub(crate) fn day_set(&self, date: Date) -> days::DaySet<'_> {
        days::DaySet::new(&self.ix, &self.offsets, date)
    }

    /// Creates a router sharing a prebuilt mapped [`TimetableIndex`] (0 MB heap for id lookups).
    pub fn with_id_index(tt: Arc<Timetable>, idx: Arc<TimetableIndex>) -> Self {
        let r = Self::new(tt);
        let _ = r.ids.set(idx);
        r
    }

    /// Attach a prebuilt mapped [`TimetableIndex`] (0 MB heap for id lookups) before first use.
    pub fn set_id_index(&self, idx: Arc<TimetableIndex>) -> bool {
        self.ids.set(idx).is_ok()
    }

    /// Switch target pruning with per-stop lower bounds on or off (on by
    /// default). Results are the same either way (but see "Target pruning"
    /// above); this exists for testing and measuring.
    pub fn set_target_bounds(&self, on: bool) {
        self.target_bounds.store(on, std::sync::atomic::Ordering::Relaxed);
    }

    /// Bind or build now what target pruning derives from a footpath set. When `fp`
    /// was prebuilt into `raptorindex.bin`, this binds in place with 0 MB heap.
    pub fn prepare_footpaths(&self, fp: &Footpaths) {
        lower_bounds::prepare(self, fp);
    }

    /// Bytes held on the heap by the lower-bound graph, ALT landmarks, and prebuilt footpath sets (0 when mapped).
    pub fn target_bounds_bytes(&self) -> usize {
        self.ix.lb_heap_bytes()
    }

    pub fn timetable(&self) -> &Arc<Timetable> {
        &self.tt
    }

    /// Pareto-optimal journeys (arrival time vs. number of rides) for every
    /// departure in `[q.from, q.from + q.window]`, sorted by departure.
    pub fn plan(&self, q: &Query) -> Vec<Journey> {
        plan::plan(self, q)
    }

    /// Next departures from any of `stops`, sorted by live departure time.
    /// Cancelled trips (and calls skipped today) are included with `cancelled`.
    pub fn departures(&self, stops: &[StopIdx], date: Date, from: Secs, limit: usize, live: Option<&dyn LiveView>) -> Vec<DepartureEvent> {
        departures::departures(self, stops, date, from, limit, live)
    }

    /// Trips under way inside `bbox` at `now` (service-day seconds of `date`).
    pub fn vehicles(&self, bbox: &BBox, date: Date, now: Secs, live: Option<&dyn LiveView>) -> Vec<VehicleSeg> {
        vehicles::vehicles(self, bbox, date, now, live)
    }

    pub fn find_trip(&self, gtfs_trip_id: &str) -> Option<TripIdx> {
        self.id_maps().find_trip(&self.tt, gtfs_trip_id)
    }

    /// Trips carrying this Swiss journey id (several GTFS variants can share one).
    pub fn find_sjyid(&self, sjyid: &str) -> &[TripIdx] {
        self.id_maps().find_sjyid(&self.tt, sjyid)
    }

    /// Build the lazily initialised parts now (id maps, date offsets around
    /// `date`), e.g. at server start, so the first request does not pay for
    /// them. Day tables and vehicle spatial tables are prebuilt in [`RaptorIndex`].
    pub fn warm_up(&self, date: Date) {
        self.id_maps();
        let _ = self.offsets.get(date);
    }

    fn id_maps(&self) -> &TimetableIndex {
        self.ids.get_or_init(|| Arc::new(TimetableIndex::build(&self.tt)))
    }

    /// Attach the shape bounds (the mapped `shapes.bin`): nothing is copied or scanned. False if already attached.
    pub fn set_shape_bounds(&self, bounds: Arc<dyn ShapeBounds>) -> bool {
        self.shape_bounds.set(bounds).is_ok()
    }

    fn shape_bounds(&self) -> Option<&dyn ShapeBounds> {
        self.shape_bounds.get().map(Arc::as_ref)
    }

    #[inline]
    fn trip_has_cont(&self, t: TripIdx) -> bool {
        self.ix.trip_has_cont(t)
    }
}

#[derive(Clone, Copy)]
pub struct Query<'a> {
    /// Service date that all `Secs` in the query and the answer are relative to.
    pub date: Date,
    /// Earliest time to leave the origin.
    pub from: Secs,
    /// Length of the departure window; 0 = one earliest-arrival search.
    pub window: Secs,
    /// Latest acceptable arrival at the destination; later journeys are
    /// neither returned nor explored.
    pub max_arr: Option<Secs>,
    /// (stop, seconds needed to reach it from the origin). Ignored when `onboard` is set.
    pub access: &'a [(StopIdx, Secs)],
    /// For access stops the traveller would rather not walk to (farther than they like to walk): the seconds a
    /// journey that starts at `access[i]` counts as leaving earlier than it does (empty: none). Such a journey is
    /// compared, and returned, with that departure (`Journey::dep`, `Leg::Access::dep`): it is in the answer only
    /// where no journey from another stop leaves after it and arrives as early. What can be caught at the stop is
    /// decided by the walk alone. The other end's counterpart needs no field: seconds added to a stop of `egress`.
    pub access_late: &'a [Secs],
    /// (stop, seconds from it to the destination).
    pub egress: &'a [(StopIdx, Secs)],
    pub onboard: Option<Onboard>,
    pub footpaths: &'a Footpaths,
    pub walk_speed: f32,
    /// Added to every change of vehicle on top of the walking time.
    pub transfer_margin: Secs,
    /// Footpaths longer than this (at `walk_speed`) are not used.
    pub max_walk: Secs,
    pub max_transfers: u8,
    /// Allowed modes as a bitmask of `Mode::bit()`.
    pub modes: u16,
    pub live: Option<&'a dyn LiveView>,
}

impl<'a> Query<'a> {
    /// A query with common defaults: no window, 1.3 m/s, 120 s margin, walks up
    /// to 15 min, 5 transfers, all modes, no live data.
    pub fn new(date: Date, from: Secs, access: &'a [(StopIdx, Secs)], egress: &'a [(StopIdx, Secs)], footpaths: &'a Footpaths) -> Self {
        Query {
            date,
            from,
            window: 0,
            max_arr: None,
            access,
            access_late: &[],
            egress,
            onboard: None,
            footpaths,
            walk_speed: kante_core::DEFAULT_SPEED_MPS,
            transfer_margin: 120,
            max_walk: 900,
            max_transfers: 5,
            modes: ALL_MODES,
            live: None,
        }
    }
}

/// The traveller sits in `trip` (service date `date`) and its next stop is position `next_pos`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Onboard {
    pub trip: TripIdx,
    pub date: Date,
    pub next_pos: u16,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Journey {
    /// Leave the origin / reach the destination, relative to `Query::date`.
    pub dep: Secs,
    pub arr: Secs,
    pub transfers: u8,
    pub legs: Vec<Leg>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Leg {
    /// Origin → first stop. Absent in on-board plans.
    Access { to: StopIdx, dep: Secs, arr: Secs },
    /// `date` is the trip's own service date; `dep`/`arr` are live-adjusted and
    /// relative to `Query::date`. `stay_seated`: reached by an in-seat
    /// continuation from the previous Ride. `onboard`: the trip the traveller is on.
    Ride { trip: TripIdx, date: Date, from_pos: u16, to_pos: u16, dep: Secs, arr: Secs, stay_seated: bool, onboard: bool },
    /// Walk between two stops (`from == to` for a same-point change; then var_m = 0, and fix_s is the stop's
    /// change time beyond the margin). `arr - dep` is the pure walking time; the margin is not included.
    /// `guaranteed`: a guaranteed connection (`transfers.txt` type 1): no margin follows, and between two named
    /// trips the walk is 0 (var_m = fix_s = 0, even between two stops).
    Transfer { from: StopIdx, to: StopIdx, dep: Secs, arr: Secs, var_m: u16, fix_s: u16, guaranteed: bool },
    /// Last stop → destination.
    Egress { from: StopIdx, dep: Secs, arr: Secs },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DepartureEvent {
    pub trip: TripIdx,
    pub date: Date,
    pub pos: u16,
    pub stop: StopIdx,
    /// scheduled and live departure, relative to the `date` argument of `departures`
    pub dep: Secs,
    pub live_dep: Secs,
    pub cancelled: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VehicleSeg {
    pub trip: TripIdx,
    pub date: Date,
    /// travelling from position `pos` to `pos + 1`, or dwelling at `pos` when `dwell`
    pub pos: u16,
    pub dwell: bool,
    /// live-adjusted departure at `pos` and arrival at `pos + 1`, relative to the `date` argument
    pub dep: Secs,
    pub arr: Secs,
}
