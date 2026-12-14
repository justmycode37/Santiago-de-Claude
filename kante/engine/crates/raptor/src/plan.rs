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

use crate::days::{DaySet, PatDays, ENT_BITS, ENT_MASK, MAX_DAY, STOP_VAR_EMPTY};
use crate::index::{Boardable, MAX_PACKED_TIME};
use crate::{Journey, Leg, Onboard, Query, Router, EARLY_SLACK, MAX_RIDES};
use kante_core::time::{Date, Secs, DAY};
use kante_core::timetable::TripTimes;
use kante_core::{walk_secs, DelayBounds, Footpaths, LiveView, PatternIdx, StopIdx, Timetable, TripIdx, TripLive, FLAG_NO_DROPOFF, FLAG_NO_PICKUP, NONE};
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

const F_IMPROVED: u8 = 1;
const F_MARKED: u8 = 2;
const F_EGRESS: u8 = 4;
const F_ACCESS: u8 = 8;

/// 4 kB page of `u32` (stop → dense slot index).
const STOP_PAGE_BITS: u32 = 10;
const STOP_PAGE: usize = 1 << STOP_PAGE_BITS;
const STOP_PAGE_MASK: usize = STOP_PAGE - 1;
const KEEP_STOP_PAGES: usize = 128;

/// 4 kB page of `u16` (pattern → queue start position).
const PAT_PAGE_BITS: u32 = 11;
const PAT_PAGE: usize = 1 << PAT_PAGE_BITS;
const PAT_PAGE_MASK: usize = PAT_PAGE - 1;
const KEEP_PAT_PAGES: usize = 64;

/// Dense per-touched-stop slots kept unconditionally between queries (~2.5 MB).
/// Above this, slots used by the last two queries are kept so consecutive large
/// queries do not thrash the allocator, then trimmed when smaller queries run.
const KEEP_SLOTS: usize = 8192;

#[derive(Default)]
struct PagedU32 {
    dir: Vec<u32>,
    mapped: Vec<u32>,
    pool: Vec<u32>,
}

impl PagedU32 {
    fn ensure(&mut self, n: usize) {
        let pages = n.div_ceil(STOP_PAGE);
        if self.dir.len() != pages {
            self.mapped.clear();
            self.dir = vec![NONE; pages];
        }
    }
    #[inline]
    fn get(&self, i: u32) -> u32 {
        let pi = self.dir[i as usize >> STOP_PAGE_BITS];
        if pi == NONE {
            NONE
        } else {
            self.pool[((pi as usize) << STOP_PAGE_BITS) | (i as usize & STOP_PAGE_MASK)]
        }
    }
    #[inline]
    fn set(&mut self, i: u32, v: u32) {
        let p = i as usize >> STOP_PAGE_BITS;
        let mut pi = self.dir[p];
        if pi == NONE {
            pi = self.alloc_page(p);
        }
        self.pool[((pi as usize) << STOP_PAGE_BITS) | (i as usize & STOP_PAGE_MASK)] = v;
    }
    #[cold]
    #[inline(never)]
    fn alloc_page(&mut self, p: usize) -> u32 {
        let pi = self.mapped.len() as u32;
        let need = (pi as usize + 1) << STOP_PAGE_BITS;
        if self.pool.len() < need {
            self.pool.resize(need, NONE);
        }
        self.dir[p] = pi;
        self.mapped.push(p as u32);
        pi
    }
    #[inline]
    fn clear_entry(&mut self, i: u32) {
        let pi = self.dir[i as usize >> STOP_PAGE_BITS];
        debug_assert!(pi != NONE);
        self.pool[((pi as usize) << STOP_PAGE_BITS) | (i as usize & STOP_PAGE_MASK)] = NONE;
    }
    fn trim(&mut self) {
        if self.mapped.len() > KEEP_STOP_PAGES {
            for &p in &self.mapped {
                self.dir[p as usize] = NONE;
            }
            self.mapped.clear();
            self.pool.truncate(KEEP_STOP_PAGES << STOP_PAGE_BITS);
            self.pool.shrink_to_fit();
        }
    }
    fn heap_bytes(&self) -> usize {
        self.dir.capacity() * 4 + self.mapped.capacity() * 4 + self.pool.capacity() * 4
    }
}

#[derive(Default)]
struct PagedU16 {
    dir: Vec<u32>,
    mapped: Vec<u32>,
    pool: Vec<u16>,
}

impl PagedU16 {
    fn ensure(&mut self, n: usize) {
        let pages = n.div_ceil(PAT_PAGE);
        if self.dir.len() != pages {
            self.mapped.clear();
            self.dir = vec![NONE; pages];
        }
    }
    #[inline]
    fn get_mut(&mut self, i: u32) -> &mut u16 {
        let p = i as usize >> PAT_PAGE_BITS;
        let mut pi = self.dir[p];
        if pi == NONE {
            pi = self.alloc_page(p);
        }
        &mut self.pool[((pi as usize) << PAT_PAGE_BITS) | (i as usize & PAT_PAGE_MASK)]
    }
    #[cold]
    #[inline(never)]
    fn alloc_page(&mut self, p: usize) -> u32 {
        let pi = self.mapped.len() as u32;
        let need = (pi as usize + 1) << PAT_PAGE_BITS;
        if self.pool.len() < need {
            self.pool.resize(need, u16::MAX);
        }
        self.dir[p] = pi;
        self.mapped.push(p as u32);
        pi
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
        self.dir.capacity() * 4 + self.mapped.capacity() * 4 + self.pool.capacity() * 2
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
    /// Dense per-touched-stop arrays, indexed by slot (`0 .. touched.len()`).
    hot: Vec<SlotHot>,
    lab: Vec<[Label; R]>,
    par: Vec<SlotPar>,
    /// Touched count of the previous query, to avoid shrinking while large queries run back to back.
    prev_touched: usize,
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
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_PLAN }>,
}

impl Scratch {
    fn ensure(&mut self, n_stops: usize, n_patterns: usize) {
        self.n_stops = n_stops;
        self.n_patterns = n_patterns;
        self.stop_slot.ensure(n_stops);
        self.queue_pos.ensure(n_patterns);
    }

    #[inline]
    fn alloc_slot(&mut self, stop: StopIdx) -> u32 {
        let id = self.touched.len() as u32;
        self.touched.push(stop);
        self.stop_slot.set(stop, id);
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
        let cur = self.hot.len();
        let grown = if cur < 4096 { (cur * 2).max(1024) } else { cur + cur / 2 };
        let new_len = ((grown.max(need) + 4095) & !4095).max(1024);
        let fresh = SlotHot {
            star_ride: Star { v: INF, stamp: 0 },
            star_ready: Star { v: INF, stamp: 0 },
            bound: INF,
            sflags: 0,
        };
        let add = new_len - cur;
        self.hot.reserve_exact(add);
        self.lab.reserve_exact(add);
        self.par.reserve_exact(add);
        self.hot.resize(new_len, fresh);
        self.lab.resize(new_len, [NO_LABEL; R]);
        self.par.resize(new_len, NO_PAR);
    }

    fn heap_bytes(&self) -> usize {
        self.stop_slot.heap_bytes()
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
    s.ensure(tt.stops.len(), tt.patterns.len());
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
        let touched_n = s.touched.len();
        for &st in &s.touched {
            s.stop_slot.clear_entry(st);
        }
        s.touched.clear();
        s.stop_slot.trim();
        s.queue_pos.trim();
        // Keep enough slots for the last two queries (at least KEEP_SLOTS), shrinking
        // back when a large search is followed by smaller ones.
        let keep = (touched_n.max(s.prev_touched).max(KEEP_SLOTS) + 4095) & !4095;
        s.prev_touched = touched_n;
        if s.hot.len() > keep + 4096 {
            s.hot.truncate(keep);
            s.hot.shrink_to_fit();
            s.lab.truncate(keep);
            s.lab.shrink_to_fit();
            s.par.truncate(keep);
            s.par.shrink_to_fit();
        }
        s.egress.clear();
        s.acc_stops.clear();
        s.marked.clear();
        s.improved.clear();
        s.boards.clear();
        s.seeds.clear();
        s.cont_done.clear();
        if s.touched.capacity() > keep * 2 {
            s.touched.shrink_to(keep);
        }
        if s.boards.capacity() > 16384 {
            s.boards.shrink_to(4096);
        }
        if s.cont_done.capacity() > 1024 {
            s.cont_done.shrink_to(256);
        }
        let bytes = s.heap_bytes();
        s.kept.set(bytes);
    }

    /// Trip instance `trip` on `q.date + day`, boarded at `pos`.
    fn inst(&self, trip: TripIdx, day: i8, pos: u16) -> Cur<'a> {
        let TripTimes { off, start } = self.tt.trip_times[trip as usize];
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
        }
    }

    #[inline]
    fn rec(&mut self, cur: &mut Cur<'a>) -> u32 {
        if cur.rec == NONE {
            cur.rec = self.s.boards.len() as u32;
            self.s.boards.push(Board { trip: cur.trip, prev: cur.prev, pos: cur.pos, day: cur.day, onboard: cur.onboard });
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
    fn earliest(&self, h: &PatDays, p: PatternIdx, i: usize, t: Secs, before: Secs) -> Option<Cur<'a>> {
        count!(5);
        let (pmin, pmax) = (h.min, h.max);
        let backs = [0, 1, 2].map(|d| self.pat_back(d, p));
        // No live trip of the pattern on any of the dates: as without live data.
        let live: Option<&'a dyn LiveView> = if backs == [None; 3] { None } else { self.live };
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
                    let j = col.partition_point(|&x| x + shift < t);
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
                        let j = col.partition_point(|&x| x + shift < t);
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
                    for j in col.partition_point(|&x| x + shift < lo)..col.len() {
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
                        if ld >= t && ld < best_dep {
                            best_dep = ld;
                            best = Some((trips[j], d, j, l));
                        }
                    }
                }
            }
        }
        best.map(|(trip, d, j, live)| {
            let TripTimes { off, start } = self.tt.trip_times[trip as usize];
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
            }
        })
    }

    /// Scheduled departure at position `i` of the trip before `c` in its
    /// pattern (same service date, else the last trip of an earlier one).
    /// Only meaningful without live data and for patterns that do not wrap.
    #[inline]
    fn prev_dep(&self, h: &PatDays, i: usize, c: &Cur<'a>) -> Option<Secs> {
        let d = (c.day + 1) as usize;
        if c.slot > 0 {
            let (col, _) = self.days.column(h, d, i);
            return Some(col[c.slot as usize - 1] + c.shift);
        }
        (0..d).rev().find_map(|dd| {
            let (col, _) = self.days.column(h, dd, i);
            col.last().map(|&x| x + self.days.shift(dd as i32 - 1))
        })
    }

    /// Every trip of pattern `p` with a (live) departure at position `i` in `[lo, hi]`.
    fn trips_in(&self, h: &PatDays, p: PatternIdx, i: usize, lo: Secs, hi: Secs, mut f: impl FnMut(TripIdx, i8, Secs)) {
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
    fn arrive(&mut self, k: usize, stop: StopIdx, mut slot: u32, a: Secs, cur: &mut Cur<'a>, pos: usize) -> u32 {
        if a.saturating_add(self.min_egress) >= self.target_best[k] {
            return slot;
        }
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
            s.marked.push((to, to_slot));
            // First improvement in this phase: `best` is still the value from
            // before it, i.e. what earlier iterations and lower rounds had.
            s.hot[ti].bound = best;
        }
    }

    /// Ride `cur` from position `from` to the end of the trip and on into its continuations.
    fn ride(&mut self, k: usize, cur: &mut Cur<'a>, from: usize) {
        let tt = self.tt;
        let pat = &tt.patterns[tt.trips[cur.trip as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &tt.pattern_stops[off..off + n];
        let flags = &tt.pattern_flags[off..off + n];
        count!(7, n - from - 1);
        for i in from + 1..n {
            let s = stops[i];
            let mut slot = self.s.stop_slot.get(s);
            if flags[i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(&tt.times, i);
                slot = self.arrive(k, s, slot, a, cur, i);
            }
            if k >= 2 && slot != NONE && self.walkable(slot, flags[i], cur, i, n) {
                return;
            }
        }
        self.follow(k, cur);
    }

    /// Riding on from here is pointless: the traveller could have walked from
    /// the origin to this access stop and boarded the same vehicle with fewer
    /// rides and a later departure. (Inside the window that journey is found
    /// by its own seed; this also drops the detour when it lies outside.)
    #[inline]
    fn walkable(&self, slot: u32, flag: u8, cur: &Cur<'a>, i: usize, n: usize) -> bool {
        self.s.hot[slot as usize].sflags & F_ACCESS != 0
            && i + 1 < n
            && flag & FLAG_NO_PICKUP == 0
            && !cur.skipped(i)
            && cur.dep(&self.tt.times, i) >= self.s.lab[slot as usize][0].ready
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
            // A continuation trip is ridden from its first stop whoever feeds
            // it, so once per trip instance and round is enough.
            match self.s.cont_done.get(&(b, day)) {
                Some(&done) if done as usize <= k => continue,
                _ => {}
            }
            self.s.cont_done.insert((b, day), k as u8);
            let prev = self.rec(cur);
            let shift = self.days.shift(day as i32);
            let mut child = Cur { base, shift, t0: start + shift, live: live_b, trip: b, rec: NONE, prev, slot: NONE, pos: 0, day, onboard: false };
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
    fn ride_alternatives(&mut self, k: usize, h: &PatDays, p: PatternIdx, i: usize, first: &Cur<'a>, before: Secs) {
        let mut c = *first;
        for _ in 0..4 {
            if !Self::skips_after(&c, i) {
                return;
            }
            let Some(mut alt) = self.earliest(h, p, i, c.dep(&self.tt.times, i) + 1, before) else { return };
            self.ride(k, &mut alt, i);
            c = alt;
        }
    }

    /// Round `k >= 1`: scan pattern `p` from position `start`, boarding at marked stops.
    fn scan_pattern(&mut self, k: usize, p: PatternIdx, start: usize) {
        let tt = self.tt;
        let pat = &tt.patterns[p as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &tt.pattern_stops[off..off + n];
        let flags = &tt.pattern_flags[off..off + n];
        let times = &tt.times[..];
        if self.days.ix.pat_meta[p as usize].mode & self.q.modes == 0 {
            return;
        }
        let h = self.days.pat(p);
        let plain = !h.wraps() && (0..3).all(|d| self.pat_back(d, p).is_none());
        let mut cur: Option<Cur<'a>> = None;
        count!(3);
        count!(4, n - start);
        for i in start..n {
            let s = stops[i];
            let f = flags[i];
            let mut slot = self.s.stop_slot.get(s);
            if let Some(c) = cur.as_mut() {
                if f & FLAG_NO_DROPOFF == 0 && !c.skipped(i) {
                    let a = c.arr(times, i);
                    slot = self.arrive(k, s, slot, a, c, i);
                }
                if k >= 2 && slot != NONE && self.walkable(slot, f, c, i, n) {
                    cur = None;
                }
            }
            if i + 1 < n && slot != NONE && self.s.hot[slot as usize].sflags & F_MARKED != 0 && f & FLAG_NO_PICKUP == 0 {
                let si = slot as usize;
                let r = self.s.lab[si][k - 1].ready;
                let mut upper = self.s.hot[si].bound;
                if let Some(c) = &cur {
                    upper = upper.min(c.dep(times, i));
                }
                // With a vehicle already boarded, an earlier one can only be
                // caught here if its predecessor leaves at or after `r`.
                let worth = match &cur {
                    Some(c) if plain && c.slot != NONE => self.prev_dep(&h, i, c).is_some_and(|d| d >= r),
                    _ => true,
                };
                if r < upper && worth {
                    if let Some(nc) = self.earliest(&h, p, i, r, upper) {
                        // The trip we leave may still continue somewhere useful.
                        if let Some(mut old) = cur.take() {
                            self.follow(k, &mut old);
                        }
                        count!(6);
                        self.ride_alternatives(k, &h, p, i, &nc, self.s.hot[si].bound);
                        cur = Some(nc);
                    }
                }
            }
        }
        if let Some(mut c) = cur {
            self.follow(k, &mut c);
        }
    }

    fn scan_round(&mut self, k: usize) {
        self.ride_stamp = self.next_stamp();
        let marked = std::mem::take(&mut self.s.marked);
        let mut queue = std::mem::take(&mut self.s.queue);
        let modes = self.q.modes;
        count!(11, marked.len());
        let days = self.days;
        let ix = days.ix;
        timed!(14, for &(s, slot) in &marked {
            let si = slot as usize;
            let bound = self.s.hot[si].bound;
            let ready = self.s.lab[si][k - 1].ready;
            let mut done_lv_mask: u32 = 0;
            for d in 0..3usize {
                let shift = days.shift(d as i32 - 1);
                let (back, ahead) = match self.stop_back(d, s) {
                    Some(b) => (b, EARLY_SLACK),
                    None => (0, 0),
                };
                let (lo_t, hi_t) = (ready.saturating_sub(back), bound.saturating_add(ahead));
                if days.day_t_max[d].saturating_add(shift) < lo_t || days.day_t_min[d].saturating_add(shift) >= hi_t {
                    continue;
                }
                let Some(sv_row) = days.stop_vars[d] else { continue };
                let lv = sv_row[s as usize];
                if lv == STOP_VAR_EMPTY {
                    continue;
                }
                if lv < STOP_VAR_EMPTY {
                    let lv_bit = 1u32 << lv;
                    if bound == INF && (done_lv_mask & lv_bit) != 0 {
                        continue;
                    }
                    let sv = ix.stop_var(s, lv);
                    let board = ix.stop_var_board(sv);
                    if bound != INF && board.len() > 1 && !sv.sd_overflow() {
                        let deps = ix.stop_var_sd(sv);
                        if !deps.is_empty() {
                            let dep_first = (deps[0] >> ENT_BITS) as Secs;
                            let dep_last = (deps[deps.len() - 1] >> ENT_BITS) as Secs;
                            if dep_last.saturating_add(shift) < lo_t || dep_first.saturating_add(shift) >= hi_t {
                                continue;
                            }
                            let from = ((lo_t - shift).clamp(0, MAX_PACKED_TIME - 1) as u32) << ENT_BITS;
                            let lo_i = deps.partition_point(|&x| x < from);
                            let budget = 2 * board.len() + 8;
                            if !deps.get(lo_i + budget).is_some_and(|&x| (x >> ENT_BITS) as Secs + shift < hi_t) {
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
                                continue;
                            }
                        } else {
                            continue;
                        }
                    }
                    // Deduplicate identical stop-variants across consecutive days (e.g. `bound == INF` on d=1 and d=2).
                    if (done_lv_mask & lv_bit) != 0 {
                        continue;
                    }
                    done_lv_mask |= lv_bit;
                    count!(2, board.len());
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
                } else if let Some(dbits) = days.day_bits[d] {
                    // Rare hub exception day outside the stop's kept variants: use fallback_sd if narrow, else static_board.
                    let static_all = ix.static_boardable(s);
                    if bound != INF && static_all.len() > 1 && !ix.fallback_sd_overflow(s) {
                        let deps = ix.fallback_sd(s);
                        if !deps.is_empty() {
                            let dep_first = (deps[0] >> ENT_BITS) as Secs;
                            let dep_last = (deps[deps.len() - 1] >> ENT_BITS) as Secs;
                            if dep_last.saturating_add(shift) < lo_t || dep_first.saturating_add(shift) >= hi_t {
                                continue;
                            }
                            let from = ((lo_t - shift).clamp(0, MAX_PACKED_TIME - 1) as u32) << ENT_BITS;
                            let lo_i = deps.partition_point(|&x| x < from);
                            let budget = static_all.len() + 8;
                            if !deps.get(lo_i + budget).is_some_and(|&x| (x >> ENT_BITS) as Secs + shift < hi_t) {
                                for &x in &deps[lo_i..] {
                                    if (x >> ENT_BITS) as Secs + shift >= hi_t {
                                        break;
                                    }
                                    let b = static_all[(x & ENT_MASK) as usize];
                                    if b.mode & modes == 0 || (dbits[b.pattern as usize >> 6] >> (b.pattern & 63)) & 1 == 0 {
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
                                continue;
                            }
                        } else {
                            continue;
                        }
                    }
                    for &Boardable { pattern: p, pos, mode } in static_all {
                        if mode & modes == 0 || (dbits[p as usize >> 6] >> (p & 63)) & 1 == 0 {
                            continue;
                        }
                        count!(2);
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
            let start = std::mem::replace(self.s.queue_pos.get_mut(p), u16::MAX);
            self.scan_pattern(k, p, start as usize);
        });
        for &(_, slot) in &marked {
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
        for &(s, slot) in &improved {
            let si = slot as usize;
            self.s.hot[si].sflags &= !F_IMPROVED;
            if !onward {
                continue;
            }
            let a = self.s.lab[si][k].ride + self.margin;
            if a.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(s, a, self.target_best[k + 1]) {
                continue;
            }
            let best = self.ready_star(k, slot);
            self.set_ready(k, s, slot, a, s, best);
            if let Some(fp) = self.fp {
                for e in fp.off[s as usize] as usize..fp.off[s as usize + 1] as usize {
                    let to = fp.to[e];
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
                    let w = walk_secs(fp.var_m[e] as f32, fp.fix_s[e] as f32, self.speed).ceil() as Secs;
                    if w > self.q.max_walk {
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
        while k <= self.rounds && !self.s.marked.is_empty() {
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
        let tt = self.tt;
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
                let h = self.days.pat(p);
                if window == 0 {
                    let mut next = self.earliest(&h, p, i, r0, INF);
                    let mut tries = 0;
                    while let Some(c) = next {
                        let dep = c.dep(&tt.times, i);
                        seeds.push(Seed { tau: dep - a, trip: c.trip, pos, day: c.day });
                        // See `ride_alternatives`.
                        tries += 1;
                        next = if tries < 5 && Self::skips_after(&c, i) { self.earliest(&h, p, i, dep + 1, INF) } else { None };
                    }
                } else {
                    self.trips_in(&h, p, i, r0, r0.saturating_add(window), |trip, day, dep| seeds.push(Seed { tau: dep - a, trip, pos, day }));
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
        for i in ob.next_pos as usize..n {
            if tt.pattern_flags[off + i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(&tt.times, i).max(self.q.from);
                let st = tt.pattern_stops[off + i];
                let slot = self.s.stop_slot.get(st);
                self.arrive(0, st, slot, a, &mut cur, i);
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
        let (mut k, mut slot) = (k, egr_slot);
        let dep;
        loop {
            let si = slot as usize;
            let mut rec = *s.boards.get(s.par[si].board[k] as usize)?;
            let mut to_pos = s.par[si].pos[k] as usize;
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
            let (var_m, fix_s, walk) = if from == board_stop {
                (0, 0, 0)
            } else {
                let (v, f) = self.fp?.get(from, board_stop)?;
                (v, f, walk_secs(v as f32, f as f32, self.speed).ceil() as Secs)
            };
            legs.push(Leg::Transfer { from, to: board_stop, dep: t_dep, arr: t_dep + walk, var_m, fix_s });
            slot = from_slot;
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
