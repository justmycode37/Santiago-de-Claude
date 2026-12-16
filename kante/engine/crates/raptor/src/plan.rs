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
//! Regions keeping inland rides for their own feeds (`Region::inland`) mark patterns with `PATTERN_INLAND`
//! and tag calls with `inland_of`. A seated ride (across stay-seated continuations) boarding and alighting
//! with the same code is forbidden if any trip it rides is foreign (`Cur::code`, `Cur::foreign`, `follow`).
//! Unmarked patterns run `scan_pattern`/`ride`; marked patterns run `scan_inland`, holding one earliest
//! vehicle per distinct boarding code (a later vehicle replaces only later/equal ones whose alighting set
//! it subsumes). Stop labels carry no code, so inter-iteration and lower bounds stay valid.
//!
//! # Guaranteed connections
//!
//! `transfers.txt` type 1 (`Timetable::guarantees`): vehicle B waits for A (no margin/change time; trip-to-trip
//! needs no walk, else footpath walk; live B dep >= A arr + walk). Stop-to-stop rows relax `ready` in
//! `transfers` (`guar_stop`); Trip/Line-scoped rows are collected whenever A passes the stop (`guar_at`,
//! `scan_guar_trips`) into `Scratch::pend` and boarded at the start of round `k + 1` (`ride_guarantees`),
//! linked via `Board::via`/`Link` and deduplicated by `(trip, day, pos)` across iterations (`guar_done`).
//! Lower bounds add 0-weight edges for trip-to-trip rows; others are covered by footpath edges.

use crate::days::{DaySet, PatDays, ENT_BITS, ENT_MASK, MAX_DAY, MIN_SD_BOARD_LEN, STOP_VAR_EMPTY};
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

/// Bit-exact inline `walk_secs(var_m, fix_s, speed).ceil() as Secs` (`u16` costs, `speed > 0.05` => `< 2^21 << 2^23`),
/// avoiding a `libm` `ceilf` PLT call on every relaxed footpath.
#[inline(always)]
pub(crate) fn ceil_walk_secs(var_m: u16, fix_s: u16, speed: f32) -> Secs {
    let v = walk_secs(var_m as f32, fix_s as f32, speed);
    let vi = v as Secs;
    vi + ((vi as f32) < v) as Secs
}

const F_IMPROVED: u8 = 1; const F_MARKED: u8 = 2; const F_EGRESS: u8 = 4; const F_ACCESS: u8 = 8; const F_SLOT: u8 = 16;

/// Query-anchored flat window `[win_base .. win_base + win.len())` with 4 kB paged fallback (constant in network size `k`).
/// When `SENTINEL` is true, slot 0 is a read-only default page (`dir[p] == 0`); else unmapped uses `NONE`.
#[derive(Default)]
pub(crate) struct Paged<T: Copy, const PAGE_BITS: u32, const WIN: usize, const KEEP: usize, const SENTINEL: bool> {
    win_base: usize, win: Vec<T>, dir: Vec<u32>, mapped: Vec<u32>, pool: Vec<T>,
}

impl<T: Copy, const PAGE_BITS: u32, const WIN: usize, const KEEP: usize, const SENTINEL: bool> Paged<T, PAGE_BITS, WIN, KEEP, SENTINEL> {
    const PAGE: usize = 1 << PAGE_BITS;
    const MASK: usize = Self::PAGE - 1;
    const UNMAPPED: u32 = if SENTINEL { 0 } else { NONE };

    pub(crate) fn ensure(&mut self, n: usize, anchor: usize, init: T) -> bool {
        let (want_win, pages, mut reset) = (n.min(WIN), n.div_ceil(Self::PAGE).max(1), false);
        if self.win.len() != want_win { self.win = vec![init; want_win]; reset = true; }
        self.win_base = if n <= WIN { 0 } else { anchor & !(WIN - 1) };
        if SENTINEL && self.pool.len() < Self::PAGE { self.pool.resize(Self::PAGE, init); reset = true; }
        if self.dir.len() != pages { self.mapped.clear(); self.dir = vec![Self::UNMAPPED; pages]; reset = true; }
        reset
    }
    #[inline(always)] fn pool_idx(&self, i: u32) -> usize {
        let idx = i as usize; debug_assert!((idx >> PAGE_BITS) < self.dir.len());
        (unsafe { *self.dir.get_unchecked(idx >> PAGE_BITS) } as usize) | (idx & Self::MASK)
    }
    #[inline(always)] pub(crate) fn get(&self, i: u32) -> T {
        debug_assert!(SENTINEL); let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() { unsafe { *self.win.get_unchecked(rel) } } else { self.get_paged(i) }
    }
    #[inline] fn get_paged(&self, i: u32) -> T { unsafe { *self.pool.get_unchecked(self.pool_idx(i)) } }
    #[inline(always)] pub(crate) fn get_mut(&mut self, i: u32, init: T) -> &mut T {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() { unsafe { self.win.get_unchecked_mut(rel) } } else { self.get_mut_paged(i, init) }
    }
    #[inline] fn get_mut_paged(&mut self, i: u32, init: T) -> &mut T {
        let (idx, p) = (i as usize, i as usize >> PAGE_BITS); debug_assert!(p < self.dir.len());
        let mut base = unsafe { *self.dir.get_unchecked(p) };
        if base == Self::UNMAPPED { base = self.alloc_page(p, init); }
        unsafe { self.pool.get_unchecked_mut((base as usize) | (idx & Self::MASK)) }
    }
    #[inline(always)] pub(crate) fn get_existing_mut(&mut self, i: u32) -> &mut T {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() { unsafe { self.win.get_unchecked_mut(rel) } } else { self.get_existing_mut_paged(i) }
    }
    #[inline] fn get_existing_mut_paged(&mut self, i: u32) -> &mut T {
        let slot = self.pool_idx(i); debug_assert!(slot >> PAGE_BITS != Self::UNMAPPED as usize >> PAGE_BITS);
        unsafe { self.pool.get_unchecked_mut(slot) }
    }
    #[cold] #[inline(never)] fn alloc_page(&mut self, p: usize, init: T) -> u32 {
        let slot = self.mapped.len() + SENTINEL as usize;
        let need = (slot + 1) << PAGE_BITS;
        if self.pool.len() < need { self.pool.resize(need, init); }
        let base = (slot << PAGE_BITS) as u32;
        self.dir[p] = base; self.mapped.push(p as u32); base
    }
    pub(crate) fn trim(&mut self) {
        if self.mapped.len() > KEEP {
            for &p in &self.mapped { self.dir[p as usize] = Self::UNMAPPED; }
            self.mapped.clear(); self.pool.truncate((KEEP + SENTINEL as usize) << PAGE_BITS); self.pool.shrink_to_fit();
        }
    }
    pub(crate) fn fill(&mut self, v: T) { self.win.fill(v); self.pool.fill(v); }
    pub(crate) fn heap_bytes(&self) -> usize { (self.win.capacity() + self.pool.capacity()) * std::mem::size_of::<T>() + (self.dir.capacity() + self.mapped.capacity()) * 4 }
}

/// Paged arrays with query-anchored 128k flat windows (constant in `k`): stop flags, stop->slot, pattern->queue_pos.
type StopFlags = Paged<u8, 12, { 1 << 17 }, 64, true>;
type StopSlots = Paged<u32, 10, { 1 << 17 }, 256, true>;
type PatPos = Paged<u16, 11, { 1 << 17 }, 256, false>;

/// Retained dense slot/board caps between back-to-back queries (avoids glibc `munmap` thrash; `Pool::trim` drops idle scratch to 0).
const MAX_KEEP_SLOTS: usize = 32_768;
const MAX_KEEP_BOARDS: usize = 131_072;

#[derive(Clone, Copy)]
struct SlotHot { star_ride: Star, star_ready: Star, bound: Secs, sflags: u8 }
const EMPTY_HOT: SlotHot = SlotHot { star_ride: Star { v: INF, stamp: 0 }, star_ready: Star { v: INF, stamp: 0 }, bound: INF, sflags: 0 };

#[derive(Clone, Copy)]
struct SlotPar { board: [u32; R], from: [StopIdx; R], pos: [u16; R] }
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

/// Guaranteed connection (`Timetable::guarantees[g]`) made in round `k`, boarded at start of round `k + 1`.
#[derive(Clone, Copy)]
struct Pend { g: u32, rec: u32, arr: Secs, pos: u16 }

/// Ride A reached via a guaranteed connection (`Board::via` -> A's board record, stop/pos, and walk to B).
#[derive(Clone, Copy)]
struct Link { rec: u32, from: StopIdx, walk: Secs, pos: u16, var_m: u16, fix_s: u16 }

/// Where guaranteed connections start (built with [`Router`]): bitsets per pattern/stop + Trip-scoped trips per pattern.
#[derive(Default)]
pub(crate) struct GuarIndex { pat: Box<[u64]>, trips: FxHashMap<PatternIdx, Box<[TripIdx]>>, stop: Box<[u64]>, from_stop: Box<[u64]> }

impl GuarIndex {
    pub(crate) fn build(tt: &Timetable) -> GuarIndex {
        if tt.guarantees.is_empty() { return GuarIndex::default(); }
        let set = |b: &mut [u64], i: u32| b[i as usize >> 6] |= 1 << (i & 63);
        let (mut pat, mut stop, mut from_stop) = (vec![0u64; tt.patterns.len().div_ceil(64)], vec![0u64; tt.stops.len().div_ceil(64)], vec![0u64; tt.stops.len().div_ceil(64)]);
        let (mut lines, mut trips) = (rustc_hash::FxHashSet::default(), FxHashMap::<PatternIdx, Vec<TripIdx>>::default());
        for g in tt.guarantees.iter() {
            match g.from_scope {
                GuaranteeScope::Stop => set(&mut stop, g.from_stop),
                GuaranteeScope::Line => { set(&mut from_stop, g.from_stop); lines.insert(g.from); }
                GuaranteeScope::Trip => { let p = tt.trips[g.from as usize].pattern; set(&mut from_stop, g.from_stop); set(&mut pat, p); trips.entry(p).or_default().push(g.from); }
            }
        }
        for (p, pt) in tt.patterns.iter().enumerate() { if lines.contains(&pt.line) { set(&mut pat, p as u32); } }
        let trips = trips.into_iter().map(|(p, mut v)| { v.sort_unstable(); v.dedup(); (p, v.into_boxed_slice()) }).collect();
        GuarIndex { pat: pat.into(), trips, stop: stop.into(), from_stop: from_stop.into() }
    }
    #[inline(always)] fn bit(b: &[u64], i: u32) -> bool { b.get(i as usize >> 6).is_some_and(|w| w >> (i & 63) & 1 != 0) }
    #[inline] fn has_pat(&self, p: PatternIdx) -> bool { Self::bit(&self.pat, p) }
    #[inline] fn has_stop(&self, s: StopIdx) -> bool { Self::bit(&self.stop, s) }
    #[inline] fn has_from_stop(&self, s: StopIdx) -> bool { Self::bit(&self.from_stop, s) }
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
    stop_slot: StopSlots,
    /// L1/L2-resident paged per-stop flags (`F_MARKED | F_ACCESS | F_SLOT`; 68 kB for CH).
    sflags: StopFlags,
    /// Dense per-touched-stop arrays, indexed by slot (`0 .. touched.len()`).
    hot: Vec<SlotHot>,
    lab: Vec<[Label; R]>,
    par: Vec<SlotPar>,
    /// Phase counter for the `Star` caches (never 0 once running).
    stamp: u32,
    /// Egress walking seconds for the egress stops, which occupy slots `0 .. egress.len()`.
    egress: Vec<Secs>,
    /// Paged `PatternIdx -> earliest marked stop position` (`u16::MAX` when not queued).
    queue_pos: PatPos,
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
    /// Inland-numbered continuation dedup `(trip, day, code, foreign) -> lowest round`.
    cont_inland: FxHashMap<(TripIdx, i8, u8, bool), u8>,
    /// Pending guaranteed connections, `Board::via` links, and `(trip, day, pos) -> lowest round` dedup.
    pend: Vec<Pend>, links: Vec<Link>, guar_done: FxHashMap<(TripIdx, i8, u16), u8>,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_PLAN }>,
}

impl Scratch {
    fn ensure(&mut self, n_stops: usize, n_patterns: usize, anchor_stop: usize, anchor_pat: usize) {
        (self.n_stops, self.n_patterns) = (n_stops, n_patterns);
        self.stop_slot.ensure(n_stops, anchor_stop, NONE);
        self.sflags.ensure(n_stops, anchor_stop, 0);
        self.queue_pos.ensure(n_patterns, anchor_pat, u16::MAX);
    }

    #[inline] fn alloc_slot(&mut self, stop: StopIdx) -> u32 {
        let id = self.touched.len() as u32;
        self.touched.push(stop); *self.stop_slot.get_mut(stop, NONE) = id; *self.sflags.get_mut(stop, 0) |= F_SLOT;
        let idx = id as usize;
        if idx >= self.hot.len() { self.grow_slots(idx + 1); }
        (self.hot[idx], self.lab[idx]) = (EMPTY_HOT, [NO_LABEL; R]);
        id
    }
    #[cold] #[inline(never)] fn grow_slots(&mut self, need: usize) {
        let n = need.next_power_of_two().max(1024);
        self.hot.resize(n, EMPTY_HOT); self.lab.resize(n, [NO_LABEL; R]); self.par.resize(n, NO_PAR);
    }

    fn heap_bytes(&self) -> usize {
        use std::mem::size_of;
        self.stop_slot.heap_bytes() + self.sflags.heap_bytes() + self.queue_pos.heap_bytes()
            + self.hot.capacity() * size_of::<SlotHot>() + self.lab.capacity() * size_of::<[Label; R]>() + self.par.capacity() * size_of::<SlotPar>()
            + (self.egress.capacity() + self.touched.capacity() + self.queue.capacity()) * 4 + (self.marked.capacity() + self.improved.capacity()) * 8
            + self.acc_stops.capacity() * size_of::<(StopIdx, u32, Secs, Secs)>() + self.boards.capacity() * size_of::<Board>()
            + self.seeds.capacity() * size_of::<Seed>() + self.pend.capacity() * size_of::<Pend>() + self.links.capacity() * size_of::<Link>()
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
    /// Inland code boarded with (0 = none/onboard), whether any ridden trip is foreign to `code`, and `Board::via`.
    code: u8, foreign: bool, via: u32,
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
            Some(l) if self.onboard => l.is_stop_skipped(i),
            Some(l) => l.is_skipped(i),
            None => false,
        }
    }
}

/// Stack-backed active rides in `scan_inland`/`scan_guar_trips` (at most 16 distinct 4-bit inland codes).
struct OnBuf<'a> { buf: [std::mem::MaybeUninit<Cur<'a>>; 16], len: usize }

impl<'a> OnBuf<'a> {
    #[inline] fn new() -> Self { Self { buf: [const { std::mem::MaybeUninit::uninit() }; 16], len: 0 } }
    #[inline] fn clear(&mut self) { self.len = 0; }
    #[inline] fn as_slice(&self) -> &[Cur<'a>] { unsafe { std::slice::from_raw_parts(self.buf.as_ptr().cast(), self.len) } }
    #[inline] fn as_mut_slice(&mut self) -> &mut [Cur<'a>] { unsafe { std::slice::from_raw_parts_mut(self.buf.as_mut_ptr().cast(), self.len) } }
    #[inline] fn push(&mut self, c: Cur<'a>) { assert!(self.len < 16); self.buf[self.len].write(c); self.len += 1; }
    #[inline] fn insert(&mut self, idx: usize, c: Cur<'a>) {
        assert!(idx <= self.len && self.len < 16);
        for j in (idx..self.len).rev() { self.buf[j + 1] = self.buf[j]; }
        self.buf[idx].write(c); self.len += 1;
    }
    #[inline] fn remove(&mut self, idx: usize) -> Cur<'a> {
        assert!(idx < self.len); let out = unsafe { self.buf[idx].assume_init_read() }; self.len -= 1;
        for j in idx..self.len { self.buf[j] = self.buf[j + 1]; } out
    }
    #[inline] fn retain(&mut self, mut f: impl FnMut(&Cur<'a>) -> bool) {
        let mut w = 0;
        for r in 0..self.len { let c = unsafe { self.buf[r].assume_init_read() }; if f(&c) { self.buf[w].write(c); w += 1; } }
        self.len = w;
    }
}

struct Engine<'a> {
    rt: &'a Router,
    tt: &'a Timetable,
    /// Pre-dereferenced mapped slices from `Timetable` for branch-free hot-path reads.
    patterns: &'a [Pattern], pattern_stops: &'a [StopIdx], pattern_flags: &'a [u8],
    times: &'a [Secs], trips: &'a [Trip], trip_times: &'a [TripTimes], stop_change_secs: &'a [u16],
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
    let anchor_stop = q.access.first().or_else(|| q.egress.first()).map_or(0, |&(st, _)| st as usize);
    let anchor_pat = if anchor_stop < tt.stops.len() { days.ix.static_boardable(anchor_stop as StopIdx).first().map_or(0, |b| b.pattern as usize) } else { 0 };
    s.ensure(tt.stops.len(), tt.patterns.len(), anchor_stop, anchor_pat);
    let fp = (q.footpaths.off.len() == tt.stops.len() + 1).then_some(q.footpaths);
    let speed = if q.walk_speed.is_finite() && q.walk_speed > 0.05 { q.walk_speed } else { kante_core::DEFAULT_SPEED_MPS };
    // Without live data on any date the search can touch (continuations and
    // on-board starts reach ±3 days), plan as without live data.
    let live = q.live.filter(|l| (-(MAX_DAY as i32)..=MAX_DAY as i32).any(|d| l.delay_bounds(q.date.saturating_add(d)).any()));
    let bounds = live.map_or([DelayBounds::NONE; 3], |l| [0, 1, 2].map(|d| l.delay_bounds(q.date + d - 1).fit(tt.patterns.len(), tt.stops.len())));
    let mut e = Engine {
        rt, tt, days, q, live, bounds, fp, s, speed,
        patterns: tt.patterns.as_slice(), pattern_stops: tt.pattern_stops.as_slice(), pattern_flags: tt.pattern_flags.as_slice(),
        times: tt.times.as_slice(), trips: tt.trips.as_slice(), trip_times: tt.trip_times.as_slice(), stop_change_secs: tt.stop_change_secs.as_slice(),
        max_delay: live.map_or(0, |l| l.max_delay().max(0)),
        // The ride the traveller is already on is round 0 and counts as a ride.
        rounds: (q.max_transfers as usize + q.onboard.is_none() as usize).min(MAX_RIDES),
        margin: q.transfer_margin.max(0),
        min_egress: INF,
        lb: crate::lower_bounds::TargetBounds::new(rt, q, live, fp, speed),
        // Arriving exactly at `max_arr` is still accepted: candidates must beat `target_best`.
        target_best: [q.max_arr.map_or(INF, |m| m.saturating_add(1)); R],
        hits: [NONE; R], ride_stamp: 0, ready_stamp: 0,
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
                } else { self.s.egress[slot as usize] = self.s.egress[slot as usize].min(secs); }
                self.min_egress = self.min_egress.min(secs);
            }
        }
        self.min_egress != INF
    }

    fn reset(&mut self) {
        let s = &mut *self.s;
        for &st in &s.touched { *s.stop_slot.get_existing_mut(st) = NONE; *s.sflags.get_existing_mut(st) = 0; }
        s.touched.clear();
        s.stop_slot.trim(); s.sflags.trim(); s.queue_pos.trim();
        if s.hot.len() > MAX_KEEP_SLOTS {
            s.hot.truncate(MAX_KEEP_SLOTS); s.hot.shrink_to_fit(); s.lab.truncate(MAX_KEEP_SLOTS); s.lab.shrink_to_fit(); s.par.truncate(MAX_KEEP_SLOTS); s.par.shrink_to_fit();
        }
        s.egress.clear(); s.acc_stops.clear(); s.marked.clear(); s.improved.clear(); s.boards.clear(); s.seeds.clear();
        s.cont_done.clear(); s.cont_inland.clear(); s.pend.clear(); s.links.clear(); s.guar_done.clear();
        if s.touched.capacity() > MAX_KEEP_SLOTS * 2 { s.touched.shrink_to(MAX_KEEP_SLOTS); }
        if s.boards.capacity() > MAX_KEEP_BOARDS { s.boards.shrink_to(MAX_KEEP_BOARDS); }
        if s.cont_done.capacity() > 4096 { s.cont_done.shrink_to(1024); }
        s.kept.set(s.heap_bytes());
    }

    /// Trip instance `trip` on `q.date + day`, boarded at `pos`.
    fn inst(&self, trip: TripIdx, day: i8, pos: u16) -> Cur<'a> {
        let TripTimes { off, start } = self.trip_times[trip as usize];
        let shift = self.days.shift(day as i32);
        let live = self.live.and_then(|l| l.trip(self.q.date + day as Date, trip));
        Cur { base: off as usize, shift, t0: start + shift, live, trip, rec: NONE, prev: NONE, slot: NONE, pos, day, onboard: false, code: 0, foreign: false, via: NONE }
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

    /// Earliest (live) departure of pattern `p` at position `i` in `[t, before)` over the three service dates.
    #[inline] fn earliest(&self, h: &mut PatDays, p: PatternIdx, i: usize, t: Secs, before: Secs) -> Option<Cur<'a>> { self.earliest_from(h, p, i, t, before, None) }

    /// Next vehicle after `c` at position `i` before `before`, ordered by `(live_dep, service_date, col_slot)`.
    #[inline]
    fn next_after(&self, h: &mut PatDays, p: PatternIdx, i: usize, c: &Cur<'a>, before: Secs) -> Option<Cur<'a>> {
        let dep = c.dep(self.times, i);
        self.earliest_from(h, p, i, dep, before, Some((dep, (c.day + 1) as usize, c.slot as usize)))
    }

    /// [`Self::earliest`]; with `after`, only vehicles strictly after `(dep, service_date, col_slot)`.
    fn earliest_from(&self, h: &mut PatDays, p: PatternIdx, i: usize, t: Secs, before: Secs, after: Option<(Secs, usize, usize)>) -> Option<Cur<'a>> {
        count!(5);
        let later = |dep: Secs, d: usize, j: usize| after.is_none_or(|a| (dep, d, j) > a);
        let (pmin, pmax) = (h.min, h.max);
        let (backs, live) = match self.live {
            None => ([None; 3], None),
            Some(lv) => { let b = [0, 1, 2].map(|d| self.pat_back(d, p)); (b, (b != [None; 3]).then_some(lv)) }
        };
        let (mut best_dep, mut best) = (before, None);
        let sched_day = |h: &mut PatDays, d: usize, shift: Secs, best_dep: &mut Secs, best: &mut Option<(TripIdx, usize, usize, Option<&'a TripLive>)>| -> bool {
            let ((col, trips, exact), date) = (self.days.column(h, d, i), self.q.date + d as Date - 1);
            let mut j = col.partition_point(|&x| x < (t as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs);
            while j < col.len() && col[j] + shift < *best_dep && (!later(col[j] + shift, d, j) || (!exact && !self.tt.trip_active(trips[j], date))) { j += 1; }
            if j < col.len() { let dep = col[j] + shift; if dep < *best_dep { *best_dep = dep; *best = Some((trips[j], d, j, None)); } return true; }
            false
        };
        match live {
            None => {
                // Plain binary search in the day's departure column. Service dates follow each other in time
                // unless the pattern runs round the clock, so the first hit is normally the answer.
                let wraps = h.wraps();
                for d in 0..3usize {
                    let shift = self.days.shift(d as i32 - 1);
                    if pmax + shift < t { continue; }
                    if pmin + shift >= best_dep { break; }
                    if sched_day(h, d, shift, &mut best_dep, &mut best) && !wraps { break; }
                }
            }
            Some(lv) => {
                for (d, &back_opt) in backs.iter().enumerate() {
                    let (shift, date) = (self.days.shift(d as i32 - 1), self.q.date + d as Date - 1);
                    let Some(back) = back_opt else {
                        // No live trip on this date: the first scheduled one at or after `t`.
                        if pmax + shift >= t && pmin + shift < best_dep { sched_day(h, d, shift, &mut best_dep, &mut best); }
                        continue;
                    };
                    // Delays can reorder trips: start `back` earlier and compare live times until no later-scheduled trip can win.
                    let lo = t.saturating_sub(back);
                    if pmax + shift < lo { continue; }
                    if pmin + shift >= best_dep.saturating_add(EARLY_SLACK) { break; }
                    let (col, trips, exact) = self.days.column(h, d, i);
                    for j in col.partition_point(|&x| x < (lo as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs)..col.len() {
                        let sd = col[j] + shift;
                        if sd >= best_dep.saturating_add(EARLY_SLACK) { break; }
                        if !exact && !self.tt.trip_active(trips[j], date) { continue; }
                        let l = lv.trip(date, trips[j]);
                        let ld = match l { Some(l) if l.is_skipped(i) => continue, Some(l) => sd + l.dep_delay_at(i), None => sd };
                        if ld >= t && ld < best_dep && later(ld, d, j) { best_dep = ld; best = Some((trips[j], d, j, l)); }
                    }
                }
            }
        }
        best.map(|(trip, d, j, live)| {
            let TripTimes { off, start } = self.trip_times[trip as usize];
            let shift = self.days.shift(d as i32 - 1);
            Cur { base: off as usize, shift, t0: start + shift, live, trip, rec: NONE, prev: NONE, slot: j as u32, pos: i as u16, day: d as i8 - 1, onboard: false, code: 0, foreign: false, via: NONE }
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
            let (col, _, _) = self.days.column(h, dd, i);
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
            let (col, trips, exact) = self.days.column(h, d, i);
            let date = self.q.date + d as Date - 1;
            for j in col.partition_point(|&x| x + shift < slo)..col.len() {
                let sd = col[j] + shift;
                if sd > shi {
                    break;
                }
                if !exact && !self.tt.trip_active(trips[j], date) {
                    continue;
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

    /// Vehicle `cur` reaches `stop` (`pos`) at `a` in round `k` (caller checked `a + min_egress < target_best[k]`).
    #[inline]
    fn arrive_checked(&mut self, k: usize, stop: StopIdx, mut slot: u32, a: Secs, cur: &mut Cur<'a>, pos: usize) -> u32 {
        if slot != NONE {
            let (s, si) = (&mut *self.s, slot as usize);
            let st = &mut s.hot[si].star_ride;
            if st.stamp != self.ride_stamp { *st = Star { v: s.lab[si][..=k].iter().map(|l| l.ride).min().unwrap(), stamp: self.ride_stamp }; }
            if a >= st.v { return slot; }
        }
        if self.lb.prune(stop, a, self.target_best[k]) { return slot; }
        if slot == NONE { slot = self.s.alloc_slot(stop); }
        let si = slot as usize;
        self.s.hot[si].star_ride = Star { v: a, stamp: self.ride_stamp };
        count!(8);
        let rec = self.rec(cur);
        let s = &mut *self.s;
        (s.lab[si][k].ride, s.par[si].board[k], s.par[si].pos[k]) = (a, rec, pos as u16);
        let fl = s.hot[si].sflags;
        if fl & F_IMPROVED == 0 { s.hot[si].sflags = fl | F_IMPROVED; s.improved.push((stop, slot)); }
        if fl & F_EGRESS != 0 {
            let at = a + s.egress[si];
            if at < self.target_best[k] { for t in &mut self.target_best[k..] { *t = (*t).min(at); } self.hits[k] = stop; }
        }
        slot
    }

    /// Best `ready` label of `slot` over rounds `0..=k` in the running transfer phase.
    #[inline]
    fn ready_star(&mut self, k: usize, slot: u32) -> Secs {
        let (s, si) = (&mut *self.s, slot as usize);
        let st = &mut s.hot[si].star_ready;
        if st.stamp != self.ready_stamp { *st = Star { v: s.lab[si][..=k].iter().map(|l| l.ready).min().unwrap(), stamp: self.ready_stamp }; }
        st.v
    }

    /// Boarding at `to` becomes possible at `cand` after `k` rides, coming from `from` (`best` = prior `ready_star`).
    #[inline]
    fn set_ready(&mut self, k: usize, to: StopIdx, mut to_slot: u32, cand: Secs, from: StopIdx, best: Secs) {
        if cand >= best || cand.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(to, cand, self.target_best[k + 1]) { return; }
        count!(10);
        if to_slot == NONE { to_slot = self.s.alloc_slot(to); }
        let (ti, s) = (to_slot as usize, &mut *self.s);
        (s.hot[ti].star_ready, s.lab[ti][k].ready, s.par[ti].from[k]) = (Star { v: cand, stamp: self.ready_stamp }, cand, from);
        let fl = s.hot[ti].sflags;
        if fl & F_MARKED == 0 {
            s.hot[ti].sflags = fl | F_MARKED;
            *s.sflags.get_mut(to, 0) |= F_MARKED;
            s.marked.push((to, to_slot));
            s.hot[ti].bound = best;
        }
    }

    /// Ride `cur` from position `from` to the end of the trip and on into its continuations.
    fn ride(&mut self, k: usize, cur: &mut Cur<'a>, from: usize) {
        let pi = self.trips[cur.trip as usize].pattern;
        let pat = &self.patterns[pi as usize];
        if pat.marks & PATTERN_INLAND != 0 { return self.ride_inland(k, cur, from); }
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times, guar) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times, self.rt.guar.has_pat(pi));
        count!(7, n - from - 1);
        for i in from + 1..n {
            let (s, sf, mut slot, mut loaded) = (stops[i], self.s.sflags.get(stops[i]), NONE, false);
            if flags[i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(times, i);
                if a.saturating_add(self.min_egress) < self.target_best[k] {
                    if sf & F_SLOT != 0 { slot = self.s.stop_slot.get(s); loaded = true; }
                    slot = self.arrive_checked(k, s, slot, a, cur, i);
                    loaded |= slot != NONE;
                }
                if guar && self.rt.guar.has_from_stop(s) { self.guar_at(k, cur, i, s, a); }
            }
            if k >= 2 && sf & F_ACCESS != 0 {
                let sl = if loaded { slot } else { self.s.stop_slot.get(s) };
                if sl != NONE && self.walkable(sl, flags[i], cur, i, n) { return; }
            }
        }
        self.follow(k, cur);
    }

    /// [`Self::ride`] in a pattern with inland calls: do not alight at a call sharing the boarding code when foreign.
    #[inline(never)]
    fn ride_inland(&mut self, k: usize, cur: &mut Cur<'a>, from: usize) {
        let pi = self.trips[cur.trip as usize].pattern;
        let pat = &self.patterns[pi as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times, guar) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times, self.rt.guar.has_pat(pi));
        if cur.prev == NONE && !cur.onboard {
            cur.code = inland_of(flags[from]);
            cur.foreign = self.rt.trip_foreign_to(cur.trip, cur.code);
        }
        count!(7, n - from - 1);
        for i in from + 1..n {
            let (s, f) = (stops[i], flags[i]);
            let (sf, mut slot) = (self.s.sflags.get(s), self.s.stop_slot.get(s));
            if f & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) && !inland_refuses(cur.code, cur.foreign, f) {
                let a = cur.arr(times, i);
                if a.saturating_add(self.min_egress) < self.target_best[k] { slot = self.arrive_checked(k, s, slot, a, cur, i); }
                if guar && self.rt.guar.has_from_stop(s) { self.guar_at(k, cur, i, s, a); }
            }
            let x = inland_of(f);
            if k >= 2 && sf & F_ACCESS != 0 && slot != NONE && (x == 0 || x == cur.code) && self.walkable(slot, f, cur, i, n) { return; }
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
            // Staying seated keeps the boarding code and accumulates foreignness; deduplicate per `(trip, day, code, foreign)` and round.
            let (code, foreign) = (cur.code, cur.foreign || self.rt.trip_foreign_to(b, cur.code));
            let done = |m: Option<&u8>| m.is_some_and(|&d| d as usize <= k);
            if done(self.s.cont_done.get(&(b, day))) || (code != 0 && (done(self.s.cont_inland.get(&(b, day, code, false))) || done(self.s.cont_inland.get(&(b, day, code, foreign))))) { continue; }
            if code == 0 { self.s.cont_done.insert((b, day), k as u8); } else { self.s.cont_inland.insert((b, day, code, foreign), k as u8); }
            let prev = self.rec(cur);
            let shift = self.days.shift(day as i32);
            let mut child = Cur { base, shift, t0: start + shift, live: live_b, trip: b, rec: NONE, prev, slot: NONE, pos: 0, day, onboard: false, code, foreign, via: NONE };
            self.ride(k, &mut child, 0);
        }
    }

    /// Does this trip leave out a stop after position `i` today?
    #[inline]
    fn skips_after(c: &Cur<'a>, i: usize) -> bool {
        c.live.is_some_and(|l| l.any_skipped_after(i))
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
        if guar { self.scan_guar_trips(k, p, start); }
        let pat = &self.patterns[p as usize];
        if pat.marks & PATTERN_INLAND != 0 { return self.scan_inland(k, p, start); }
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times);
        let (mut h, has_live) = (self.days.pat(p), self.live.is_some());
        let plain = !h.wraps() && (!has_live || (0..3).all(|d| self.pat_back(d, p).is_none()));
        count!(3); count!(4, n - start);
        let mut i = start;
        'outer: while i < n {
            // Phase A: not boarded yet — skip straight to the first boardable marked stop.
            let mut c = loop {
                if i + 1 >= n { return; }
                let (s, f) = (stops[i], flags[i]);
                if f & FLAG_NO_PICKUP == 0 && self.s.sflags.get(s) & F_MARKED != 0 {
                    let si = self.s.stop_slot.get(s) as usize;
                    let (r, upper) = (self.s.lab[si][k - 1].ready, self.s.hot[si].bound);
                    if r < upper {
                        if let Some(nc) = self.earliest(&mut h, p, i, r, upper) {
                            count!(6); if has_live { self.ride_alternatives(k, &mut h, p, i, &nc, upper); }
                            i += 1; break nc;
                        }
                    }
                }
                i += 1;
            };
            // Phase B: boarded on `c` — no `Option` discriminant checks.
            while i < n {
                let (s, f) = (stops[i], flags[i]);
                let (sf, mut slot, mut loaded) = (self.s.sflags.get(s), NONE, false);
                if f & FLAG_NO_DROPOFF == 0 && (!has_live || !c.skipped(i)) {
                    let a = if has_live { c.arr(times, i) } else { times[c.base + 2 * i] + c.t0 };
                    if a.saturating_add(self.min_egress) < self.target_best[k] {
                        if sf & F_SLOT != 0 { slot = self.s.stop_slot.get(s); loaded = true; }
                        slot = self.arrive_checked(k, s, slot, a, &mut c, i); loaded |= slot != NONE;
                    }
                    if guar && self.rt.guar.has_from_stop(s) { self.guar_at(k, &mut c, i, s, a); }
                }
                if k >= 2 && sf & F_ACCESS != 0 {
                    let sl = if loaded { slot } else { self.s.stop_slot.get(s) };
                    if sl != NONE && self.walkable(sl, f, &c, i, n) { continue 'outer; }
                }
                if i + 1 < n && sf & F_MARKED != 0 && f & FLAG_NO_PICKUP == 0 {
                    let si = if loaded { slot } else { self.s.stop_slot.get(s) } as usize;
                    let (r, cd) = (self.s.lab[si][k - 1].ready, if has_live { c.dep(times, i) } else { times[c.base + 2 * i + 1] + c.t0 });
                    let upper = self.s.hot[si].bound.min(cd);
                    if r < upper && (!(plain && c.slot != NONE) || self.prev_dep_ge(&mut h, i, &c, r)) {
                        if let Some(nc) = self.earliest(&mut h, p, i, r, upper) {
                            self.follow(k, &mut c); count!(6);
                            if has_live { self.ride_alternatives(k, &mut h, p, i, &nc, self.s.hot[si].bound); }
                            c = nc;
                        }
                    }
                }
                i += 1;
            }
            self.follow(k, &mut c); return;
        }
    }

    /// Drop rides in `on` whose traveller could have walked here from the origin and boarded (`walkable`).
    #[inline] #[allow(clippy::too_many_arguments)]
    fn drop_walkable(&self, k: usize, sf: u8, s: StopIdx, slot: Option<u32>, f: u8, i: usize, n: usize, on: &mut OnBuf<'a>) {
        if k >= 2 && sf & F_ACCESS != 0 {
            let sl = slot.unwrap_or_else(|| self.s.stop_slot.get(s));
            if sl != NONE { let x = inland_of(f); on.retain(|c| !((x == 0 || x == c.code) && self.walkable(sl, f, c, i, n))); }
        }
    }

    /// [`Self::scan_pattern`] for a pattern with inland calls (module docs, "Rides inside a region").
    #[inline(never)]
    fn scan_inland(&mut self, k: usize, p: PatternIdx, start: usize) {
        let (guar, pat) = (self.rt.guar.has_pat(p), &self.patterns[p as usize]);
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times, mut h, has_live, mut on) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times, self.days.pat(p), self.live.is_some(), OnBuf::new());
        count!(3); count!(4, n - start);
        for i in start..n {
            let (s, f) = (stops[i], flags[i]);
            let (sf, x, mut slot) = (self.s.sflags.get(s), inland_of(f), self.s.stop_slot.get(s));
            if f & FLAG_NO_DROPOFF == 0 {
                for j in 0..on.len {
                    let mut c = on.as_slice()[j];
                    if inland_refuses(c.code, c.foreign, f) || c.skipped(i) { continue; }
                    let a = c.arr(times, i);
                    if a.saturating_add(self.min_egress) < self.target_best[k] { slot = self.arrive_checked(k, s, slot, a, &mut c, i); }
                    if guar && self.rt.guar.has_from_stop(s) { self.guar_at(k, &mut c, i, s, a); }
                    on.as_mut_slice()[j] = c;
                }
            }
            self.drop_walkable(k, sf, s, Some(slot), f, i, n, &mut on);
            if i + 1 < n && sf & F_MARKED != 0 && f & FLAG_NO_PICKUP == 0 {
                let (r, bound) = (self.s.lab[slot as usize][k - 1].ready, self.s.hot[slot as usize].bound);
                let upper = on.as_slice().iter().filter(|c| c.code == 0 || c.code == x).map(|c| c.dep(times, i)).fold(bound, Secs::min);
                if r < upper {
                    if let Some(mut nc) = self.earliest(&mut h, p, i, r, upper) {
                        count!(6); (nc.code, nc.foreign) = (x, self.rt.trip_foreign_to(nc.trip, x));
                        if has_live { self.ride_alternatives(k, &mut h, p, i, &nc, bound); }
                        let (nd, mut j) = (nc.dep(times, i), 0);
                        while j < on.len {
                            if (x == 0 || on.as_slice()[j].code == x) && on.as_slice()[j].dep(times, i) >= nd { let mut gone = on.remove(j); self.follow(k, &mut gone); } else { j += 1; }
                        }
                        let at = on.as_slice().iter().position(|c| c.dep(times, i) > nd).unwrap_or(on.len);
                        on.insert(at, nc);
                    }
                }
            }
        }
        for j in 0..on.len { let mut c = on.as_slice()[j]; self.follow(k, &mut c); }
    }

    /// Guaranteed connections from `s` (`Timetable::guarantees[range]`).
    #[inline] fn guar_range(&self, s: StopIdx) -> std::ops::Range<usize> {
        let g = self.tt.guarantees.as_slice();
        g.partition_point(|x| x.from_stop < s)..g.partition_point(|x| x.from_stop <= s)
    }

    /// Collect Trip/Line-scoped guaranteed connections at `(s, i, a)` in round `k` for round `k + 1`.
    #[inline(never)]
    fn guar_at(&mut self, k: usize, cur: &mut Cur<'a>, i: usize, s: StopIdx, a: Secs) {
        if k >= self.rounds || !self.rt.guar.has_from_stop(s) { return; }
        let r = self.guar_range(s);
        if r.is_empty() || a.saturating_add(self.min_egress) >= self.target_best[k + 1] { return; }
        let (gs, trip, line) = (&self.tt.guarantees[r.clone()], cur.trip, self.patterns[self.trips[cur.trip as usize].pattern as usize].line);
        let named = |g: &Guarantee| match g.from_scope { GuaranteeScope::Trip => g.from == trip, GuaranteeScope::Line => g.from == line, GuaranteeScope::Stop => false };
        if !gs.iter().any(named) || self.lb.prune(s, a, self.target_best[k + 1]) { return; }
        for (gi, g) in r.zip(gs) { if named(g) { let rec = self.rec(cur); self.s.pend.push(Pend { g: gi as u32, rec, arr: a, pos: i as u16 }); } }
    }

    /// Evaluate Trip-scoped guaranteed feeder trips of pattern `p` that an earlier trip in `scan_pattern` would shadow.
    #[inline(never)]
    fn scan_guar_trips(&mut self, k: usize, p: PatternIdx, start: usize) {
        let rt: &'a Router = self.rt;
        let Some(list) = rt.guar.trips.get(&p) else { return };
        let (off, n, inland) = { let pat = &self.patterns[p as usize]; (pat.stops_off as usize, pat.n_stops as usize, pat.marks & PATTERN_INLAND != 0) };
        let (stops, flags, times, mut on) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times, OnBuf::new());
        for &t in list.iter() {
            for day in -1i8..=1 {
                if !self.tt.trip_active(t, self.q.date + day as Date) { continue; }
                on.clear();
                for i in start..n {
                    let (s, f) = (stops[i], flags[i]);
                    let sf = self.s.sflags.get(s);
                    if f & FLAG_NO_DROPOFF == 0 && rt.guar.has_from_stop(s) {
                        for j in 0..on.len {
                            let mut c = on.as_slice()[j];
                            if !c.skipped(i) && !inland_refuses(c.code, c.foreign, f) { let a = c.arr(times, i); self.guar_at(k, &mut c, i, s, a); on.as_mut_slice()[j] = c; }
                        }
                    }
                    self.drop_walkable(k, sf, s, None, f, i, n, &mut on);
                    let code = if inland { inland_of(f) } else { 0 };
                    if i + 1 < n && f & FLAG_NO_PICKUP == 0 && sf & F_MARKED != 0 && !on.as_slice().iter().any(|c| c.code == 0 || c.code == code) {
                        let (mut c, si) = (self.inst(t, day, i as u16), self.s.stop_slot.get(s) as usize);
                        if !c.skipped(i) && c.dep(times, i) >= self.s.lab[si][k - 1].ready { (c.code, c.foreign) = (code, rt.trip_foreign_to(t, code)); on.push(c); }
                    }
                }
            }
        }
    }

    /// Start of round `k`: board vehicles reached by guaranteed connections of round `k - 1` (`Scratch::pend`).
    #[inline(never)]
    fn ride_guarantees(&mut self, k: usize) {
        if self.s.pend.is_empty() { return; }
        let (mut pend, tt, modes) = (std::mem::take(&mut self.s.pend), self.tt, self.q.modes);
        for p in &pend {
            let g = tt.guarantees[p.g as usize];
            let (walk, var_m, fix_s) = if (g.from_scope == GuaranteeScope::Trip && g.to_scope == GuaranteeScope::Trip) || g.from_stop == g.to_stop { (0, 0, 0) } else {
                let Some((v, f)) = self.fp.and_then(|fp| fp.get(g.from_stop, g.to_stop)) else { continue };
                let w = ceil_walk_secs(v, f, self.speed); if w > self.q.max_walk { continue; } (w, v, f)
            };
            let t = p.arr + walk;
            if t.saturating_add(self.min_egress) >= self.target_best[k] { continue; }
            let (mut link, ab) = (NONE, (p, g.from_stop, walk, var_m, fix_s));
            if g.to_scope == GuaranteeScope::Trip { if let Some(c) = self.guar_trip(g.to, g.to_stop, t, p.arr) { self.board_guar(k, &mut link, ab, c); } continue; }
            for &Boardable { pattern: bp, pos, mode } in self.days.ix.static_boardable(g.to_stop) {
                if mode & modes == 0 || !self.days.pat_active_any(bp) || (g.to_scope == GuaranteeScope::Line && self.patterns[bp as usize].line != g.to) { continue; }
                let (mut h, i) = (self.days.pat(bp), pos as usize);
                let Some(mut c) = self.earliest(&mut h, bp, i, t, INF) else { continue };
                for n in 0..5 {
                    let next = (n < 4 && Self::skips_after(&c, i)).then(|| self.next_after(&mut h, bp, i, &c, INF)).flatten();
                    self.board_guar(k, &mut link, ab, c);
                    match next { Some(x) => c = x, None => break }
                }
            }
        }
        pend.clear(); if self.s.pend.is_empty() { self.s.pend = pend; }
    }

    /// Nearest-service-day boardable instance of trip `b` at `to` leaving at/after `t` (live) relative to arrival `arr`.
    fn guar_trip(&self, b: TripIdx, to: StopIdx, t: Secs, arr: Secs) -> Option<Cur<'a>> {
        if self.q.modes & self.tt.trip_line(b).mode.bit() == 0 { return None; }
        let (off, n) = { let pat = &self.patterns[self.trips[b as usize].pattern as usize]; (pat.stops_off as usize, pat.n_stops as usize) };
        let (stops, flags) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n]);
        let (j0, TripTimes { off: base, start }) = (stops.iter().position(|&s| s == to)?, self.trip_times[b as usize]);
        let sched = self.times[base as usize + 2 * j0 + 1] + start;
        let best_day = (-(MAX_DAY as i32)..=MAX_DAY as i32).filter(|&d| self.tt.trip_active(b, self.q.date + d))
            .min_by_key(|&d| (sched as i64 + self.days.shift(d) as i64 - arr as i64).abs())? as i8;
        let mut c = self.inst(b, best_day, 0);
        c.pos = (j0..n - 1).find(|&j| stops[j] == to && flags[j] & FLAG_NO_PICKUP == 0 && !c.skipped(j) && c.dep(self.times, j) >= t)? as u16;
        Some(c)
    }

    /// Ride `c` in round `k` via guaranteed connection `ab`, deduplicated by `(trip, day, pos)` across rounds.
    fn board_guar(&mut self, k: usize, link: &mut u32, ab: (&Pend, StopIdx, Secs, u16, u16), mut c: Cur<'a>) {
        let ((p, from, walk, var_m, fix_s), key) = (ab, (c.trip, c.day, c.pos));
        if self.s.guar_done.get(&key).is_some_and(|&r| r as usize <= k) { return; }
        self.s.guar_done.insert(key, k as u8);
        if *link == NONE { *link = self.s.links.len() as u32; self.s.links.push(Link { rec: p.rec, from, walk, pos: p.pos, var_m, fix_s }); }
        c.via = *link; let pos = c.pos as usize; self.ride(k, &mut c, pos);
    }

    /// Stop-scoped guaranteed connections from `(s, slot)` at `ride` in round `k` (Stop->Stop relaxes `ready`, else queues `pend`).
    #[inline(never)]
    fn guar_stop(&mut self, k: usize, s: StopIdx, slot: u32, ride: Secs) {
        if ride.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(s, ride, self.target_best[k + 1]) { return; }
        let (tt, si) = (self.tt, slot as usize);
        for gi in self.guar_range(s) {
            let g = tt.guarantees[gi];
            if g.from_scope != GuaranteeScope::Stop { continue; }
            if g.to_scope != GuaranteeScope::Stop { self.s.pend.push(Pend { g: gi as u32, rec: self.s.par[si].board[k], arr: ride, pos: self.s.par[si].pos[k] }); continue; }
            let to = g.to_stop;
            let w = if to == s { 0 } else {
                let Some((v, f)) = self.fp.and_then(|fp| fp.get(s, to)) else { continue };
                let w = ceil_walk_secs(v, f, self.speed); if w > self.q.max_walk { continue; } w
            };
            let to_slot = self.s.stop_slot.get(to);
            let best = if to_slot != NONE { self.ready_star(k, to_slot) } else { INF };
            self.set_ready(k, to, to_slot, ride + w, s, best);
        }
    }

    #[inline(never)]
    fn scan_round(&mut self, k: usize) {
        #[inline(always)] fn enqueue(qpos: &mut PatPos, queue: &mut Vec<PatternIdx>, p: PatternIdx, pos: u16) {
            let qp = qpos.get_mut(p, u16::MAX); if *qp == u16::MAX { queue.push(p); *qp = pos; } else if pos < *qp { *qp = pos; }
        }
        #[inline(always)] fn enqueue_deps(deps: &[u32], shift: Secs, hi_t: Secs, board: &[Boardable], qpos: &mut PatPos, queue: &mut Vec<PatternIdx>, mut ok: impl FnMut(Boardable) -> bool) {
            for &x in deps { if (x >> ENT_BITS) as Secs + shift >= hi_t { break; } let b = board[(x & ENT_MASK) as usize]; if ok(b) { count!(2); enqueue(qpos, queue, b.pattern, b.pos); } }
        }
        #[inline(always)] fn enqueue_board(board: &[Boardable], qpos: &mut PatPos, queue: &mut Vec<PatternIdx>, mut ok: impl FnMut(Boardable) -> bool) {
            count!(2, board.len()); for &b in board { if ok(b) { enqueue(qpos, queue, b.pattern, b.pos); } }
        }

        self.ride_stamp = self.next_stamp(); self.ride_guarantees(k);
        let (mut marked, mut queue, modes, days, has_live) = (std::mem::take(&mut self.s.marked), std::mem::take(&mut self.s.queue), self.q.modes, self.days, self.live.is_some());
        let (all_modes, ix) = ((modes & crate::ALL_MODES) == crate::ALL_MODES, days.ix);
        count!(11, marked.len());
        let (stop_span, stop_v0, stop_var_off, stop_vars, stop_var_board, stop_var_sd) = (
            ix.stop_span.as_slice(), ix.stop_v0.as_slice(), ix.stop_var_off.as_slice(),
            ix.stop_vars.as_slice(), ix.stop_var_board.as_slice(), ix.stop_var_sd.as_slice(),
        );
        timed!(14, for &(s, slot) in &marked {
            let (su, si) = (s as usize, slot as usize);
            let [s_min, s_max] = stop_span[su];
            if s_min > s_max { continue; }
            let (bound, ready, mut done0, mut done1) = (self.s.hot[si].bound, self.s.lab[si][k - 1].ready, STOP_VAR_EMPTY, STOP_VAR_EMPTY);
            for d in 0..3usize {
                let shift = days.shift(d as i32 - 1);
                let (lo_t, hi_t) = if has_live {
                    let (back, ahead) = self.stop_back(d, s).map_or((0, 0), |b| (b, EARLY_SLACK));
                    (ready.saturating_sub(back), bound.saturating_add(ahead))
                } else { (ready, bound) };
                if s_max.saturating_add(shift) < lo_t || s_min.saturating_add(shift) >= hi_t
                    || days.day_t_max[d].saturating_add(shift) < lo_t || days.day_t_min[d].saturating_add(shift) >= hi_t { continue; }
                let Some(&lv) = days.stop_vars[d].map(|r| &r[su]) else { continue };
                if lv == STOP_VAR_EMPTY || (bound == INF && (lv == done0 || lv == done1)) { continue; }
                let sv = if lv == 0 { stop_v0[su] } else { stop_vars[stop_var_off[su] as usize + lv as usize - 1] };
                let (b_len, exact) = (sv.board_len(), sv.is_exact());
                let board = &stop_var_board[sv.board_off as usize..sv.board_off as usize + b_len];
                if bound != INF && b_len >= MIN_SD_BOARD_LEN && !sv.sd_overflow() {
                    let deps = &stop_var_sd[sv.sd_off as usize..sv.sd_off as usize + sv.sd_len as usize];
                    if deps.is_empty() || (d == 0 && ((deps[deps.len() - 1] >> ENT_BITS) as Secs).saturating_add(shift) < lo_t)
                        || (d == 2 && ((deps[0] >> ENT_BITS) as Secs).saturating_add(shift) >= hi_t) { continue; }
                    let lo_i = deps.partition_point(|&x| x < (((lo_t - shift).clamp(0, MAX_PACKED_TIME - 1) as u32) << ENT_BITS));
                    if lo_i >= deps.len() || (deps[lo_i] >> ENT_BITS) as Secs + shift >= hi_t { continue; }
                    if !deps.get(lo_i + 2 * b_len + 8).is_some_and(|&x| (x >> ENT_BITS) as Secs + shift < hi_t) {
                        let tail = &deps[lo_i..];
                        if exact {
                            if all_modes { enqueue_deps(tail, shift, hi_t, board, &mut self.s.queue_pos, &mut queue, |_| true); }
                            else { enqueue_deps(tail, shift, hi_t, board, &mut self.s.queue_pos, &mut queue, |b| b.mode & modes != 0); }
                        } else if let Some(dbits) = days.day_bits[d] {
                            enqueue_deps(tail, shift, hi_t, board, &mut self.s.queue_pos, &mut queue, |b| (all_modes || b.mode & modes != 0) && (dbits[b.pattern as usize >> 6] >> (b.pattern & 63)) & 1 != 0);
                        }
                        continue;
                    }
                }
                if exact {
                    if lv == done0 || lv == done1 { continue; }
                    if done0 == STOP_VAR_EMPTY { done0 = lv; } else { done1 = lv; }
                    if all_modes { enqueue_board(board, &mut self.s.queue_pos, &mut queue, |_| true); }
                    else { enqueue_board(board, &mut self.s.queue_pos, &mut queue, |b| b.mode & modes != 0); }
                } else if bound == INF {
                    if done0 == STOP_VAR_EMPTY { done0 = lv; } else { done1 = lv; }
                    enqueue_board(board, &mut self.s.queue_pos, &mut queue, |b| (all_modes || b.mode & modes != 0) && days.pat_active_any(b.pattern));
                } else if let Some(dbits) = days.day_bits[d] {
                    enqueue_board(board, &mut self.s.queue_pos, &mut queue, |b| (all_modes || b.mode & modes != 0) && (dbits[b.pattern as usize >> 6] >> (b.pattern & 63)) & 1 != 0);
                }
            }
        });
        timed!(15, for &p in &queue { let start = std::mem::replace(self.s.queue_pos.get_existing_mut(p), u16::MAX); self.scan_pattern(k, p, start as usize); });
        for &(st, slot) in &marked { *self.s.sflags.get_existing_mut(st) &= !F_MARKED; self.s.hot[slot as usize].sflags &= !F_MARKED; }
        queue.clear(); self.s.queue = queue; debug_assert!(self.s.marked.is_empty()); marked.clear(); self.s.marked = marked;
    }

    /// After the rides of round `k`: change times and footpaths from every
    /// stop whose `ride` label improved; marks the stops for round `k + 1`.
    fn transfers(&mut self, k: usize) {
        let (mut improved, onward, n_stops) = (std::mem::take(&mut self.s.improved), k < self.rounds, self.s.n_stops);
        self.ready_stamp = self.next_stamp();
        let (fp_slices, speed, max_walk) = (self.fp.map(|fp| (fp.off.as_slice(), fp.edges.as_slice())), self.speed, self.q.max_walk);
        for &(s, slot) in &improved {
            let si = slot as usize;
            self.s.hot[si].sflags &= !F_IMPROVED;
            if !onward { continue; }
            let ride = self.s.lab[si][k].ride;
            if self.rt.guar.has_stop(s) { self.guar_stop(k, s, slot, ride); }
            let a = ride + self.margin;
            if a.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(s, a, self.target_best[k + 1]) { continue; }
            let self_ready = if self.stop_change_secs.is_empty() { a } else { a.max(ride + self.stop_change_secs.get(s as usize).copied().unwrap_or(0) as Secs) };
            let best = self.ready_star(k, slot);
            self.set_ready(k, s, slot, self_ready, s, best);
            if let Some((fp_off, fp_edges)) = fp_slices {
                for &fe in &fp_edges[fp_off[s as usize] as usize..fp_off[s as usize + 1] as usize] {
                    let to = fe.to;
                    if to == s || to as usize >= n_stops || fe.fix_s as Secs > max_walk { continue; }
                    let w = ceil_walk_secs(fe.var_m, fe.fix_s, speed);
                    if w > max_walk { continue; }
                    count!(9);
                    let to_slot = self.s.stop_slot.get(to);
                    let best = if to_slot != NONE { self.ready_star(k, to_slot) } else { INF };
                    if a + w < best { self.set_ready(k, to, to_slot, a + w, s, best); }
                }
            }
        }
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
        // Each entry is `(stop, slot, walk + late, late)`: `walk + late` for departure comparison (`Query::access_late`), `walk` alone for boarding.
        for (n, &(s, secs)) in q.access.iter().enumerate() {
            if (s as usize) < n_stops && secs >= 0 {
                let h = q.access_late.get(n).copied().unwrap_or(0).clamp(0, DAY);
                let (total, mut slot) = (secs.saturating_add(h), self.s.stop_slot.get(s));
                if slot != NONE && self.s.hot[slot as usize].sflags & F_ACCESS != 0 {
                    if let Some(entry) = self.s.acc_stops.iter_mut().find(|x| x.0 == s && total < x.2) { (entry.2, entry.3) = (total, h); }
                } else {
                    if slot == NONE { slot = self.s.alloc_slot(s); }
                    self.s.hot[slot as usize].sflags |= F_ACCESS;
                    *self.s.sflags.get_mut(s, 0) |= F_ACCESS;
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
                    for &t in self.rt.guar.trips.get(&p).map_or(&[][..], |v| &v[..]) {
                        for day in -1i8..=1 {
                            if !self.tt.trip_active(t, q.date + day as Date) { continue; }
                            let c = self.inst(t, day, pos);
                            let dep = c.dep(self.times, i);
                            if dep >= r0 && !c.skipped(i) { seeds.push(Seed { tau: dep - a, trip: t, pos, day }); }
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
                if a.saturating_add(self.min_egress) < self.target_best[0] {
                    let slot = self.s.stop_slot.get(st);
                    self.arrive_checked(0, st, slot, a, &mut cur, i);
                }
                if guar && self.rt.guar.has_from_stop(st) {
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
                // Boarded by a guaranteed connection: link back to the feeder ride.
                let l = *s.links.get(rec.via as usize)?;
                let a = *s.boards.get(l.rec as usize)?;
                let c = self.inst(a.trip, a.day, a.pos);
                let t_dep = if a.onboard { c.arr(&tt.times, l.pos as usize).max(q.from) } else { c.arr(&tt.times, l.pos as usize) };
                legs.push(Leg::Transfer { from: l.from, to: board_stop, dep: t_dep, arr: t_dep + l.walk, var_m: l.var_m, fix_s: l.fix_s, guaranteed: true });
                (k, rec_i, to_pos) = (k - 1, l.rec, l.pos as usize);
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
    #[test]
    fn ceil_walk_secs_matches_libm_ceilf() {
        for speed in [0.06_f32, 0.5, 0.8, 1.0, 1.3, 1.4, 1.6, 2.0, 2.5] {
            for var_m in [0u16, 1, 2, 3, 7, 13, 100, 399, 400, 1300, 5000, 32767, 65535] {
                for fix_s in [0u16, 1, 3, 18, 50, 120, 65535] {
                    assert_eq!(super::ceil_walk_secs(var_m, fix_s, speed), kante_core::walk_secs(var_m as f32, fix_s as f32, speed).ceil() as kante_core::time::Secs, "speed={speed} var_m={var_m} fix_s={fix_s}");
                }
            }
        }
    }
}
