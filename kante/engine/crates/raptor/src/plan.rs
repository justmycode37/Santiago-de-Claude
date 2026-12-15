//! Journey search: range RAPTOR with per-round labels.
//!
//! # Labels
//!
//! Per stop and round `k` (= number of rides used) there are two times:
//! `ride` — earliest arrival at the stop *in a vehicle* after exactly `k`
//! rides, and `ready` — earliest time a traveller can board the next vehicle
//! there (`ride` + change time, or the access time in round 0). Egress is taken
//! from `ride`, boarding from `ready`.
//!
//! Labels of one stop for all rounds lie together (two cache lines). A candidate is
//! accepted only if it beats the stop's label in the same *and every lower*
//! round; that makes labels of earlier range iterations (later departures)
//! prune later iterations correctly without copying labels between rounds.
//! The minimum over those rounds is cached per stop for the running phase
//! (`Star`), so the common case — the candidate loses — reads 8 bytes.
//!
//! # Iterations
//!
//! Round 1 is seeded explicitly: every departure from an access stop inside
//! the window is a *seed*. Seeds are processed latest first, one iteration per
//! distinct origin departure time; an iteration rides its seed trips (round 1)
//! and then runs ordinary rounds from the stops that improved. From round 2 on
//! a pattern is boarded only at stops whose `ready` label improved in the
//! previous round, and only on trips leaving before the label's previous value
//! (`bound`): later trips were already ridden from there by an earlier
//! iteration or a lower round. When that interval is short, the patterns to
//! scan are read off the stop's departure list instead of scanning every
//! pattern through the stop.
//!
//! Journeys are read off the parent pointers at the end of every iteration.
//! A parent chain stays valid when labels improve later: every label only
//! ever gets earlier, so whatever boarded from it still can.
//!
//! # Trip lookup
//!
//! "First trip of a pattern leaving position `i` at or after `t`" is a binary
//! search in the day's column of scheduled departures (`DayData`), per
//! service date (`date - 1`, `date`, `date + 1`, shifted by the real length
//! of the night between them: 23, 24 or 25 h, see `DaySet::shift`). With live
//! data the search starts earlier by the largest delay of the pattern's trips
//! on that date and compares live times; a pattern without live trips on a
//! date is searched as without live data. The same per-date bounds, per stop,
//! size the window of the stop departure lists.
//!
//! # Rides inside a region
//!
//! A region may keep the rides wholly inside it for its own feeds' trips (`kante_core::region::Region::inland`).
//! The timetable says where that bites: a pattern with the mark `PATTERN_INLAND` has calls with an inland number
//! (`inland_of`). The rule is said of a seated ride, from boarding a vehicle to getting off it across every trip
//! stayed seated through (`kante_core::inland_ride`): one that boards at a call with a number and gets off at one
//! with the same is not offered if a trip it rides is not of that region's own feeds. `Cur::code` is the number
//! the ride boarded with, `Cur::foreign` whether it has ridden such a trip; staying seated carries both (`follow`).
//! A pattern without the mark is scanned as ever (`scan_pattern`, `ride`): one test of a field already read.
//!
//! In a marked pattern the earliest vehicle no longer stands for all later ones. Who got on outside may get off
//! anywhere; who got on inside may not get off inside. So the scan (`scan_inland`) holds a vehicle for each
//! number travellers have got on with, the earliest first: at a call, whoever may get off there does, from the
//! earliest vehicle that lets them. A vehicle boarded later replaces only those that leave no earlier *and* let
//! off nowhere it does not: one with the same number, or any if it has none. The traveller from abroad stays in
//! theirs past the stop where an earlier vehicle is caught by someone who gets on inside. A label at a stop
//! carries no number: once off the vehicle, how one came there does not matter. So the labels, the bounds between
//! iterations and the lower bounds are as they were (the rule only takes rides away: every bound stays one).
//!
//! # Guaranteed connections
//!
//! A feed's `transfers.txt` type 1 rows (`Timetable::guarantees`, `kante_core::timetable::Guarantee`): the vehicle
//! B waits for the vehicle A, so the change needs no margin and no change time. Between two named trips it needs no
//! walk either; otherwise the walk between the two stops stays (the footpath, 0 at one stop), and without a
//! footpath there is no change. What decides is the live time alone: B leaves at or after A arrives (and the walk);
//! nobody assumes B waits longer than that. Each row holds for the pairs it names; where rows overlap, the most
//! specific one is the feed's (a trip over a line over a stop), and every type 1 row says the same: the change is
//! guaranteed.
//!
//! - **A row from a stop to a stop** is a change time: `transfers` sets the `ready` label from the `ride` label with
//!   the walk alone. Any vehicle at the stop is A, so the earliest arrival stands for every later one, as always.
//! - **A row that names A's trip or line** holds for A's arrival only, which another vehicle's earlier arrival at
//!   the stop does not stand for. So it is evaluated wherever a ride of A passes the stop (`guar_at`), whether or
//!   not that arrival improves the stop's label, and also for the trips of the pattern a scan lets an earlier one
//!   stand for (`scan_guar_trips`). A row from a stop to a trip or line is evaluated where the stop's `ride` label
//!   improves. The rows triggered in round `k` are kept (`Scratch::pend`) and boarded at the start of round `k + 1`
//!   (`ride_guarantees`): trip B on the service date whose scheduled departure is nearest A's arrival; for a line
//!   or any vehicle, the earliest trip of each pattern that serves the stop then. B is ridden from there whatever
//!   the stop's labels are, and its board record points at A's ride (`Board::via`, `Link`), not at the stop's
//!   label, which an earlier vehicle may take over later. It is a change, and a new seated ride.
//! - Across the iterations of a range query a vehicle boarded this way (trip, date, position) is ridden again only
//!   in a lower round: the labels it set stay.
//! - The lower bounds have a 0-weight edge for every row between two named trips, as for an in-seat continuation;
//!   the other rows walk, which the footpath edges cover.

use crate::days::{DaySet, PatDays, ENT_BITS, ENT_MASK, MAX_DAY, STOP_VAR_EMPTY};
use crate::index::{Boardable, MAX_PACKED_TIME};
use crate::{Journey, Leg, Onboard, Query, Router, EARLY_SLACK, MAX_RIDES};
use kante_core::time::{Date, Secs, DAY};
use kante_core::timetable::{Guarantee, GuaranteeScope, Pattern, Trip, TripTimes};
use kante_core::{inland_of, inland_refuses, walk_secs, DelayBounds, Footpaths, LiveView, PatternIdx, StopIdx, Timetable, TripIdx, TripLive, FLAG_NO_DROPOFF, FLAG_NO_PICKUP, NONE, PATTERN_INLAND};
use rustc_hash::FxHashMap;

/// Developer counters and phase timers (feature `stats`), per thread.
#[cfg(feature = "stats")]
pub mod stats {
    use std::cell::Cell;
    pub const NAMES: [&str; 22] = [
        "iterations", "seeds", "queue_pairs", "pattern_scans", "scan_steps", "lookups", "boardings", "ride_steps", "arrivals", "fp_relax", "ready_set", "marked",
        "us_seeds", "us_seed_rides", "us_queue", "us_scan", "us_transfers", "us_collect", "us_reset", "lb_pruned", "lb_settled", "us_bounds",
    ];
    thread_local! {
        pub static C: [Cell<u64>; 22] = const { [const { Cell::new(0) }; 22] };
    }
    #[inline]
    pub fn add(i: usize, n: u64) {
        C.with(|c| c[i].set(c[i].get() + n));
    }
    /// Counters since the last call; timers in microseconds.
    pub fn take() -> Vec<(&'static str, u64)> {
        C.with(|c| NAMES.iter().zip(c).map(|(n, c)| (*n, if n.starts_with("us_") { c.replace(0) / 1000 } else { c.replace(0) })).collect())
    }
}
macro_rules! count {
    ($i:expr) => {
        count!($i, 1)
    };
    ($i:expr, $n:expr) => {
        #[cfg(feature = "stats")]
        stats::add($i, $n as u64);
    };
}
/// Run a block, adding its wall time to timer `$i` when `stats` is on.
macro_rules! timed {
    ($i:expr, $e:expr) => {{
        #[cfg(feature = "stats")]
        let t0 = std::time::Instant::now();
        let r = $e;
        #[cfg(feature = "stats")]
        stats::add($i, t0.elapsed().as_nanos() as u64);
        r
    }};
}

const INF: Secs = Secs::MAX;
/// Label slots per stop: rounds `0 ..= MAX_RIDES`.
const R: usize = MAX_RIDES + 1;
/// A continuation must leave its first stop within this time after the
/// previous trip reached it (scheduled times).
const MAX_CONT_GAP: Secs = 3 * 3600;

/// Bit-exact inline `walk_secs(var_m, fix_s, speed).ceil() as Secs` for non-negative
/// `u16` footpath costs and `speed > 0.05` (result `< 2^21 << 2^23`, so every integer is
/// exact in `f32`), avoiding a `libm` `ceilf` PLT call on every relaxed footpath.
#[inline(always)]
pub(crate) fn ceil_walk_secs(var_m: u16, fix_s: u16, speed: f32) -> Secs {
    let v = walk_secs(var_m as f32, fix_s as f32, speed);
    let vi = v as Secs;
    vi + ((vi as f32) < v) as Secs
}

const F_IMPROVED: u8 = 1;
const F_MARKED: u8 = 2;
const F_EGRESS: u8 = 4;
const F_ACCESS: u8 = 8;
const F_SLOT: u8 = 16;

/// 4 kB page of `u32` (stop → dense slot index) + query-anchored 128k flat window (512 kB, constant in `k`).
const STOP_PAGE_BITS: u32 = 10;
const STOP_PAGE: usize = 1 << STOP_PAGE_BITS;
const STOP_PAGE_MASK: usize = STOP_PAGE - 1;
const STOP_WIN: usize = 1 << 17; // 131,072 stops = 512 kB
const KEEP_STOP_PAGES: usize = 256;

/// 4 kB page of `u8` + query-anchored 128k flat window (128 kB, constant in `k`).
const FLAG_PAGE_BITS: u32 = 12;
const FLAG_PAGE: usize = 1 << FLAG_PAGE_BITS;
const FLAG_PAGE_MASK: usize = FLAG_PAGE - 1;
const FLAG_WIN: usize = STOP_WIN; // 131,072 stops = 128 kB
const KEEP_FLAG_PAGES: usize = 64;

/// 4 kB page of `u16` (pattern → queue start position) + query-anchored 128k flat window (256 kB, constant in `k`).
const PAT_PAGE_BITS: u32 = 11;
const PAT_PAGE: usize = 1 << PAT_PAGE_BITS;
const PAT_PAGE_MASK: usize = PAT_PAGE - 1;
const PAT_WIN: usize = 1 << 17; // 131,072 patterns = 256 kB
const KEEP_PAT_PAGES: usize = 256;

/// Upper bound on dense per-touched-stop slots retained between back-to-back queries
/// (~12 MB per active chunk, query-bounded and independent of network size `k`).
/// Avoiding `shrink_to_fit` below this cap prevents glibc `munmap`/page-fault thrash
/// between alternating short and long queries; idle `Scratch` instances are dropped
/// back to 0 bytes by [`kante_core::pool::Pool::trim`].
const MAX_KEEP_SLOTS: usize = 65_536;
const MAX_KEEP_BOARDS: usize = 131_072;

#[derive(Default)]
struct PagedU8 {
    /// Query-anchored flat window `[win_base .. win_base + win.len())` (`<= 128 kB`, constant in `k`).
    win_base: usize,
    win: Vec<u8>,
    /// Fallback 4 kB pages for stops outside the flat window (`0` points to the zero sentinel page).
    dir: Vec<u32>,
    mapped: Vec<u32>,
    pool: Vec<u8>,
}

impl PagedU8 {
    fn ensure(&mut self, n: usize, anchor: usize) {
        let want_win = n.min(FLAG_WIN);
        if self.win.len() != want_win {
            self.win = vec![0; want_win];
        }
        self.win_base = if n <= FLAG_WIN { 0 } else { anchor & !(FLAG_WIN - 1) };
        let pages = n.div_ceil(FLAG_PAGE).max(1);
        if self.pool.len() < FLAG_PAGE {
            self.pool.resize(FLAG_PAGE, 0);
        }
        if self.dir.len() != pages {
            self.mapped.clear();
            self.dir = vec![0; pages];
        }
    }
    #[inline(always)]
    fn get(&self, i: u32) -> u8 {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { *self.win.get_unchecked(rel) }
        } else {
            self.get_paged(i)
        }
    }
    #[cold]
    #[inline(never)]
    fn get_paged(&self, i: u32) -> u8 {
        let idx = i as usize;
        debug_assert!((idx >> FLAG_PAGE_BITS) < self.dir.len());
        unsafe {
            let base = *self.dir.get_unchecked(idx >> FLAG_PAGE_BITS) as usize;
            *self.pool.get_unchecked(base | (idx & FLAG_PAGE_MASK))
        }
    }
    #[inline(always)]
    fn or_assign(&mut self, i: u32, bits: u8) {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { *self.win.get_unchecked_mut(rel) |= bits };
        } else {
            self.or_assign_paged(i, bits);
        }
    }
    #[cold]
    #[inline(never)]
    fn or_assign_paged(&mut self, i: u32, bits: u8) {
        let idx = i as usize;
        let p = idx >> FLAG_PAGE_BITS;
        debug_assert!(p < self.dir.len());
        unsafe {
            let mut base = *self.dir.get_unchecked(p);
            if base == 0 {
                base = self.alloc_page(p);
            }
            *self.pool.get_unchecked_mut((base as usize) | (idx & FLAG_PAGE_MASK)) |= bits;
        }
    }
    #[inline(always)]
    fn and_assign(&mut self, i: u32, mask: u8) {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { *self.win.get_unchecked_mut(rel) &= mask };
        } else {
            self.and_assign_paged(i, mask);
        }
    }
    #[cold]
    #[inline(never)]
    fn and_assign_paged(&mut self, i: u32, mask: u8) {
        let idx = i as usize;
        debug_assert!((idx >> FLAG_PAGE_BITS) < self.dir.len());
        unsafe {
            let base = *self.dir.get_unchecked(idx >> FLAG_PAGE_BITS) as usize;
            debug_assert!(base != 0);
            *self.pool.get_unchecked_mut(base | (idx & FLAG_PAGE_MASK)) &= mask;
        }
    }
    #[inline(always)]
    fn clear_entry(&mut self, i: u32) {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { *self.win.get_unchecked_mut(rel) = 0 };
        } else {
            self.clear_entry_paged(i);
        }
    }
    #[cold]
    #[inline(never)]
    fn clear_entry_paged(&mut self, i: u32) {
        let idx = i as usize;
        debug_assert!((idx >> FLAG_PAGE_BITS) < self.dir.len());
        unsafe {
            let base = *self.dir.get_unchecked(idx >> FLAG_PAGE_BITS) as usize;
            debug_assert!(base != 0);
            *self.pool.get_unchecked_mut(base | (idx & FLAG_PAGE_MASK)) = 0;
        }
    }
    #[cold]
    #[inline(never)]
    fn alloc_page(&mut self, p: usize) -> u32 {
        let slot = self.mapped.len() + 1;
        let need = (slot + 1) << FLAG_PAGE_BITS;
        if self.pool.len() < need {
            self.pool.resize(need, 0);
        }
        let base = (slot << FLAG_PAGE_BITS) as u32;
        self.dir[p] = base;
        self.mapped.push(p as u32);
        base
    }
    fn trim(&mut self) {
        if self.mapped.len() > KEEP_FLAG_PAGES {
            for &p in &self.mapped {
                self.dir[p as usize] = 0;
            }
            self.mapped.clear();
            self.pool.truncate((KEEP_FLAG_PAGES + 1) << FLAG_PAGE_BITS);
            self.pool.shrink_to_fit();
        }
    }
    fn heap_bytes(&self) -> usize {
        self.win.capacity() + self.dir.capacity() * 4 + self.mapped.capacity() * 4 + self.pool.capacity()
    }
}

#[derive(Default)]
struct PagedU32 {
    /// Query-anchored flat window `[win_base .. win_base + win.len())` (`<= 512 kB`, constant in `k`).
    win_base: usize,
    win: Vec<u32>,
    /// Fallback 4 kB pages for stops outside the flat window (`0` points to the `NONE` sentinel page).
    dir: Vec<u32>,
    mapped: Vec<u32>,
    pool: Vec<u32>,
}

impl PagedU32 {
    fn ensure(&mut self, n: usize, anchor: usize) {
        let want_win = n.min(STOP_WIN);
        if self.win.len() != want_win {
            self.win = vec![NONE; want_win];
        }
        self.win_base = if n <= STOP_WIN { 0 } else { anchor & !(STOP_WIN - 1) };
        let pages = n.div_ceil(STOP_PAGE).max(1);
        if self.pool.len() < STOP_PAGE {
            self.pool.resize(STOP_PAGE, NONE);
        }
        if self.dir.len() != pages {
            self.mapped.clear();
            self.dir = vec![0; pages];
        }
    }
    #[inline(always)]
    fn get(&self, i: u32) -> u32 {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { *self.win.get_unchecked(rel) }
        } else {
            self.get_paged(i)
        }
    }
    #[cold]
    #[inline(never)]
    fn get_paged(&self, i: u32) -> u32 {
        let idx = i as usize;
        debug_assert!((idx >> STOP_PAGE_BITS) < self.dir.len());
        unsafe {
            let base = *self.dir.get_unchecked(idx >> STOP_PAGE_BITS) as usize;
            *self.pool.get_unchecked(base | (idx & STOP_PAGE_MASK))
        }
    }
    #[inline(always)]
    fn set(&mut self, i: u32, v: u32) {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { *self.win.get_unchecked_mut(rel) = v };
        } else {
            self.set_paged(i, v);
        }
    }
    #[cold]
    #[inline(never)]
    fn set_paged(&mut self, i: u32, v: u32) {
        let idx = i as usize;
        let p = idx >> STOP_PAGE_BITS;
        debug_assert!(p < self.dir.len());
        unsafe {
            let mut base = *self.dir.get_unchecked(p);
            if base == 0 {
                base = self.alloc_page(p);
            }
            *self.pool.get_unchecked_mut((base as usize) | (idx & STOP_PAGE_MASK)) = v;
        }
    }
    #[cold]
    #[inline(never)]
    fn alloc_page(&mut self, p: usize) -> u32 {
        let slot = self.mapped.len() + 1; // slot 0 is the read-only sentinel page
        let need = (slot + 1) << STOP_PAGE_BITS;
        if self.pool.len() < need {
            self.pool.resize(need, NONE);
        }
        let base = (slot << STOP_PAGE_BITS) as u32;
        self.dir[p] = base;
        self.mapped.push(p as u32);
        base
    }
    #[inline(always)]
    fn clear_entry(&mut self, i: u32) {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { *self.win.get_unchecked_mut(rel) = NONE };
        } else {
            self.clear_entry_paged(i);
        }
    }
    #[cold]
    #[inline(never)]
    fn clear_entry_paged(&mut self, i: u32) {
        let idx = i as usize;
        debug_assert!((idx >> STOP_PAGE_BITS) < self.dir.len());
        unsafe {
            let base = *self.dir.get_unchecked(idx >> STOP_PAGE_BITS) as usize;
            debug_assert!(base != 0);
            *self.pool.get_unchecked_mut(base | (idx & STOP_PAGE_MASK)) = NONE;
        }
    }
    fn trim(&mut self) {
        if self.mapped.len() > KEEP_STOP_PAGES {
            for &p in &self.mapped {
                self.dir[p as usize] = 0;
            }
            self.mapped.clear();
            self.pool.truncate((KEEP_STOP_PAGES + 1) << STOP_PAGE_BITS);
            self.pool.shrink_to_fit();
        }
    }
    fn heap_bytes(&self) -> usize {
        self.win.capacity() * 4 + self.dir.capacity() * 4 + self.mapped.capacity() * 4 + self.pool.capacity() * 4
    }
}

#[derive(Default)]
struct PagedU16 {
    /// Query-anchored flat window `[win_base .. win_base + win.len())` (`<= 256 kB`, constant in `k`).
    win_base: usize,
    win: Vec<u16>,
    /// Fallback 4 kB pages for patterns outside the flat window (`NONE` when unmapped).
    dir: Vec<u32>,
    mapped: Vec<u32>,
    pool: Vec<u16>,
}

impl PagedU16 {
    fn ensure(&mut self, n: usize, anchor: usize) {
        let want_win = n.min(PAT_WIN);
        if self.win.len() != want_win {
            self.win = vec![u16::MAX; want_win];
        }
        self.win_base = if n <= PAT_WIN { 0 } else { anchor & !(PAT_WIN - 1) };
        let pages = n.div_ceil(PAT_PAGE).max(1);
        if self.dir.len() != pages {
            self.mapped.clear();
            self.dir = vec![NONE; pages];
        }
    }
    #[inline(always)]
    fn get_mut(&mut self, i: u32) -> &mut u16 {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { self.win.get_unchecked_mut(rel) }
        } else {
            self.get_mut_paged(i)
        }
    }
    #[cold]
    #[inline(never)]
    fn get_mut_paged(&mut self, i: u32) -> &mut u16 {
        let idx = i as usize;
        let p = idx >> PAT_PAGE_BITS;
        debug_assert!(p < self.dir.len());
        unsafe {
            let mut base = *self.dir.get_unchecked(p);
            if base == NONE {
                base = self.alloc_page(p);
            }
            self.pool.get_unchecked_mut((base as usize) | (idx & PAT_PAGE_MASK))
        }
    }
    #[inline(always)]
    fn take_existing(&mut self, i: u32) -> u16 {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { std::mem::replace(self.win.get_unchecked_mut(rel), u16::MAX) }
        } else {
            self.take_existing_paged(i)
        }
    }
    #[cold]
    #[inline(never)]
    fn take_existing_paged(&mut self, i: u32) -> u16 {
        let idx = i as usize;
        debug_assert!((idx >> PAT_PAGE_BITS) < self.dir.len());
        unsafe {
            let base = *self.dir.get_unchecked(idx >> PAT_PAGE_BITS) as usize;
            debug_assert!(base != NONE as usize);
            std::mem::replace(self.pool.get_unchecked_mut(base | (idx & PAT_PAGE_MASK)), u16::MAX)
        }
    }
    #[cold]
    #[inline(never)]
    fn alloc_page(&mut self, p: usize) -> u32 {
        let slot = self.mapped.len();
        let need = (slot + 1) << PAT_PAGE_BITS;
        if self.pool.len() < need {
            self.pool.resize(need, u16::MAX);
        }
        let base = (slot << PAT_PAGE_BITS) as u32;
        self.dir[p] = base;
        self.mapped.push(p as u32);
        base
    }
    fn trim(&mut self) {
        if self.mapped.len() > KEEP_PAT_PAGES {
            for &p in &self.mapped {
                self.dir[p as usize] = NONE;
            }
            self.mapped.clear();
            self.pool.truncate(KEEP_PAT_PAGES << PAT_PAGE_BITS);
            self.pool.shrink_to_fit();
        }
    }
    fn heap_bytes(&self) -> usize {
        self.win.capacity() * 2 + self.dir.capacity() * 4 + self.mapped.capacity() * 4 + self.pool.capacity() * 2
    }
}

#[derive(Clone, Copy)]
struct SlotHot {
    star_ride: Star,
    star_ready: Star,
    bound: Secs,
    sflags: u8,
}

#[derive(Clone, Copy)]
struct SlotPar {
    board: [u32; R],
    from: [StopIdx; R],
    pos: [u16; R],
}

const NO_PAR: SlotPar = SlotPar { board: [NONE; R], from: [NONE; R], pos: [0; R] };

#[derive(Clone, Copy)]
#[repr(C)]
struct Label {
    ride: Secs,
    ready: Secs,
}

const NO_LABEL: Label = Label { ride: INF, ready: INF };

#[derive(Clone, Copy, Default)]
struct Star {
    v: Secs,
    /// Valid when equal to the engine's stamp of the running phase.
    stamp: u32,
}

/// How a vehicle was boarded; ride labels point here.
#[derive(Clone, Copy)]
struct Board {
    trip: TripIdx,
    /// Record of the trip this one continues in-seat, or `NONE`.
    prev: u32,
    pos: u16,
    /// Service date relative to the query date.
    day: i8,
    onboard: bool,
    /// For a vehicle boarded by a guaranteed connection: the `Link` to the ride it was made from, else `NONE`.
    via: u32,
}

/// A guaranteed connection a ride of round `k` makes (`Timetable::guarantees[g]`), to be boarded at the start of
/// round `k + 1`: A is board record `rec`, getting off at position `pos` at `arr`.
#[derive(Clone, Copy)]
struct Pend {
    g: u32,
    rec: u32,
    arr: Secs,
    pos: u16,
}

/// The ride a vehicle boarded by a guaranteed connection was reached with: A's board record `rec`, got off at
/// position `pos` (stop `from`), and the walk to B's stop.
#[derive(Clone, Copy)]
struct Link {
    rec: u32,
    from: StopIdx,
    walk: Secs,
    pos: u16,
    var_m: u16,
    fix_s: u16,
}

/// Where the guaranteed connections of a timetable start, for the search (built with the [`Router`]).
#[derive(Default)]
pub(crate) struct GuarIndex {
    /// Patterns with a stop where a row naming one of their trips or their line starts (bit per pattern).
    pat: Box<[u64]>,
    /// The trips of a pattern that a row names as A.
    trips: FxHashMap<PatternIdx, Box<[TripIdx]>>,
    /// Stops where a row naming any vehicle as A starts (bit per stop).
    stop: Box<[u64]>,
}

impl GuarIndex {
    pub(crate) fn build(tt: &Timetable) -> GuarIndex {
        if tt.guarantees.is_empty() {
            return GuarIndex::default();
        }
        let mut pat = vec![0u64; tt.patterns.len().div_ceil(64)];
        let mut stop = vec![0u64; tt.stops.len().div_ceil(64)];
        let mut lines = rustc_hash::FxHashSet::default();
        let mut trips: FxHashMap<PatternIdx, Vec<TripIdx>> = FxHashMap::default();
        for g in tt.guarantees.iter() {
            match g.from_scope {
                GuaranteeScope::Stop => stop[g.from_stop as usize >> 6] |= 1 << (g.from_stop & 63),
                GuaranteeScope::Line => {
                    lines.insert(g.from);
                }
                GuaranteeScope::Trip => {
                    let p = tt.trips[g.from as usize].pattern;
                    pat[p as usize >> 6] |= 1 << (p & 63);
                    trips.entry(p).or_default().push(g.from);
                }
            }
        }
        for (p, pt) in tt.patterns.iter().enumerate() {
            if lines.contains(&pt.line) {
                pat[p >> 6] |= 1 << (p & 63);
            }
        }
        let trips = trips
            .into_iter()
            .map(|(p, mut v)| {
                v.sort_unstable();
                v.dedup();
                (p, v.into_boxed_slice())
            })
            .collect();
        GuarIndex { pat: pat.into(), trips, stop: stop.into() }
    }

    #[inline]
    fn has_pat(&self, p: PatternIdx) -> bool {
        self.pat.get(p as usize >> 6).is_some_and(|w| w >> (p & 63) & 1 != 0)
    }

    #[inline]
    fn has_stop(&self, s: StopIdx) -> bool {
        self.stop.get(s as usize >> 6).is_some_and(|w| w >> (s & 63) & 1 != 0)
    }
}

#[derive(Clone, Copy)]
struct Seed {
    /// Departure from the origin that just catches this trip.
    tau: Secs,
    trip: TripIdx,
    pos: u16,
    day: i8,
}

/// Per-search working memory, reused across queries and sized by the stops
/// and patterns touched rather than by the whole network.
#[derive(Default)]
struct Scratch {
    n_stops: usize,
    n_patterns: usize,
    /// Paged `StopIdx -> dense slot index` (`NONE` when untouched in this query).
    stop_slot: PagedU32,
    /// L1/L2-resident paged per-stop flags (`F_MARKED | F_ACCESS | F_SLOT`; 68 kB for CH).
    sflags: PagedU8,
    /// Dense per-touched-stop arrays, indexed by slot (`0 .. touched.len()`).
    hot: Vec<SlotHot>,
    lab: Vec<[Label; R]>,
    par: Vec<SlotPar>,
    /// Phase counter for the `Star` caches (never 0 once running).
    stamp: u32,
    /// Egress walking seconds for the egress stops, which occupy slots `0 .. egress.len()`.
    egress: Vec<Secs>,
    /// Paged `PatternIdx -> earliest marked stop position` (`u16::MAX` when not queued).
    queue_pos: PagedU16,
    touched: Vec<StopIdx>,
    marked: Vec<(StopIdx, u32)>,
    improved: Vec<(StopIdx, u32)>,
    queue: Vec<PatternIdx>,
    /// `(stop, slot, access_secs + late_secs, late_secs)` for each distinct access stop.
    acc_stops: Vec<(StopIdx, u32, Secs, Secs)>,
    boards: Vec<Board>,
    seeds: Vec<Seed>,
    /// (trip, day) of continuation trips already ridden → lowest round.
    cont_done: FxHashMap<(TripIdx, i8), u8>,
    /// The same for those ridden by a seated ride with an inland number (trip, day, number, foreign): it may get off
    /// at fewer stops than one without (`cont_done`), who makes its ride needless; one not foreign makes a foreign
    /// one's needless.
    cont_inland: FxHashMap<(TripIdx, i8, u8, bool), u8>,
    /// Guaranteed connections made in the running round, boarded in the next (`ride_guarantees`).
    pend: Vec<Pend>,
    links: Vec<Link>,
    /// (trip, day, position) of vehicles boarded by a guaranteed connection → lowest round.
    guar_done: FxHashMap<(TripIdx, i8, u16), u8>,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_PLAN }>,
}

impl Scratch {
    fn ensure(&mut self, n_stops: usize, n_patterns: usize, anchor_stop: usize, anchor_pat: usize) {
        self.n_stops = n_stops;
        self.n_patterns = n_patterns;
        self.stop_slot.ensure(n_stops, anchor_stop);
        self.sflags.ensure(n_stops, anchor_stop);
        self.queue_pos.ensure(n_patterns, anchor_pat);
    }

    #[inline]
    fn alloc_slot(&mut self, stop: StopIdx) -> u32 {
        let id = self.touched.len() as u32;
        self.touched.push(stop);
        self.stop_slot.set(stop, id);
        self.sflags.or_assign(stop, F_SLOT);
        let idx = id as usize;
        if idx >= self.hot.len() {
            self.grow_slots(idx + 1);
        }
        self.hot[idx] = SlotHot {
            star_ride: Star { v: INF, stamp: 0 },
            star_ready: Star { v: INF, stamp: 0 },
            bound: INF,
            sflags: 0,
        };
        self.lab[idx] = [NO_LABEL; R];
        id
    }

    #[cold]
    #[inline(never)]
    fn grow_slots(&mut self, need: usize) {
        let new_len = need.next_power_of_two().max(1024);
        let fresh = SlotHot {
            star_ride: Star { v: INF, stamp: 0 },
            star_ready: Star { v: INF, stamp: 0 },
            bound: INF,
            sflags: 0,
        };
        self.hot.resize(new_len, fresh);
        self.lab.resize(new_len, [NO_LABEL; R]);
        self.par.resize(new_len, NO_PAR);
    }

    fn heap_bytes(&self) -> usize {
        self.stop_slot.heap_bytes()
            + self.sflags.heap_bytes()
            + self.queue_pos.heap_bytes()
            + self.hot.capacity() * std::mem::size_of::<SlotHot>()
            + self.lab.capacity() * std::mem::size_of::<[Label; R]>()
            + self.par.capacity() * std::mem::size_of::<SlotPar>()
            + self.egress.capacity() * std::mem::size_of::<Secs>()
            + self.touched.capacity() * std::mem::size_of::<StopIdx>()
            + self.marked.capacity() * std::mem::size_of::<(StopIdx, u32)>()
            + self.improved.capacity() * std::mem::size_of::<(StopIdx, u32)>()
            + self.queue.capacity() * std::mem::size_of::<PatternIdx>()
            + self.acc_stops.capacity() * std::mem::size_of::<(StopIdx, u32, Secs, Secs)>()
            + self.boards.capacity() * std::mem::size_of::<Board>()
            + self.seeds.capacity() * std::mem::size_of::<Seed>()
            + self.pend.capacity() * std::mem::size_of::<Pend>()
            + self.links.capacity() * std::mem::size_of::<Link>()
    }
}

/// Working memory of the searches running at once ([`kante_core::pool`]).
static SCRATCH: kante_core::pool::Pool<Scratch> = kante_core::pool::Pool::new(Scratch::default);

/// A trip on a service date, with everything needed to read its live times.
#[derive(Clone, Copy)]
struct Cur<'a> {
    /// Index of `arr₀` in `Timetable::times` (the trip's running times, from its start).
    base: usize,
    /// Seconds from the query date's to the trip's service date.
    shift: Secs,
    /// Seconds to add to the running times to get times relative to the query date: the trip's start plus `shift`.
    t0: Secs,
    live: Option<&'a TripLive>,
    trip: TripIdx,
    /// `Board` record, created when the first label needs it.
    rec: u32,
    prev: u32,
    /// Index of the trip among its pattern's trips of its service date, if known.
    slot: u32,
    pos: u16,
    day: i8,
    onboard: bool,
    /// The inland number of the call the traveller boarded at (`kante_core::inland_of`), in this trip or in one they
    /// stayed seated from. 0: none, or found in the vehicle (that ride is not judged).
    code: u8,
    /// Whether the seated ride has ridden a trip that is not of the own feeds of region `code`
    /// (`Timetable::trip_foreign_to`): then it does not get off at a call with number `code`.
    foreign: bool,
    /// `Board::via`.
    via: u32,
}

impl Cur<'_> {
    #[inline]
    fn arr(&self, times: &[Secs], i: usize) -> Secs {
        let t = times[self.base + 2 * i] + self.t0;
        match self.live {
            Some(l) => t + l.arr_delay_at(i),
            None => t,
        }
    }
    #[inline]
    fn dep(&self, times: &[Secs], i: usize) -> Secs {
        let t = times[self.base + 2 * i + 1] + self.t0;
        match self.live {
            Some(l) => t + l.dep_delay_at(i),
            None => t,
        }
    }
    #[inline]
    fn skipped(&self, i: usize) -> bool {
        match self.live {
            // The traveller sits in the on-board trip: a cancellation flag cannot apply to it.
            Some(l) if self.onboard => l.skipped.get(i).copied().unwrap_or(false),
            Some(l) => l.is_skipped(i),
            None => false,
        }
    }
}

struct Engine<'a> {
    rt: &'a Router,
    tt: &'a Timetable,
    /// Pre-dereferenced mapped slices from `Timetable` for branch-free hot-path reads.
    patterns: &'a [Pattern],
    pattern_stops: &'a [StopIdx],
    pattern_flags: &'a [u8],
    times: &'a [Secs],
    trips: &'a [Trip],
    trip_times: &'a [TripTimes],
    stop_change_secs: &'a [u16],
    days: DaySet<'a>,
    q: &'a Query<'a>,
    live: Option<&'a dyn LiveView>,
    max_delay: Secs,
    /// Delay bounds of the service dates `q.date - 1 ..= q.date + 1`.
    bounds: [DelayBounds<'a>; 3],
    fp: Option<&'a Footpaths>,
    s: &'a mut Scratch,
    /// Highest round = maximum number of rides.
    rounds: usize,
    speed: f32,
    margin: Secs,
    min_egress: Secs,
    lb: crate::lower_bounds::TargetBounds<'a>,
    /// Best arrival at the destination with at most `k` rides, over all iterations so far.
    target_best: [Secs; R],
    /// Egress stop through which `target_best[k]` improved in the current iteration.
    hits: [StopIdx; R],
    /// Stamps of the running ride phase and transfer phase (see `Star`).
    ride_stamp: u32,
    ready_stamp: u32,
}

pub(crate) fn plan(rt: &Router, q: &Query) -> Vec<Journey> {
    if q.egress.is_empty() || (q.onboard.is_none() && q.access.is_empty()) {
        return Vec::new();
    }
    let days = rt.day_set(q.date);
    SCRATCH.with(|s| run(rt, days, q, s))
}

fn run(rt: &Router, days: DaySet<'_>, q: &Query, s: &mut Scratch) -> Vec<Journey> {
    let tt: &Timetable = &rt.tt;
    let anchor_stop = q
        .access
        .first()
        .or_else(|| q.egress.first())
        .map_or(0, |&(st, _)| st as usize);
    let anchor_pat = if anchor_stop < tt.stops.len() {
        days.ix.static_boardable(anchor_stop as StopIdx).first().map_or(0, |b| b.pattern as usize)
    } else {
        0
    };
    s.ensure(tt.stops.len(), tt.patterns.len(), anchor_stop, anchor_pat);
    let fp = (q.footpaths.off.len() == tt.stops.len() + 1).then_some(q.footpaths);
    let speed = if q.walk_speed.is_finite() && q.walk_speed > 0.05 { q.walk_speed } else { kante_core::DEFAULT_SPEED_MPS };
    // Without live data on any date the search can touch (continuations and
    // on-board starts reach ±3 days), plan as without live data.
    let live = q.live.filter(|l| (-(MAX_DAY as i32)..=MAX_DAY as i32).any(|d| l.delay_bounds(q.date.saturating_add(d)).any()));
    let bounds = match live {
        Some(l) => [0, 1, 2].map(|d| l.delay_bounds(q.date + d - 1).fit(tt.patterns.len(), tt.stops.len())),
        None => [DelayBounds::NONE; 3],
    };
    let mut e = Engine {
        rt,
        tt,
        patterns: tt.patterns.as_slice(),
        pattern_stops: tt.pattern_stops.as_slice(),
        pattern_flags: tt.pattern_flags.as_slice(),
        times: tt.times.as_slice(),
        trips: tt.trips.as_slice(),
        trip_times: tt.trip_times.as_slice(),
        stop_change_secs: tt.stop_change_secs.as_slice(),
        days,
        q,
        live,
        max_delay: live.map_or(0, |l| l.max_delay().max(0)),
        bounds,
        fp,
        s,
        // The ride the traveller is already on is round 0 and counts as a ride.
        rounds: (q.max_transfers as usize + q.onboard.is_none() as usize).min(MAX_RIDES),
        speed,
        margin: q.transfer_margin.max(0),
        min_egress: INF,
        lb: crate::lower_bounds::TargetBounds::new(rt, q, live, fp, speed),
        // Arriving exactly at `max_arr` is still accepted: candidates must beat `target_best`.
        target_best: [q.max_arr.map_or(INF, |m| m.saturating_add(1)); R],
        hits: [NONE; R],
        ride_stamp: 0,
        ready_stamp: 0,
    };
    let mut out = Vec::new();
    if e.set_egress() {
        match q.onboard {
            Some(ob) => e.run_onboard(ob, &mut out),
            None => e.run_access(&mut out),
        }
    }
    timed!(18, e.reset());
    finalize(out)
}

impl<'a> Engine<'a> {
    /// A new phase for the `Star` caches: everything cached before is stale.
    fn next_stamp(&mut self) -> u32 {
        let s = &mut *self.s;
        s.stamp = s.stamp.wrapping_add(1);
        if s.stamp == 0 {
            // Wrapped after 4 billion phases: forget all stamps.
            for h in &mut s.hot[..s.touched.len()] {
                h.star_ride = Star::default();
                h.star_ready = Star::default();
            }
            s.stamp = 1;
        }
        s.stamp
    }

    fn set_egress(&mut self) -> bool {
        let n = self.s.n_stops;
        self.s.egress.clear();
        for &(st, secs) in self.q.egress {
            if (st as usize) < n && secs >= 0 {
                let slot = self.s.stop_slot.get(st);
                if slot == NONE {
                    let slot = self.s.alloc_slot(st);
                    debug_assert_eq!(slot as usize, self.s.egress.len());
                    self.s.egress.push(secs);
                    self.s.hot[slot as usize].sflags |= F_EGRESS;
                } else {
                    let e = &mut self.s.egress[slot as usize];
                    *e = (*e).min(secs);
                }
                self.min_egress = self.min_egress.min(secs);
            }
        }
        self.min_egress != INF
    }

    fn reset(&mut self) {
        let s = &mut *self.s;
        for &st in &s.touched {
            s.stop_slot.clear_entry(st);
            s.sflags.clear_entry(st);
        }
        s.touched.clear();
        s.stop_slot.trim();
        s.sflags.trim();
        s.queue_pos.trim();
        if s.hot.len() > MAX_KEEP_SLOTS {
            s.hot.truncate(MAX_KEEP_SLOTS);
            s.hot.shrink_to_fit();
            s.lab.truncate(MAX_KEEP_SLOTS);
            s.lab.shrink_to_fit();
            s.par.truncate(MAX_KEEP_SLOTS);
            s.par.shrink_to_fit();
        }
        s.egress.clear();
        s.acc_stops.clear();
        s.marked.clear();
        s.improved.clear();
        s.boards.clear();
        s.seeds.clear();
        s.cont_done.clear();
        s.cont_inland.clear();
        s.pend.clear();
        s.links.clear();
        s.guar_done.clear();
        if s.touched.capacity() > MAX_KEEP_SLOTS * 2 {
            s.touched.shrink_to(MAX_KEEP_SLOTS);
        }
        if s.boards.capacity() > MAX_KEEP_BOARDS {
            s.boards.shrink_to(MAX_KEEP_BOARDS);
        }
        if s.cont_done.capacity() > 4096 {
            s.cont_done.shrink_to(1024);
        }
        let bytes = s.heap_bytes();
        s.kept.set(bytes);
    }

    /// Trip instance `trip` on `q.date + day`, boarded at `pos`.
    fn inst(&self, trip: TripIdx, day: i8, pos: u16) -> Cur<'a> {
        let TripTimes { off, start } = self.trip_times[trip as usize];
        let shift = self.days.shift(day as i32);
        let live: Option<&'a dyn LiveView> = self.live;
        Cur {
            base: off as usize,
            shift,
            t0: start + shift,
            live: live.and_then(|l| l.trip(self.q.date + day as Date, trip)),
            trip,
            rec: NONE,
            prev: NONE,
            slot: NONE,
            pos,
            day,
            onboard: false,
            code: 0,
            foreign: false,
            via: NONE,
        }
    }

    #[inline]
    fn rec(&mut self, cur: &mut Cur<'a>) -> u32 {
        if cur.rec == NONE {
            cur.rec = self.s.boards.len() as u32;
            self.s.boards.push(Board { trip: cur.trip, prev: cur.prev, pos: cur.pos, day: cur.day, onboard: cur.onboard, via: cur.via });
        }
        cur.rec
    }

    /// How far before a live departure of pattern `p` on day `d` (0 = the date
    /// before the query date) its scheduled one can be, `None` if no trip of
    /// the pattern has live data on that date.
    #[inline]
    fn pat_back(&self, d: usize, p: PatternIdx) -> Option<Secs> {
        self.bounds[d].pattern(p).map(|b| b.min(self.max_delay))
    }

    /// The same for the departures from stop `s`.
    #[inline]
    fn stop_back(&self, d: usize, s: StopIdx) -> Option<Secs> {
        self.bounds[d].stop(s).map(|b| b.min(self.max_delay))
    }

    /// The trip of pattern `p` with the earliest (live) departure at position
    /// `i` in `[t, before)`, over the three service dates.
    #[inline]
    fn earliest(&self, h: &mut PatDays, p: PatternIdx, i: usize, t: Secs, before: Secs) -> Option<Cur<'a>> {
        self.earliest_from(h, p, i, t, before, None)
    }

    /// The vehicle of the pattern that leaves position `i` next after `c` (found by [`Self::earliest`] or by this),
    /// before `before`: the vehicles are ordered by (live) departure, then service date, then place in the date's
    /// departure column, so one that leaves in the same second as `c` is not passed over.
    #[inline]
    fn next_after(&self, h: &mut PatDays, p: PatternIdx, i: usize, c: &Cur<'a>, before: Secs) -> Option<Cur<'a>> {
        let dep = c.dep(self.times, i);
        self.earliest_from(h, p, i, dep, before, Some((dep, (c.day + 1) as usize, c.slot as usize)))
    }

    /// [`Self::earliest`]; with `after`, only a vehicle whose (departure, service date, place in the column) comes
    /// after it.
    fn earliest_from(&self, h: &mut PatDays, p: PatternIdx, i: usize, t: Secs, before: Secs, after: Option<(Secs, usize, usize)>) -> Option<Cur<'a>> {
        count!(5);
        let later = |dep: Secs, d: usize, j: usize| after.is_none_or(|a| (dep, d, j) > a);
        let (pmin, pmax) = (h.min, h.max);
        let (backs, live) = match self.live {
            None => ([None; 3], None),
            Some(lv) => {
                let backs = [0, 1, 2].map(|d| self.pat_back(d, p));
                let live = if backs == [None; 3] { None } else { Some(lv) };
                (backs, live)
            }
        };
        let mut best_dep = before;
        let mut best: Option<(TripIdx, usize, usize, Option<&'a TripLive>)> = None;
        match live {
            None => {
                // Plain binary search in the day's departure column. Service
                // dates follow each other in time unless the pattern runs
                // round the clock, so the first hit is normally the answer.
                let wraps = h.wraps();
                for d in 0..3usize {
                    let shift = self.days.shift(d as i32 - 1);
                    if pmax + shift < t {
                        continue;
                    }
                    if pmin + shift >= best_dep {
                        break;
                    }
                    let (col, trips) = self.days.column(h, d, i);
                    let target = (t as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs;
                    let mut j = col.partition_point(|&x| x < target);
                    while j < col.len() && !later(col[j] + shift, d, j) {
                        j += 1;
                    }
                    if j < col.len() {
                        let dep = col[j] + shift;
                        if dep < best_dep {
                            best_dep = dep;
                            best = Some((trips[j], d, j, None));
                        }
                        if !wraps {
                            break;
                        }
                    }
                }
            }
            Some(lv) => {
                for d in 0..3usize {
                    let shift = self.days.shift(d as i32 - 1);
                    let Some(back) = backs[d] else {
                        // No live trip on this date: the first scheduled one at or after `t`.
                        if pmax + shift < t || pmin + shift >= best_dep {
                            continue;
                        }
                        let (col, trips) = self.days.column(h, d, i);
                        let target = (t as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs;
                        let mut j = col.partition_point(|&x| x < target);
                        while j < col.len() && !later(col[j] + shift, d, j) {
                            j += 1;
                        }
                        if j < col.len() && col[j] + shift < best_dep {
                            best_dep = col[j] + shift;
                            best = Some((trips[j], d, j, None));
                        }
                        continue;
                    };
                    // Delays can reorder trips: start `back` earlier and
                    // compare live times until no later-scheduled trip can win.
                    let lo = t.saturating_sub(back);
                    if pmax + shift < lo {
                        continue;
                    }
                    if pmin + shift >= best_dep.saturating_add(EARLY_SLACK) {
                        break;
                    }
                    let (col, trips) = self.days.column(h, d, i);
                    let date = self.q.date + d as Date - 1;
                    let target = (lo as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs;
                    for j in col.partition_point(|&x| x < target)..col.len() {
                        let sd = col[j] + shift;
                        if sd >= best_dep.saturating_add(EARLY_SLACK) {
                            break;
                        }
                        let l = lv.trip(date, trips[j]);
                        let ld = match l {
                            Some(l) => {
                                if l.is_skipped(i) {
                                    continue;
                                }
                                sd + l.dep_delay_at(i)
                            }
                            None => sd,
                        };
                        if ld >= t && ld < best_dep && later(ld, d, j) {
                            best_dep = ld;
                            best = Some((trips[j], d, j, l));
                        }
                    }
                }
            }
        }
        best.map(|(trip, d, j, live)| {
            let TripTimes { off, start } = self.trip_times[trip as usize];
            let shift = self.days.shift(d as i32 - 1);
            Cur {
                base: off as usize,
                shift,
                t0: start + shift,
                live,
                trip,
                rec: NONE,
                prev: NONE,
                slot: j as u32,
                pos: i as u16,
                day: d as i8 - 1,
                onboard: false,
                code: 0,
                foreign: false,
                via: NONE,
            }
        })
    }

    /// Whether the trip before `c` in its pattern leaves at or after `r`
    /// (same service date, else the last trip of an earlier one).
    /// Only meaningful without live data and for patterns that do not wrap.
    #[inline(always)]
    fn prev_dep_ge(&self, h: &mut PatDays, i: usize, c: &Cur<'a>, r: Secs) -> bool {
        let d = (c.day + 1) as usize;
        if c.slot > 0 {
            return self.days.dep_at(h, d, i, c.slot as usize - 1) + c.shift >= r;
        }
        let mut dd = d;
        while dd > 0 {
            dd -= 1;
            let shift = self.days.shift(dd as i32 - 1);
            if h.max + shift < r {
                return false;
            }
            let (col, _) = self.days.column(h, dd, i);
            if let Some(&x) = col.last() {
                return x + shift >= r;
            }
        }
        false
    }

    /// Every trip of pattern `p` with a (live) departure at position `i` in `[lo, hi]`.
    fn trips_in(&self, h: &mut PatDays, p: PatternIdx, i: usize, lo: Secs, hi: Secs, mut f: impl FnMut(TripIdx, i8, Secs)) {
        let (pmin, pmax) = (h.min, h.max);
        for d in 0..3usize {
            let shift = self.days.shift(d as i32 - 1);
            let (back, ahead, live) = match self.pat_back(d, p) {
                Some(b) => (b, EARLY_SLACK, self.live),
                None => (0, 0, None),
            };
            let (slo, shi) = (lo.saturating_sub(back), hi.saturating_add(ahead));
            if pmax + shift < slo || pmin + shift > shi {
                continue;
            }
            let (col, trips) = self.days.column(h, d, i);
            let date = self.q.date + d as Date - 1;
            for j in col.partition_point(|&x| x + shift < slo)..col.len() {
                let sd = col[j] + shift;
                if sd > shi {
                    break;
                }
                let ld = match live.and_then(|l| l.trip(date, trips[j])) {
                    Some(l) => {
                        if l.is_skipped(i) {
                            continue;
                        }
                        sd + l.dep_delay_at(i)
                    }
                    None => sd,
                };
                if ld >= lo && ld <= hi {
                    f(trips[j], d as i8 - 1, ld);
                }
            }
        }
    }

    /// A vehicle boarded as `cur` reaches `stop` (position `pos`) at `a` in round `k`.
    /// Returns the stop's slot index (allocated if accepted).
    #[inline]
    fn arrive(&mut self, k: usize, stop: StopIdx, slot: u32, a: Secs, cur: &mut Cur<'a>, pos: usize) -> u32 {
        if a.saturating_add(self.min_egress) >= self.target_best[k] {
            return slot;
        }
        self.arrive_checked(k, stop, slot, a, cur, pos)
    }

    #[inline]
    fn arrive_checked(&mut self, k: usize, stop: StopIdx, mut slot: u32, a: Secs, cur: &mut Cur<'a>, pos: usize) -> u32 {
        if slot != NONE {
            let s = &mut *self.s;
            let si = slot as usize;
            let st = &mut s.hot[si].star_ride;
            if st.stamp != self.ride_stamp {
                *st = Star { v: s.lab[si][..=k].iter().map(|l| l.ride).min().unwrap(), stamp: self.ride_stamp };
            }
            if a >= st.v {
                return slot;
            }
        }
        if self.lb.prune(stop, a, self.target_best[k]) {
            return slot;
        }
        if slot == NONE {
            slot = self.s.alloc_slot(stop);
        }
        let si = slot as usize;
        self.s.hot[si].star_ride = Star { v: a, stamp: self.ride_stamp };
        count!(8);
        let rec = self.rec(cur);
        let s = &mut *self.s;
        s.lab[si][k].ride = a;
        s.par[si].board[k] = rec;
        s.par[si].pos[k] = pos as u16;
        let f = &mut s.hot[si].sflags;
        let fl = *f;
        if fl & F_IMPROVED == 0 {
            *f = fl | F_IMPROVED;
            s.improved.push((stop, slot));
        }
        if fl & F_EGRESS != 0 {
            let at = a + s.egress[si];
            if at < self.target_best[k] {
                for t in &mut self.target_best[k..] {
                    *t = (*t).min(at);
                }
                self.hits[k] = stop;
            }
        }
        slot
    }

    /// Best `ready` label of slot `slot` over rounds `0..=k` in the running transfer phase.
    #[inline]
    fn ready_star(&mut self, k: usize, slot: u32) -> Secs {
        let s = &mut *self.s;
        let si = slot as usize;
        let st = &mut s.hot[si].star_ready;
        if st.stamp != self.ready_stamp {
            *st = Star { v: s.lab[si][..=k].iter().map(|l| l.ready).min().unwrap(), stamp: self.ready_stamp };
        }
        st.v
    }

    /// Boarding at `to` becomes possible at `cand` after `k` rides, coming
    /// from `from`. `best` is `ready_star(k, to_slot)` (or `INF` if untouched).
    #[inline]
    fn set_ready(&mut self, k: usize, to: StopIdx, mut to_slot: u32, cand: Secs, from: StopIdx, best: Secs) {
        if cand >= best || cand.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(to, cand, self.target_best[k + 1]) {
            return;
        }
        count!(10);
        if to_slot == NONE {
            to_slot = self.s.alloc_slot(to);
        }
        let ti = to_slot as usize;
        let s = &mut *self.s;
        s.hot[ti].star_ready = Star { v: cand, stamp: self.ready_stamp };
        s.lab[ti][k].ready = cand;
        s.par[ti].from[k] = from;
        let f = &mut s.hot[ti].sflags;
        let fl = *f;
        if fl & F_MARKED == 0 {
            *f = fl | F_MARKED;
            s.sflags.or_assign(to, F_MARKED);
            s.marked.push((to, to_slot));
            // First improvement in this phase: `best` is still the value from
            // before it, i.e. what earlier iterations and lower rounds had.
            s.hot[ti].bound = best;
        }
    }

    /// Ride `cur` from position `from` to the end of the trip and on into its continuations.
    fn ride(&mut self, k: usize, cur: &mut Cur<'a>, from: usize) {
        let pat = &self.patterns[self.trips[cur.trip as usize].pattern as usize];
        if pat.marks & PATTERN_INLAND != 0 {
            return self.ride_inland(k, cur, from);
        }
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &self.pattern_stops[off..off + n];
        let flags = &self.pattern_flags[off..off + n];
        let times = self.times;
        let guar = self.rt.guar.has_pat(self.trips[cur.trip as usize].pattern);
        count!(7, n - from - 1);
        for i in from + 1..n {
            let s = stops[i];
            let sf = self.s.sflags.get(s);
            let mut slot = NONE;
            let mut loaded = false;
            if flags[i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(times, i);
                if a.saturating_add(self.min_egress) < self.target_best[k] {
                    if sf & F_SLOT != 0 {
                        slot = self.s.stop_slot.get(s);
                        loaded = true;
                    }
                    slot = self.arrive_checked(k, s, slot, a, cur, i);
                    if slot != NONE {
                        loaded = true;
                    }
                }
                if guar {
                    self.guar_at(k, cur, i, s, a);
                }
            }
            if k >= 2 && sf & F_ACCESS != 0 {
                let sl = if loaded { slot } else { self.s.stop_slot.get(s) };
                if sl != NONE && self.walkable(sl, flags[i], cur, i, n) {
                    return;
                }
            }
        }
        self.follow(k, cur);
    }

    /// [`Self::ride`] in a pattern with inland calls: the traveller does not get off where the call's number is
    /// the one they got on with.
    #[inline(never)]
    fn ride_inland(&mut self, k: usize, cur: &mut Cur<'a>, from: usize) {
        let pat = &self.patterns[self.trips[cur.trip as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &self.pattern_stops[off..off + n];
        let flags = &self.pattern_flags[off..off + n];
        let times = self.times;
        let guar = self.rt.guar.has_pat(self.trips[cur.trip as usize].pattern);
        if cur.prev == NONE && !cur.onboard {
            // boarded here (not stayed seated into: that keeps what it had; nor found in the vehicle, where nobody
            // knows: that ride is not judged)
            cur.code = inland_of(flags[from]);
            cur.foreign = self.rt.trip_foreign_to(cur.trip, cur.code);
        }
        count!(7, n - from - 1);
        for i in from + 1..n {
            let s = stops[i];
            let sf = self.s.sflags.get(s);
            let mut slot = self.s.stop_slot.get(s);
            if flags[i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) && !inland_refuses(cur.code, cur.foreign, flags[i]) {
                let a = cur.arr(times, i);
                if a.saturating_add(self.min_egress) < self.target_best[k] {
                    slot = self.arrive_checked(k, s, slot, a, cur, i);
                }
                if guar {
                    self.guar_at(k, cur, i, s, a);
                }
            }
            // (the traveller who walks here and boards has this call's number: they may get off wherever this
            // one may if it is the same, or none)
            let x = inland_of(flags[i]);
            if k >= 2 && sf & F_ACCESS != 0 && slot != NONE && (x == 0 || x == cur.code) && self.walkable(slot, flags[i], cur, i, n) {
                return;
            }
        }
        self.follow(k, cur);
    }

    /// Riding on from here is pointless: the traveller could have walked from
    /// the origin to this access stop and boarded the same vehicle with fewer
    /// rides and a later departure. (Inside the window that journey is found
    /// by its own seed; this also drops the detour when it lies outside.)
    /// Caller guarantees `SLOT_ACCESS` is set on `stop_slot`.
    #[inline]
    fn walkable(&self, slot: u32, flag: u8, cur: &Cur<'a>, i: usize, n: usize) -> bool {
        i + 1 < n
            && flag & FLAG_NO_PICKUP == 0
            && !cur.skipped(i)
            && cur.dep(self.times, i) >= self.s.lab[slot as usize][0].ready
    }

    /// Stay seated: at the last stop of `cur` keep riding the trips it continues as.
    fn follow(&mut self, k: usize, cur: &mut Cur<'a>) {
        if !self.rt.trip_has_cont(cur.trip) {
            return;
        }
        let tt = self.tt;
        let n = tt.patterns[tt.trips[cur.trip as usize].pattern as usize].n_stops as usize;
        if cur.skipped(n - 1) {
            return;
        }
        let date_a = self.q.date + cur.day as Date;
        let sched_arr = tt.times[cur.base + 2 * (n - 1)] + cur.t0;
        for c in tt.continuations_from(cur.trip) {
            if c.service != NONE && !tt.service_active(c.service, date_a) {
                continue;
            }
            let b = c.to;
            let pb = &tt.patterns[tt.trips[b as usize].pattern as usize];
            if pb.n_stops < 2 {
                continue;
            }
            let TripTimes { off, start } = tt.trip_times[b as usize];
            let base = off as usize;
            let dep0 = tt.times[base + 1] + start;
            // The continuation normally runs on the same service date; around
            // midnight the feed may attach it to a neighbouring one.
            let mut found = None;
            for dd in [0, 1, -1] {
                let day = cur.day as i32 + dd;
                if day.abs() > MAX_DAY as i32 || !tt.trip_active(b, date_a + dd) {
                    continue;
                }
                let gap = dep0 + self.days.shift(day) - sched_arr;
                if (0..=MAX_CONT_GAP).contains(&gap) {
                    found = Some(day as i8);
                    break;
                }
            }
            let Some(day) = found else { continue };
            let live: Option<&'a dyn LiveView> = self.live;
            let live_b = live.and_then(|l| l.trip(self.q.date + day as Date, b));
            if live_b.is_some_and(|l| l.is_skipped(0)) {
                continue;
            }
            // Live data that has the trip leave before the vehicle arrives (it went with another vehicle, or the
            // feeds contradict each other): no staying seated into it. (The live snapshot carries a late vehicle's
            // lateness into the trip it goes on as, so this is what is left over.)
            let b_dep0 = dep0 + self.days.shift(day as i32) + live_b.map_or(0, |l| l.dep_delay_at(0));
            if b_dep0 < cur.arr(&tt.times, n - 1) {
                continue;
            }
            // Staying seated is one seated ride: it keeps the number it boarded with, and has ridden this trip too.
            let code = cur.code;
            let foreign = cur.foreign || self.rt.trip_foreign_to(b, code);
            // A continuation trip is ridden from its first stop whoever feeds
            // it, so once per trip instance and round is enough: once without
            // a number; else once with each number and foreignness while none
            // has been without (and not foreign where it was without).
            let done = |m: Option<&u8>| m.is_some_and(|&d| d as usize <= k);
            if done(self.s.cont_done.get(&(b, day))) || (code != 0 && (done(self.s.cont_inland.get(&(b, day, code, false))) || done(self.s.cont_inland.get(&(b, day, code, foreign))))) {
                continue;
            }
            if code == 0 {
                self.s.cont_done.insert((b, day), k as u8);
            } else {
                self.s.cont_inland.insert((b, day, code, foreign), k as u8);
            }
            let prev = self.rec(cur);
            let shift = self.days.shift(day as i32);
            let mut child = Cur { base, shift, t0: start + shift, live: live_b, trip: b, rec: NONE, prev, slot: NONE, pos: 0, day, onboard: false, code, foreign, via: NONE };
            self.ride(k, &mut child, 0);
        }
    }

    /// Does this trip leave out a stop after position `i` today?
    #[inline]
    fn skips_after(c: &Cur<'a>, i: usize) -> bool {
        c.live.is_some_and(|l| l.skipped.iter().skip(i + 1).any(|&x| x))
    }

    /// The earliest trip normally stands for all later trips of its pattern.
    /// Not when it leaves out stops further on: then the following trips are
    /// ridden from position `i` as well, until one serves every stop.
    fn ride_alternatives(&mut self, k: usize, h: &mut PatDays, p: PatternIdx, i: usize, first: &Cur<'a>, before: Secs) {
        let mut c = *first;
        for _ in 0..4 {
            if !Self::skips_after(&c, i) {
                return;
            }
            let Some(mut alt) = self.next_after(h, p, i, &c, before) else { return };
            self.ride(k, &mut alt, i);
            c = alt;
        }
    }

    /// Round `k >= 1`: scan pattern `p` from position `start`, boarding at marked stops.
    #[inline(never)]
    fn scan_pattern(&mut self, k: usize, p: PatternIdx, start: usize) {
        let guar = self.rt.guar.has_pat(p);
        if guar {
            self.scan_guar_trips(k, p, start);
        }
        let pat = &self.patterns[p as usize];
        if pat.marks & PATTERN_INLAND != 0 {
            return self.scan_inland(k, p, start);
        }
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &self.pattern_stops[off..off + n];
        let flags = &self.pattern_flags[off..off + n];
        let times = self.times;
        let mut h = self.days.pat(p);
        let has_live = self.live.is_some();
        let plain = !h.wraps() && (!has_live || (0..3).all(|d| self.pat_back(d, p).is_none()));
        count!(3);
        count!(4, n - start);
        let mut i = start;
        'outer: while i < n {
            // Phase A: not boarded yet — skip straight to the first boardable marked stop.
            let mut c = loop {
                if i + 1 >= n {
                    return;
                }
                let s = stops[i];
                let f = flags[i];
                if f & FLAG_NO_PICKUP == 0 && self.s.sflags.get(s) & F_MARKED != 0 {
                    let si = self.s.stop_slot.get(s) as usize;
                    let r = self.s.lab[si][k - 1].ready;
                    let upper = self.s.hot[si].bound;
                    if r < upper {
                        if let Some(nc) = self.earliest(&mut h, p, i, r, upper) {
                            count!(6);
                            if has_live {
                                self.ride_alternatives(k, &mut h, p, i, &nc, upper);
                            }
                            i += 1;
                            break nc;
                        }
                    }
                }
                i += 1;
            };
            // Phase B: boarded on `c` — no `Option` discriminant checks.
            while i < n {
                let s = stops[i];
                let f = flags[i];
                let sf = self.s.sflags.get(s);
                let mut slot = NONE;
                let mut loaded = false;
                if f & FLAG_NO_DROPOFF == 0 && (!has_live || !c.skipped(i)) {
                    let a = if has_live { c.arr(times, i) } else { times[c.base + 2 * i] + c.t0 };
                    if a.saturating_add(self.min_egress) < self.target_best[k] {
                        if sf & F_SLOT != 0 {
                            slot = self.s.stop_slot.get(s);
                            loaded = true;
                        }
                        slot = self.arrive_checked(k, s, slot, a, &mut c, i);
                        if slot != NONE {
                            loaded = true;
                        }
                    }
                    if guar {
                        self.guar_at(k, &mut c, i, s, a);
                    }
                }
                if k >= 2 && sf & F_ACCESS != 0 {
                    let sl = if loaded { slot } else { self.s.stop_slot.get(s) };
                    if sl != NONE && self.walkable(sl, f, &c, i, n) {
                        // Dropped `c` (walkable): re-evaluate stop `i` for boarding in Phase A.
                        continue 'outer;
                    }
                }
                if i + 1 < n && sf & F_MARKED != 0 && f & FLAG_NO_PICKUP == 0 {
                    let si = if loaded { slot } else { self.s.stop_slot.get(s) } as usize;
                    let r = self.s.lab[si][k - 1].ready;
                    let cd = if has_live { c.dep(times, i) } else { times[c.base + 2 * i + 1] + c.t0 };
                    let upper = self.s.hot[si].bound.min(cd);
                    if r < upper {
                        // With a vehicle already boarded, an earlier one can only be
                        // caught here if its predecessor leaves at or after `r`.
                        let worth = if plain && c.slot != NONE { self.prev_dep_ge(&mut h, i, &c, r) } else { true };
                        if worth {
                            if let Some(nc) = self.earliest(&mut h, p, i, r, upper) {
                                // The trip we leave may still continue somewhere useful.
                                self.follow(k, &mut c);
                                count!(6);
                                if has_live {
                                    self.ride_alternatives(k, &mut h, p, i, &nc, self.s.hot[si].bound);
                                }
                                c = nc;
                            }
                        }
                    }
                }
                i += 1;
            }
            self.follow(k, &mut c);
            return;
        }
    }

    /// [`Self::scan_pattern`] for a pattern with inland calls (see the module's docs, "Rides inside a region").
    ///
    /// `on`: the vehicles travellers are in, by departure from the stop the scan is at. Each has another inland
    /// number, and none comes after one without a number: that one may get off wherever a later one may, and
    /// sooner. With no numbered call ahead of the first boarding this is the one vehicle of `scan_pattern`.
    #[inline(never)]
    fn scan_inland(&mut self, k: usize, p: PatternIdx, start: usize) {
        let guar = self.rt.guar.has_pat(p);
        let pat = &self.patterns[p as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &self.pattern_stops[off..off + n];
        let flags = &self.pattern_flags[off..off + n];
        let times = self.times;
        let mut h = self.days.pat(p);
        let has_live = self.live.is_some();
        count!(3);
        count!(4, n - start);
        let mut on: Vec<Cur<'a>> = Vec::new();
        for i in start..n {
            let (s, f) = (stops[i], flags[i]);
            let sf = self.s.sflags.get(s);
            let x = inland_of(f);
            let mut slot = self.s.stop_slot.get(s);
            // Getting off: everyone who may, here.
            if f & FLAG_NO_DROPOFF == 0 {
                for c in on.iter_mut() {
                    if inland_refuses(c.code, c.foreign, f) || c.skipped(i) {
                        continue;
                    }
                    let a = c.arr(times, i);
                    if a.saturating_add(self.min_egress) < self.target_best[k] {
                        slot = self.arrive_checked(k, s, slot, a, c, i);
                    }
                    if guar {
                        self.guar_at(k, c, i, s, a);
                    }
                }
            }
            // A vehicle the traveller could have walked to here from the origin and boarded, to get off wherever
            // they may now (this call's number is theirs, or none): its ride ends (`walkable`). Else it goes on.
            if k >= 2 && sf & F_ACCESS != 0 && slot != NONE {
                on.retain(|c| !((x == 0 || x == c.code) && self.walkable(slot, f, c, i, n)));
            }
            // Getting on: whoever boards here has this call's number.
            if i + 1 < n && sf & F_MARKED != 0 && f & FLAG_NO_PICKUP == 0 {
                let si = slot as usize;
                let r = self.s.lab[si][k - 1].ready;
                let bound = self.s.hot[si].bound;
                // No use boarding a vehicle that leaves no earlier than one whose travellers may get off wherever
                // this call's may: one boarded with the same number, or with none.
                let upper = on.iter().filter(|c| c.code == 0 || c.code == x).map(|c| c.dep(times, i)).fold(bound, Secs::min);
                if r < upper {
                    if let Some(mut nc) = self.earliest(&mut h, p, i, r, upper) {
                        count!(6);
                        nc.code = x;
                        nc.foreign = self.rt.trip_foreign_to(nc.trip, x);
                        if has_live {
                            self.ride_alternatives(k, &mut h, p, i, &nc, bound);
                        }
                        // It stands for every vehicle that leaves no earlier and lets off nowhere it does not.
                        // What those continue as is theirs still (and with their number).
                        let nd = nc.dep(times, i);
                        let mut j = 0;
                        while j < on.len() {
                            if (x == 0 || on[j].code == x) && on[j].dep(times, i) >= nd {
                                let mut gone = on.remove(j);
                                self.follow(k, &mut gone);
                            } else {
                                j += 1;
                            }
                        }
                        let at = on.iter().position(|c| c.dep(times, i) > nd).unwrap_or(on.len());
                        on.insert(at, nc);
                    }
                }
            }
        }
        for mut c in on {
            self.follow(k, &mut c);
        }
    }

    /// The guaranteed connections from stop `s` (`Timetable::guarantees[range]`).
    #[inline]
    fn guar_range(&self, s: StopIdx) -> std::ops::Range<usize> {
        let g = self.tt.guarantees.as_slice();
        g.partition_point(|x| x.from_stop < s)..g.partition_point(|x| x.from_stop <= s)
    }

    /// The traveller in `cur` (round `k`) may get off at position `i` (stop `s`) at `a`: keep the guaranteed
    /// connections there that name its trip or line, for round `k + 1`. Pruned on `a` itself: no margin follows.
    #[inline(never)]
    fn guar_at(&mut self, k: usize, cur: &mut Cur<'a>, i: usize, s: StopIdx, a: Secs) {
        if k >= self.rounds {
            return;
        }
        let r = self.guar_range(s);
        if r.is_empty() || a.saturating_add(self.min_egress) >= self.target_best[k + 1] {
            return;
        }
        let tt: &'a Timetable = self.tt;
        let (trip, line) = (cur.trip, self.patterns[self.trips[cur.trip as usize].pattern as usize].line);
        let gs = &tt.guarantees[r.clone()];
        let named = |g: &Guarantee| match g.from_scope {
            GuaranteeScope::Trip => g.from == trip,
            GuaranteeScope::Line => g.from == line,
            GuaranteeScope::Stop => false,
        };
        if !gs.iter().any(named) || self.lb.prune(s, a, self.target_best[k + 1]) {
            return;
        }
        for (gi, g) in r.zip(gs) {
            if named(g) {
                let rec = self.rec(cur);
                self.s.pend.push(Pend { g: gi as u32, rec, arr: a, pos: i as u16 });
            }
        }
    }

    /// The trips of pattern `p` that rows name as A, in round `k`: the scan lets the earliest vehicle stand for
    /// the later ones, which a row naming a later one does not. Each is boarded where it first can be from a
    /// marked stop, and again where whoever boards may get off somewhere the earlier boarding may not (another
    /// inland number: as `scan_inland`), and its guaranteed connections are kept (`guar_at`) at every stop after.
    #[inline(never)]
    fn scan_guar_trips(&mut self, k: usize, p: PatternIdx, start: usize) {
        let rt: &'a Router = self.rt;
        let Some(list) = rt.guar.trips.get(&p) else { return };
        let pat = &self.patterns[p as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &self.pattern_stops[off..off + n];
        let flags = &self.pattern_flags[off..off + n];
        let inland = pat.marks & PATTERN_INLAND != 0;
        let times = self.times;
        for &t in list.iter() {
            for day in -1i8..=1 {
                if !self.tt.trip_active(t, self.q.date + day as Date) {
                    continue;
                }
                let mut on: Vec<Cur<'a>> = Vec::new();
                for i in start..n {
                    let (s, f) = (stops[i], flags[i]);
                    let sf = self.s.sflags.get(s);
                    let x = inland_of(f);
                    for c in on.iter_mut() {
                        if f & FLAG_NO_DROPOFF == 0 && !c.skipped(i) && !inland_refuses(c.code, c.foreign, f) {
                            let a = c.arr(times, i);
                            self.guar_at(k, c, i, s, a);
                        }
                    }
                    if k >= 2 && sf & F_ACCESS != 0 {
                        let sl = self.s.stop_slot.get(s);
                        if sl != NONE {
                            on.retain(|c| !((x == 0 || x == c.code) && self.walkable(sl, f, c, i, n)));
                        }
                    }
                    let code = if inland { x } else { 0 };
                    if i + 1 < n && f & FLAG_NO_PICKUP == 0 && sf & F_MARKED != 0 && !on.iter().any(|c| c.code == 0 || c.code == code) {
                        let mut c = self.inst(t, day, i as u16);
                        let si = self.s.stop_slot.get(s) as usize;
                        if !c.skipped(i) && c.dep(times, i) >= self.s.lab[si][k - 1].ready {
                            c.code = code;
                            c.foreign = rt.trip_foreign_to(t, code);
                            on.push(c);
                        }
                    }
                }
            }
        }
    }

    /// Start of round `k`: board the vehicles the guaranteed connections of round `k - 1` reach (`Scratch::pend`).
    #[inline(never)]
    fn ride_guarantees(&mut self, k: usize) {
        if self.s.pend.is_empty() {
            return;
        }
        let pend = std::mem::take(&mut self.s.pend);
        let tt = self.tt;
        let modes = self.q.modes;
        for p in &pend {
            let g = tt.guarantees[p.g as usize];
            let trips_only = g.from_scope == GuaranteeScope::Trip && g.to_scope == GuaranteeScope::Trip;
            let (walk, var_m, fix_s) = if trips_only || g.from_stop == g.to_stop {
                (0, 0, 0)
            } else {
                let Some((v, f)) = self.fp.and_then(|fp| fp.get(g.from_stop, g.to_stop)) else { continue };
                let w = ceil_walk_secs(v, f, self.speed);
                if w > self.q.max_walk {
                    continue;
                }
                (w, v, f)
            };
            let t = p.arr + walk;
            if t.saturating_add(self.min_egress) >= self.target_best[k] {
                continue;
            }
            let mut link = NONE;
            let ab = (p, g.from_stop, walk, var_m, fix_s);
            if g.to_scope == GuaranteeScope::Trip {
                if let Some(c) = self.guar_trip(g.to, g.to_stop, t, p.arr) {
                    self.board_guar(k, &mut link, ab, c);
                }
                continue;
            }
            let ix = self.days.ix;
            for &Boardable { pattern: bp, pos, mode } in ix.static_boardable(g.to_stop) {
                if mode & modes == 0 || !self.days.pat_active_any(bp) || (g.to_scope == GuaranteeScope::Line && self.patterns[bp as usize].line != g.to) {
                    continue;
                }
                let mut h = self.days.pat(bp);
                let i = pos as usize;
                let Some(mut c) = self.earliest(&mut h, bp, i, t, INF) else { continue };
                // (as `ride_alternatives`: the following vehicles too while this one leaves out a stop further on)
                for n in 0..5 {
                    let skips = n < 4 && Self::skips_after(&c, i);
                    let next = if skips { self.next_after(&mut h, bp, i, &c, INF) } else { None };
                    self.board_guar(k, &mut link, ab, c);
                    match next {
                        Some(x) => c = x,
                        None => break,
                    }
                }
            }
        }
        let mut pend = pend;
        pend.clear();
        if self.s.pend.is_empty() {
            self.s.pend = pend;
        }
    }

    /// Trip `b` as a guaranteed connection at stop `to` for a traveller there at `t`, who arrived at `arr`: on the
    /// service date (of those the search reaches) whose scheduled departure from `to` is nearest `arr`, from the
    /// first position at `to` where it takes passengers and leaves at or after `t` (live).
    fn guar_trip(&self, b: TripIdx, to: StopIdx, t: Secs, arr: Secs) -> Option<Cur<'a>> {
        let tt = self.tt;
        if self.q.modes & tt.trip_line(b).mode.bit() == 0 {
            return None;
        }
        let pat = &self.patterns[self.trips[b as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &self.pattern_stops[off..off + n];
        let flags = &self.pattern_flags[off..off + n];
        let j0 = stops.iter().position(|&s| s == to)?;
        let TripTimes { off: base, start } = self.trip_times[b as usize];
        let sched = self.times[base as usize + 2 * j0 + 1] + start;
        let mut best: Option<(i64, i8)> = None;
        for d in -(MAX_DAY as i32)..=MAX_DAY as i32 {
            if !tt.trip_active(b, self.q.date + d) {
                continue;
            }
            let gap = (sched as i64 + self.days.shift(d) as i64 - arr as i64).abs();
            if best.is_none_or(|(g, _)| gap < g) {
                best = Some((gap, d as i8));
            }
        }
        let mut c = self.inst(b, best?.1, 0);
        let j = (j0..n - 1).find(|&j| stops[j] == to && flags[j] & FLAG_NO_PICKUP == 0 && !c.skipped(j) && c.dep(self.times, j) >= t)?;
        c.pos = j as u16;
        Some(c)
    }

    /// Ride `c` in round `k` as the guaranteed connection `ab` (pending row, A's stop, walk, footpath) makes it,
    /// unless that vehicle was boarded so in this round or a lower one already.
    fn board_guar(&mut self, k: usize, link: &mut u32, ab: (&Pend, StopIdx, Secs, u16, u16), mut c: Cur<'a>) {
        let (p, from, walk, var_m, fix_s) = ab;
        let key = (c.trip, c.day, c.pos);
        if self.s.guar_done.get(&key).is_some_and(|&r| r as usize <= k) {
            return;
        }
        self.s.guar_done.insert(key, k as u8);
        if *link == NONE {
            *link = self.s.links.len() as u32;
            self.s.links.push(Link { rec: p.rec, from, walk, pos: p.pos, var_m, fix_s });
        }
        c.via = *link;
        let i = c.pos as usize;
        self.ride(k, &mut c, i);
    }

    /// `transfers` at stop `s` (slot `slot`), reached in round `k` at `ride`: its guaranteed connections that
    /// name no vehicle as A. To a stop they set the `ready` label with the walk alone; to a trip or line they
    /// are kept for round `k + 1` from the ride the label has now.
    #[inline(never)]
    fn guar_stop(&mut self, k: usize, s: StopIdx, slot: u32, ride: Secs) {
        if ride.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(s, ride, self.target_best[k + 1]) {
            return;
        }
        let tt = self.tt;
        let si = slot as usize;
        for gi in self.guar_range(s) {
            let g = tt.guarantees[gi];
            if g.from_scope != GuaranteeScope::Stop {
                continue;
            }
            if g.to_scope != GuaranteeScope::Stop {
                let rec = self.s.par[si].board[k];
                let pos = self.s.par[si].pos[k];
                self.s.pend.push(Pend { g: gi as u32, rec, arr: ride, pos });
                continue;
            }
            let to = g.to_stop;
            let w = if to == s {
                0
            } else {
                let Some((v, f)) = self.fp.and_then(|fp| fp.get(s, to)) else { continue };
                let w = ceil_walk_secs(v, f, self.speed);
                if w > self.q.max_walk {
                    continue;
                }
                w
            };
            let to_slot = self.s.stop_slot.get(to);
            let best = if to_slot != NONE { self.ready_star(k, to_slot) } else { INF };
            self.set_ready(k, to, to_slot, ride + w, s, best);
        }
    }

    #[inline(never)]
    fn scan_round(&mut self, k: usize) {
        self.ride_stamp = self.next_stamp();
        self.ride_guarantees(k);
        let marked = std::mem::take(&mut self.s.marked);
        let mut queue = std::mem::take(&mut self.s.queue);
        let modes = self.q.modes;
        let all_modes = (modes & crate::ALL_MODES) == crate::ALL_MODES;
        count!(11, marked.len());
        let days = self.days;
        let ix = days.ix;
        let stop_span = ix.stop_span.as_slice();
        let stop_v0 = ix.stop_v0.as_slice();
        let stop_var_off = ix.stop_var_off.as_slice();
        let stop_vars = ix.stop_vars.as_slice();
        let stop_var_board = ix.stop_var_board.as_slice();
        let stop_var_sd = ix.stop_var_sd.as_slice();
        let has_live = self.live.is_some();
        timed!(14, for &(s, slot) in &marked {
            let su = s as usize;
            let [s_min, s_max] = stop_span[su];
            if s_min > s_max {
                continue;
            }
            let si = slot as usize;
            let bound = self.s.hot[si].bound;
            let ready = self.s.lab[si][k - 1].ready;
            let mut done0 = STOP_VAR_EMPTY;
            let mut done1 = STOP_VAR_EMPTY;
            for d in 0..3usize {
                let shift = days.shift(d as i32 - 1);
                let (lo_t, hi_t) = if has_live {
                    let (back, ahead) = match self.stop_back(d, s) {
                        Some(b) => (b, EARLY_SLACK),
                        None => (0, 0),
                    };
                    (ready.saturating_sub(back), bound.saturating_add(ahead))
                } else {
                    (ready, bound)
                };
                if s_max.saturating_add(shift) < lo_t || s_min.saturating_add(shift) >= hi_t {
                    continue;
                }
                if days.day_t_max[d].saturating_add(shift) < lo_t || days.day_t_min[d].saturating_add(shift) >= hi_t {
                    continue;
                }
                let Some(sv_row) = days.stop_vars[d] else { continue };
                let lv = sv_row[su];
                if lv == STOP_VAR_EMPTY {
                    continue;
                }
                if bound == INF && (lv == done0 || lv == done1) {
                    continue;
                }
                let sv = if lv == 0 {
                    stop_v0[su]
                } else {
                    stop_vars[stop_var_off[su] as usize + lv as usize - 1]
                };
                let b_len = sv.board_len();
                let exact = sv.is_exact();
                if bound != INF && b_len > 1 && !sv.sd_overflow() {
                    let sd_off = sv.sd_off as usize;
                    let deps = &stop_var_sd[sd_off..sd_off + sv.sd_len as usize];
                    if deps.is_empty() {
                        continue;
                    }
                    if d == 0 && ((deps[deps.len() - 1] >> ENT_BITS) as Secs).saturating_add(shift) < lo_t {
                        continue;
                    }
                    if d == 2 && ((deps[0] >> ENT_BITS) as Secs).saturating_add(shift) >= hi_t {
                        continue;
                    }
                    let from = ((lo_t - shift).clamp(0, MAX_PACKED_TIME - 1) as u32) << ENT_BITS;
                    let lo_i = deps.partition_point(|&x| x < from);
                    if lo_i >= deps.len() || (deps[lo_i] >> ENT_BITS) as Secs + shift >= hi_t {
                        continue;
                    }
                    let budget = 2 * b_len + 8;
                    if !deps.get(lo_i + budget).is_some_and(|&x| (x >> ENT_BITS) as Secs + shift < hi_t) {
                        let b_off = sv.board_off as usize;
                        let board = &stop_var_board[b_off..b_off + b_len];
                        if exact {
                            if all_modes {
                                for &x in &deps[lo_i..] {
                                    if (x >> ENT_BITS) as Secs + shift >= hi_t {
                                        break;
                                    }
                                    let b = board[(x & ENT_MASK) as usize];
                                    count!(2);
                                    let qp = self.s.queue_pos.get_mut(b.pattern);
                                    if *qp == u16::MAX {
                                        queue.push(b.pattern);
                                        *qp = b.pos;
                                    } else if b.pos < *qp {
                                        *qp = b.pos;
                                    }
                                }
                            } else {
                                for &x in &deps[lo_i..] {
                                    if (x >> ENT_BITS) as Secs + shift >= hi_t {
                                        break;
                                    }
                                    let b = board[(x & ENT_MASK) as usize];
                                    if b.mode & modes == 0 {
                                        continue;
                                    }
                                    count!(2);
                                    let qp = self.s.queue_pos.get_mut(b.pattern);
                                    if *qp == u16::MAX {
                                        queue.push(b.pattern);
                                        *qp = b.pos;
                                    } else if b.pos < *qp {
                                        *qp = b.pos;
                                    }
                                }
                            }
                        } else if let Some(dbits) = days.day_bits[d] {
                            for &x in &deps[lo_i..] {
                                if (x >> ENT_BITS) as Secs + shift >= hi_t {
                                    break;
                                }
                                let b = board[(x & ENT_MASK) as usize];
                                if (!all_modes && b.mode & modes == 0)
                                    || (dbits[b.pattern as usize >> 6] >> (b.pattern & 63)) & 1 == 0
                                {
                                    continue;
                                }
                                count!(2);
                                let qp = self.s.queue_pos.get_mut(b.pattern);
                                if *qp == u16::MAX {
                                    queue.push(b.pattern);
                                    *qp = b.pos;
                                } else if b.pos < *qp {
                                    *qp = b.pos;
                                }
                            }
                        }
                        continue;
                    }
                }
                let b_off = sv.board_off as usize;
                let board = &stop_var_board[b_off..b_off + b_len];
                if exact {
                    if lv == done0 || lv == done1 {
                        continue;
                    }
                    if done0 == STOP_VAR_EMPTY {
                        done0 = lv;
                    } else {
                        done1 = lv;
                    }
                    count!(2, board.len());
                    if all_modes {
                        for &Boardable { pattern: p, pos, .. } in board {
                            let qp = self.s.queue_pos.get_mut(p);
                            if *qp == u16::MAX {
                                queue.push(p);
                                *qp = pos;
                            } else if pos < *qp {
                                *qp = pos;
                            }
                        }
                    } else {
                        for &Boardable { pattern: p, pos, mode } in board {
                            if mode & modes == 0 {
                                continue;
                            }
                            let qp = self.s.queue_pos.get_mut(p);
                            if *qp == u16::MAX {
                                queue.push(p);
                                *qp = pos;
                            } else if pos < *qp {
                                *qp = pos;
                            }
                        }
                    }
                } else if bound == INF {
                    if done0 == STOP_VAR_EMPTY {
                        done0 = lv;
                    } else {
                        done1 = lv;
                    }
                    count!(2, board.len());
                    for &Boardable { pattern: p, pos, mode } in board {
                        if (!all_modes && mode & modes == 0) || !days.pat_active_any(p) {
                            continue;
                        }
                        let qp = self.s.queue_pos.get_mut(p);
                        if *qp == u16::MAX {
                            queue.push(p);
                            *qp = pos;
                        } else if pos < *qp {
                            *qp = pos;
                        }
                    }
                } else if let Some(dbits) = days.day_bits[d] {
                    count!(2, board.len());
                    for &Boardable { pattern: p, pos, mode } in board {
                        if (!all_modes && mode & modes == 0)
                            || (dbits[p as usize >> 6] >> (p & 63)) & 1 == 0
                        {
                            continue;
                        }
                        let qp = self.s.queue_pos.get_mut(p);
                        if *qp == u16::MAX {
                            queue.push(p);
                            *qp = pos;
                        } else if pos < *qp {
                            *qp = pos;
                        }
                    }
                }
            }
        });
        timed!(15, for &p in &queue {
            let start = self.s.queue_pos.take_existing(p);
            self.scan_pattern(k, p, start as usize);
        });
        for &(st, slot) in &marked {
            self.s.sflags.and_assign(st, !F_MARKED);
            self.s.hot[slot as usize].sflags &= !F_MARKED;
        }
        queue.clear();
        self.s.queue = queue;
        debug_assert!(self.s.marked.is_empty());
        let mut marked = marked;
        marked.clear();
        self.s.marked = marked;
    }

    /// After the rides of round `k`: change times and footpaths from every
    /// stop whose `ride` label improved; marks the stops for round `k + 1`.
    fn transfers(&mut self, k: usize) {
        let improved = std::mem::take(&mut self.s.improved);
        let onward = k < self.rounds;
        let n_stops = self.s.n_stops;
        self.ready_stamp = self.next_stamp();
        let fp_slices = self.fp.map(|fp| (fp.off.as_slice(), fp.to.as_slice(), fp.var_m.as_slice(), fp.fix_s.as_slice()));
        let speed = self.speed;
        let max_walk = self.q.max_walk;
        for &(s, slot) in &improved {
            let si = slot as usize;
            self.s.hot[si].sflags &= !F_IMPROVED;
            if !onward {
                continue;
            }
            let ride = self.s.lab[si][k].ride;
            if self.rt.guar.has_stop(s) {
                self.guar_stop(k, s, slot, ride);
            }
            let a = ride + self.margin;
            if a.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(s, a, self.target_best[k + 1]) {
                continue;
            }
            let self_ready = if self.stop_change_secs.is_empty() {
                a
            } else {
                let min_ch = self.stop_change_secs.get(s as usize).copied().unwrap_or(0) as Secs;
                a.max(ride + min_ch)
            };
            let best = self.ready_star(k, slot);
            self.set_ready(k, s, slot, self_ready, s, best);
            if let Some((fp_off, fp_to, fp_var, fp_fix)) = fp_slices {
                for e in fp_off[s as usize] as usize..fp_off[s as usize + 1] as usize {
                    let to = fp_to[e];
                    if to == s || to as usize >= n_stops {
                        continue;
                    }
                    count!(9);
                    // Cannot improve even with a zero-length walk: skip the division.
                    let to_slot = self.s.stop_slot.get(to);
                    let best = if to_slot != NONE { self.ready_star(k, to_slot) } else { INF };
                    if a >= best {
                        continue;
                    }
                    let w = ceil_walk_secs(fp_var[e], fp_fix[e], speed);
                    if w > max_walk {
                        continue;
                    }
                    self.set_ready(k, to, to_slot, a + w, s, best);
                }
            }
        }
        let mut improved = improved;
        improved.clear();
        self.s.improved = improved;
    }

    fn rounds_from(&mut self, first: usize) {
        let mut k = first;
        while k <= self.rounds && !(self.s.marked.is_empty() && self.s.pend.is_empty()) {
            self.scan_round(k);
            timed!(16, self.transfers(k));
            k += 1;
        }
    }

    fn collect(&mut self, out: &mut Vec<Journey>) {
        for k in 0..=self.rounds {
            let s = std::mem::replace(&mut self.hits[k], NONE);
            if s != NONE {
                if let Some(j) = self.build(k, s) {
                    out.push(j);
                }
            }
        }
    }

    fn run_access(&mut self, out: &mut Vec<Journey>) {
        let q = self.q;
        let window = q.window.max(0);
        let n_stops = self.s.n_stops;
        self.s.acc_stops.clear();
        // Each entry is `(stop, slot, walk + late, late)`: `walk + late` is what a departure
        // there is compared and reported with (`Query::access_late`); the walk alone says which
        // departures can be caught, and when the traveller can be at the stop.
        for (n, &(s, secs)) in q.access.iter().enumerate() {
            if (s as usize) < n_stops && secs >= 0 {
                let h = q.access_late.get(n).copied().unwrap_or(0).clamp(0, DAY);
                let total = secs.saturating_add(h);
                let mut slot = self.s.stop_slot.get(s);
                if slot != NONE && self.s.hot[slot as usize].sflags & F_ACCESS != 0 {
                    if let Some(entry) = self.s.acc_stops.iter_mut().find(|x| x.0 == s) {
                        if total < entry.2 {
                            entry.2 = total;
                            entry.3 = h;
                        }
                    }
                } else {
                    if slot == NONE {
                        slot = self.s.alloc_slot(s);
                    }
                    self.s.hot[slot as usize].sflags |= F_ACCESS;
                    self.s.sflags.or_assign(s, F_ACCESS);
                    self.s.acc_stops.push((s, slot, total, h));
                }
            }
        }

        // Seeds: the departures from access stops that a journey can start with.
        let mut seeds = std::mem::take(&mut self.s.seeds);
        #[cfg(feature = "stats")]
        let t_seeds = std::time::Instant::now();
        for n in 0..self.s.acc_stops.len() {
            let (s, _, a, late) = self.s.acc_stops[n];
            let r0 = q.from.saturating_add(a - late);
            for &Boardable { pattern: p, pos, mode } in self.days.ix.static_boardable(s) {
                if mode & q.modes == 0 || !self.days.pat_active_any(p) {
                    continue;
                }
                let i = pos as usize;
                let mut h = self.days.pat(p);
                if window == 0 {
                    let mut next = self.earliest(&mut h, p, i, r0, INF);
                    let mut tries = 0;
                    while let Some(c) = next {
                        let dep = c.dep(self.times, i);
                        seeds.push(Seed { tau: dep - a, trip: c.trip, pos, day: c.day });
                        // See `ride_alternatives`.
                        tries += 1;
                        next = if tries < 5 && Self::skips_after(&c, i) { self.next_after(&mut h, p, i, &c, INF) } else { None };
                    }
                    // The earliest trip does not stand for a later one a guaranteed connection names (`scan_guar_trips`).
                    let rt: &'a Router = self.rt;
                    for &t in rt.guar.trips.get(&p).map_or(&[][..], |v| &v[..]) {
                        for day in -1i8..=1 {
                            if !self.tt.trip_active(t, q.date + day as Date) {
                                continue;
                            }
                            let c = self.inst(t, day, pos);
                            let dep = c.dep(self.times, i);
                            if dep >= r0 && !c.skipped(i) {
                                seeds.push(Seed { tau: dep - a, trip: t, pos, day });
                            }
                        }
                    }
                } else {
                    self.trips_in(&mut h, p, i, r0, r0.saturating_add(window), |trip, day, dep| seeds.push(Seed { tau: dep - a, trip, pos, day }));
                }
            }
        }

        #[cfg(feature = "stats")]
        stats::add(12, t_seeds.elapsed().as_nanos() as u64);
        if window == 0 {
            for i in 0..self.s.acc_stops.len() {
                let (_, slot, a, late) = self.s.acc_stops[i];
                // (not for a stop the traveller would rather not walk to: see the range iterations below)
                self.s.lab[slot as usize][0].ready = if late > 0 { INF } else { q.from + a };
            }
            count!(0);
            count!(1, seeds.len());
            self.ride_stamp = self.next_stamp();
            for sd in &seeds {
                let mut cur = self.inst(sd.trip, sd.day, sd.pos);
                self.ride(1, &mut cur, sd.pos as usize);
            }
            self.transfers(1);
            self.rounds_from(2);
            self.collect(out);
        } else {
            // Latest departure first; labels persist, so every later iteration
            // only explores what leaving earlier improves.
            seeds.sort_unstable_by(|a, b| b.tau.cmp(&a.tau).then(a.trip.cmp(&b.trip)).then(a.pos.cmp(&b.pos)));
            let mut i = 0;
            count!(1, seeds.len());
            while i < seeds.len() {
                count!(0);
                let tau = seeds[i].tau;
                // When the traveller of this iteration can be at each access stop by walking there: a ride or a
                // change that reaches the stop later is dropped for the journey that walks there and boards the same
                // vehicle (`walkable`, `set_ready`). Never before `q.from` (`tau` is before it in the iterations of
                // the first departures of a stop with `access_late`). And not at all at a stop with `access_late`:
                // the journey that walks there is another offer, not the same one made better. It is found by its
                // own seed and compared as it is counted; and where its seed lies past the window, the journey
                // through the stop must not go for one that is not in the answer.
                for n in 0..self.s.acc_stops.len() {
                    let (_, slot, a, late) = self.s.acc_stops[n];
                    self.s.lab[slot as usize][0].ready = if late > 0 { INF } else { tau.max(q.from) + a };
                }
                self.ride_stamp = self.next_stamp();
                timed!(13, while i < seeds.len() && seeds[i].tau == tau {
                    let sd = seeds[i];
                    let mut cur = self.inst(sd.trip, sd.day, sd.pos);
                    self.ride(1, &mut cur, sd.pos as usize);
                    i += 1;
                });
                timed!(16, self.transfers(1));
                self.rounds_from(2);
                timed!(17, self.collect(out));
            }
        }
        seeds.clear();
        self.s.seeds = seeds;
    }

    fn run_onboard(&mut self, ob: Onboard, out: &mut Vec<Journey>) {
        let tt = self.tt;
        let day = ob.date - self.q.date;
        if ob.trip as usize >= tt.trips.len() || day.abs() > MAX_DAY as i32 {
            return;
        }
        let pat = &tt.patterns[tt.trips[ob.trip as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        if ob.next_pos as usize >= n {
            return;
        }
        let mut cur = self.inst(ob.trip, day as i8, ob.next_pos);
        cur.onboard = true;
        self.ride_stamp = self.next_stamp();
        let guar = self.rt.guar.has_pat(tt.trips[ob.trip as usize].pattern);
        for i in ob.next_pos as usize..n {
            if tt.pattern_flags[off + i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(&tt.times, i).max(self.q.from);
                let st = tt.pattern_stops[off + i];
                let slot = self.s.stop_slot.get(st);
                self.arrive(0, st, slot, a, &mut cur, i);
                if guar {
                    self.guar_at(0, &mut cur, i, st, a);
                }
            }
        }
        self.follow(0, &mut cur);
        self.transfers(0);
        self.rounds_from(1);
        self.collect(out);
    }

    /// Follow the parent pointers back from the `k`-ride arrival at egress stop `stop`.
    fn build(&self, k: usize, stop: StopIdx) -> Option<Journey> {
        let tt = self.tt;
        let s = &*self.s;
        let q = self.q;
        let onboard_mode = q.onboard.is_some();
        let mut legs: Vec<Leg> = Vec::with_capacity(2 * k + 3);
        let egr_slot = s.stop_slot.get(stop);
        if egr_slot == NONE {
            return None;
        }
        let a = s.lab[egr_slot as usize][k].ride;
        let arr = a + s.egress[egr_slot as usize];
        legs.push(Leg::Egress { from: stop, dep: a, arr });
        let mut k = k;
        let mut rec_i = s.par[egr_slot as usize].board[k];
        let mut to_pos = s.par[egr_slot as usize].pos[k] as usize;
        let dep;
        loop {
            let mut rec = *s.boards.get(rec_i as usize)?;
            let (first_dep, board_stop);
            loop {
                let c = self.inst(rec.trip, rec.day, rec.pos);
                let pat = &tt.patterns[tt.trips[rec.trip as usize].pattern as usize];
                let (r_dep, r_arr) = if rec.onboard {
                    (q.from, c.arr(&tt.times, to_pos).max(q.from))
                } else {
                    (c.dep(&tt.times, rec.pos as usize), c.arr(&tt.times, to_pos))
                };
                legs.push(Leg::Ride {
                    trip: rec.trip,
                    date: q.date + rec.day as Date,
                    from_pos: rec.pos,
                    to_pos: to_pos as u16,
                    dep: r_dep,
                    arr: r_arr,
                    stay_seated: rec.prev != NONE,
                    onboard: rec.onboard,
                });
                if rec.prev == NONE {
                    first_dep = r_dep;
                    board_stop = tt.pattern_stops[pat.stops_off as usize + rec.pos as usize];
                    break;
                }
                rec = *s.boards.get(rec.prev as usize)?;
                to_pos = tt.patterns[tt.trips[rec.trip as usize].pattern as usize].n_stops as usize - 1;
            }
            if rec.onboard {
                dep = q.from;
                break;
            }
            if k == 0 {
                return None;
            }
            if rec.via != NONE {
                // Boarded by a guaranteed connection: back to the ride it was made from.
                let l = *s.links.get(rec.via as usize)?;
                let a = *s.boards.get(l.rec as usize)?;
                let c = self.inst(a.trip, a.day, a.pos);
                let t_dep = if a.onboard { c.arr(&tt.times, l.pos as usize).max(q.from) } else { c.arr(&tt.times, l.pos as usize) };
                legs.push(Leg::Transfer { from: l.from, to: board_stop, dep: t_dep, arr: t_dep + l.walk, var_m: l.var_m, fix_s: l.fix_s, guaranteed: true });
                k -= 1;
                rec_i = l.rec;
                to_pos = l.pos as usize;
                continue;
            }
            if k == 1 && !onboard_mode {
                let acc = s.acc_stops.iter().find(|x| x.0 == board_stop)?.2;
                dep = first_dep - acc;
                legs.push(Leg::Access { to: board_stop, dep, arr: first_dep });
                break;
            }
            k -= 1;
            let b_slot = s.stop_slot.get(board_stop);
            if b_slot == NONE {
                return None;
            }
            let from = s.par[b_slot as usize].from[k];
            if from == NONE {
                return None;
            }
            let from_slot = s.stop_slot.get(from);
            if from_slot == NONE {
                return None;
            }
            let t_dep = s.lab[from_slot as usize][k].ride;
            // (a row from stop to stop is what `transfers` took wherever there is one: `guar_stop`)
            let guaranteed = self.rt.guar.has_stop(from) && tt.guarantees_from(from).iter().any(|g| g.from_scope == GuaranteeScope::Stop && g.to_scope == GuaranteeScope::Stop && g.to_stop == board_stop);
            let (var_m, fix_s, walk) = if from == board_stop {
                let fix = if guaranteed { 0 } else { tt.stop_change_secs(from).saturating_sub(self.margin.min(u16::MAX as Secs) as u16) };
                (0, fix, fix as Secs)
            } else {
                let (v, f) = self.fp?.get(from, board_stop)?;
                (v, f, walk_secs(v as f32, f as f32, self.speed).ceil() as Secs)
            };
            legs.push(Leg::Transfer { from, to: board_stop, dep: t_dep, arr: t_dep + walk, var_m, fix_s, guaranteed });
            rec_i = s.par[from_slot as usize].board[k];
            to_pos = s.par[from_slot as usize].pos[k] as usize;
        }
        legs.reverse();
        let rides = legs.iter().filter(|l| matches!(l, Leg::Ride { stay_seated: false, .. })).count();
        Some(Journey { dep, arr, transfers: rides.saturating_sub(1) as u8, legs })
    }
}

/// Sort by departure and drop journeys dominated in (departure, arrival, transfers).
fn finalize(mut v: Vec<Journey>) -> Vec<Journey> {
    v.sort_by(|a, b| a.dep.cmp(&b.dep).then(a.arr.cmp(&b.arr)).then(a.transfers.cmp(&b.transfers)));
    let n = v.len();
    let mut keep = vec![true; n];
    for i in 0..n {
        for j in 0..n {
            if i == j || !keep[j] {
                continue;
            }
            let (a, b) = (&v[i], &v[j]);
            let no_worse = b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers;
            let better = b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers;
            if no_worse && (better || j < i) {
                keep[i] = false;
                break;
            }
        }
    }
    let mut it = keep.into_iter();
    v.retain(|_| it.next().unwrap());
    v
}

#[cfg(test)]
mod tests {
    use super::ceil_walk_secs;
    use kante_core::time::Secs;
    use kante_core::walk_secs;

    #[test]
    fn ceil_walk_secs_matches_libm_ceilf() {
        for &speed in &[0.06_f32, 0.5, 0.8, 1.0, 1.3, 1.4, 1.6, 2.0, 2.5] {
            for var_m in [0u16, 1, 2, 3, 7, 13, 100, 399, 400, 1300, 5000, 32767, 65535] {
                for fix_s in [0u16, 1, 3, 18, 50, 120, 65535] {
                    let expected = walk_secs(var_m as f32, fix_s as f32, speed).ceil() as Secs;
                    assert_eq!(ceil_walk_secs(var_m, fix_s, speed), expected, "speed={speed} var_m={var_m} fix_s={fix_s}");
                }
            }
        }
    }
}
