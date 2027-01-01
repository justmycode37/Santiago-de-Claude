//! Range RAPTOR journey search with per-round labels and query-anchored paged scratch.

use crate::{
    DaySet, Journey, Leg, Onboard, PatDays, Query, Router, Via, ENT_BITS, MAX_DAY, MAX_RIDES, MAX_VIA,
};
use kante_core::time::{Date, Secs, DAY};
use kante_core::timetable::{Pattern, Trip, TripTimes};
use kante_core::{
    walk_secs, DelayBounds, Footpaths, LiveView, Mode, PatternIdx, StopIdx, Timetable, TripIdx, TripLive,
    FLAG_NO_DROPOFF, FLAG_NO_PICKUP, NONE,
};

const TRUNK_MODES: u16 = (1 << Mode::Rail as u8)
    | (1 << Mode::RackRail as u8)
    | (1 << Mode::Metro as u8)
    | (1 << Mode::Funicular as u8)
    | (1 << Mode::Boat as u8)
    | (1 << Mode::Cableway as u8);
use rustc_hash::FxHashMap;
use std::cell::Cell;
use std::sync::atomic::Ordering;

#[cfg(feature = "stats")]
pub mod stats {
    use std::cell::Cell;
    pub const NAMES: [&str; 22] = [
        "iterations",
        "seeds",
        "queue_pairs",
        "pattern_scans",
        "scan_steps",
        "lookups",
        "boardings",
        "ride_steps",
        "arrivals",
        "fp_relax",
        "ready_set",
        "marked",
        "us_seeds",
        "us_seed_rides",
        "us_queue",
        "us_scan",
        "us_transfers",
        "us_collect",
        "us_reset",
        "lb_pruned",
        "lb_settled",
        "us_bounds",
    ];
    thread_local! { pub static C: [Cell<u64>; 22] = const { [const { Cell::new(0) }; 22] }; }
    #[inline]
    pub fn add(i: usize, n: u64) {
        C.with(|c| c[i].set(c[i].get() + n));
    }
    pub fn take() -> Vec<(&'static str, u64)> {
        C.with(|c| {
            NAMES
                .iter()
                .zip(c)
                .map(|(n, c)| (*n, if n.starts_with("us_") { c.replace(0) / 1000 } else { c.replace(0) }))
                .collect()
        })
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
const R: usize = MAX_RIDES + 1;
pub const MAX_CONT_GAP: Secs = 3 * 3600;
const MAX_PACKED_TIME: Secs = 1 << (32 - ENT_BITS);
const MAX_KEEP_SLOTS: usize = 32_768;
const MAX_KEEP_BOARDS: usize = 131_072;
const F_IMPROVED: u8 = 1;
const F_MARKED: u8 = 2;
const F_EGRESS: u8 = 4;
const F_ACCESS: u8 = 8;
const F_SLOT: u8 = 16;
const F_VIA: u8 = 32;
const F_PASS: u8 = 64;
const VIA_PAR: u32 = NONE - 2 * MAX_VIA as u32;
const L: usize = MAX_VIA + 1;

#[cfg(test)]
thread_local! {
    /// Labels pruned by [`Engine::via_hopeless`] on this thread; `None` turns that pruning off.
    pub(crate) static VIA_PRUNES: Cell<Option<u64>> = const { Cell::new(Some(0)) };
    /// Take patterns and stops in order of their number, not as found: pruning then changes no tie.
    pub(crate) static ORDERED: Cell<bool> = const { Cell::new(false) };
}

pub(crate) fn layers_fit(n_stops: usize) -> bool {
    n_stops.checked_mul(L).is_some_and(|n| n <= VIA_PAR as usize)
}

/// Inline exact `walk_secs(var_m, fix_s, speed).ceil() as Secs`, avoiding `ceilf` PLT calls.
#[inline(always)]
pub(crate) fn ceil_walk_secs(var_m: u16, fix_s: u16, speed: f32) -> Secs {
    let v = walk_secs(var_m as f32, fix_s as f32, speed);
    let vi = v as Secs;
    vi + ((vi as f32) < v) as Secs
}

#[inline(always)]
fn sub_shift(t: Secs, shift: Secs) -> Secs {
    (t as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs
}

#[inline(always)]
fn live_dep(l: Option<&TripLive>, i: usize, sd: Secs) -> Option<Secs> {
    match l {
        Some(l) if l.is_skipped(i) => None,
        Some(l) => Some(sd + l.dep_delay_at(i)),
        None => Some(sd),
    }
}

#[inline(always)]
fn opt_idx(x: u32) -> Option<u32> {
    (x != NONE).then_some(x)
}

/// Query-anchored flat window with 4 kB paged fallback.
#[derive(Default)]
pub(crate) struct Paged<T: Copy, const PAGE_BITS: u32, const WIN: usize, const KEEP: usize, const SENTINEL: bool> {
    win_base: usize,
    win: Vec<T>,
    dir: Vec<u32>,
    mapped: Vec<u32>,
    pool: Vec<T>,
}

impl<T: Copy, const PAGE_BITS: u32, const WIN: usize, const KEEP: usize, const SENTINEL: bool>
    Paged<T, PAGE_BITS, WIN, KEEP, SENTINEL>
{
    const PAGE: usize = 1 << PAGE_BITS;
    const MASK: usize = Self::PAGE - 1;
    const UNMAPPED: u32 = if SENTINEL { 0 } else { NONE };

    pub(crate) fn ensure(&mut self, n: usize, anchor: usize, init: T) -> bool {
        let (want_win, pages, mut reset) = (n.min(WIN), n.div_ceil(Self::PAGE).max(1), false);
        if self.win.len() != want_win {
            self.win = vec![init; want_win];
            reset = true;
        }
        self.win_base = if n <= WIN { 0 } else { anchor & !(WIN - 1) };
        if SENTINEL && self.pool.len() < Self::PAGE {
            self.pool.resize(Self::PAGE, init);
            reset = true;
        }
        if self.dir.len() != pages {
            self.mapped.clear();
            self.dir = vec![Self::UNMAPPED; pages];
            reset = true;
        }
        reset
    }
    #[inline(always)]
    fn pool_idx(&self, i: u32) -> usize {
        let idx = i as usize;
        debug_assert!((idx >> PAGE_BITS) < self.dir.len());
        (unsafe { *self.dir.get_unchecked(idx >> PAGE_BITS) } as usize) | (idx & Self::MASK)
    }
    #[inline(always)]
    pub(crate) fn get(&self, i: u32) -> T {
        debug_assert!(SENTINEL);
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { *self.win.get_unchecked(rel) }
        } else {
            self.get_paged(i)
        }
    }
    #[inline]
    fn get_paged(&self, i: u32) -> T {
        unsafe { *self.pool.get_unchecked(self.pool_idx(i)) }
    }
    #[inline(always)]
    pub(crate) fn get_mut(&mut self, i: u32, init: T) -> &mut T {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { self.win.get_unchecked_mut(rel) }
        } else {
            self.get_mut_paged(i, init)
        }
    }
    #[inline]
    fn get_mut_paged(&mut self, i: u32, init: T) -> &mut T {
        let (idx, p) = (i as usize, i as usize >> PAGE_BITS);
        debug_assert!(p < self.dir.len());
        let mut base = unsafe { *self.dir.get_unchecked(p) };
        if base == Self::UNMAPPED {
            base = self.alloc_page(p, init);
        }
        unsafe { self.pool.get_unchecked_mut((base as usize) | (idx & Self::MASK)) }
    }
    #[inline(always)]
    pub(crate) fn get_existing_mut(&mut self, i: u32) -> &mut T {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() {
            unsafe { self.win.get_unchecked_mut(rel) }
        } else {
            self.get_existing_mut_paged(i)
        }
    }
    #[inline]
    fn get_existing_mut_paged(&mut self, i: u32) -> &mut T {
        let slot = self.pool_idx(i);
        debug_assert!(slot >> PAGE_BITS != Self::UNMAPPED as usize >> PAGE_BITS);
        unsafe { self.pool.get_unchecked_mut(slot) }
    }
    #[cold]
    #[inline(never)]
    fn alloc_page(&mut self, p: usize, init: T) -> u32 {
        let slot = self.mapped.len() + SENTINEL as usize;
        let need = (slot + 1) << PAGE_BITS;
        if self.pool.len() < need {
            self.pool.resize(need, init);
        }
        let base = (slot << PAGE_BITS) as u32;
        self.dir[p] = base;
        self.mapped.push(p as u32);
        base
    }
    pub(crate) fn trim(&mut self) {
        if self.mapped.len() > KEEP {
            for &p in &self.mapped {
                self.dir[p as usize] = Self::UNMAPPED;
            }
            self.mapped.clear();
            self.pool.truncate((KEEP + SENTINEL as usize) << PAGE_BITS);
            self.pool.shrink_to_fit();
        }
    }
    #[allow(dead_code)]
    pub(crate) fn fill(&mut self, v: T) {
        self.win.fill(v);
        self.pool.fill(v);
    }
    pub(crate) fn heap_bytes(&self) -> usize {
        (self.win.capacity() + self.pool.capacity()) * std::mem::size_of::<T>()
            + (self.dir.capacity() + self.mapped.capacity()) * 4
    }
}

type StopFlags = Paged<u8, 12, { 1 << 17 }, 64, true>;
type StopSlots = Paged<u32, 10, { 1 << 17 }, 256, true>;
type PatPos = Paged<u16, 11, { 1 << 17 }, 256, false>;

#[derive(Clone, Copy)]
struct SlotHot {
    star_ride: Star,
    star_ready: Star,
    bound: Secs,
    sflags: u8,
}
const EMPTY_HOT: SlotHot =
    SlotHot { star_ride: Star { v: INF, stamp: 0 }, star_ready: Star { v: INF, stamp: 0 }, bound: INF, sflags: 0 };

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
    stamp: u32,
}

#[derive(Clone, Copy)]
struct Board {
    trip: TripIdx,
    prev: u32,
    pos: u16,
    day: i8,
    bits: u8,
}

impl Board {
    #[inline]
    fn onboard(&self) -> bool {
        self.bits & 1 != 0
    }
    #[inline]
    fn layer(&self) -> usize {
        (self.bits >> 2) as usize
    }
    #[inline]
    fn vstart(&self) -> bool {
        self.bits & 2 != 0
    }
}

const _: () = assert!(std::mem::size_of::<Board>() == 12 && std::mem::size_of::<Seed>() == 12);

#[inline]
fn lv(layer: u8, vstart: bool) -> u8 {
    layer << 1 | vstart as u8
}

#[derive(Clone, Copy)]
struct Seed {
    // Origin departure in a window search, earliest boarding time for a single search.
    tau: Secs,
    trip: TripIdx,
    pos: u16,
    day: i8,
    lv: u8,
}

#[derive(Default)]
struct Scratch {
    n_stops: usize,
    n_patterns: usize,
    stop_slot: StopSlots,
    sflags: StopFlags,
    hot: Vec<SlotHot>,
    lab: Vec<[Label; R]>,
    par: Vec<SlotPar>,
    stamp: u32,
    egress: Vec<Secs>,
    queue_pos: PatPos,
    touched: Vec<StopIdx>,
    marked: Vec<(StopIdx, u32)>,
    improved: Vec<(StopIdx, u32)>,
    queue: Vec<PatternIdx>,
    acc_stops: Vec<(StopIdx, u32, Secs, Secs)>,
    boards: Vec<Board>,
    seeds: Vec<Seed>,
    cont_done: FxHashMap<(TripIdx, i8), u8>,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_PLAN }>,
}

impl Scratch {
    fn ensure(&mut self, n_stops: usize, layers: usize, n_patterns: usize, anchor_stop: usize, anchor_pat: usize) {
        (self.n_stops, self.n_patterns) = (n_stops, n_patterns);
        self.stop_slot.ensure(n_stops * layers, anchor_stop, NONE);
        self.sflags.ensure(n_stops * layers, anchor_stop, 0);
        self.queue_pos.ensure(n_patterns, anchor_pat, u16::MAX);
    }

    #[inline]
    fn alloc_slot(&mut self, stop: StopIdx) -> u32 {
        let id = self.touched.len() as u32;
        self.touched.push(stop);
        *self.stop_slot.get_mut(stop, NONE) = id;
        *self.sflags.get_mut(stop, 0) |= F_SLOT;
        let idx = id as usize;
        if idx >= self.hot.len() {
            self.grow_slots(idx + 1);
        }
        (self.hot[idx], self.lab[idx]) = (EMPTY_HOT, [NO_LABEL; R]);
        id
    }

    #[cold]
    #[inline(never)]
    fn grow_slots(&mut self, need: usize) {
        // (all of them are written to, so that each takes memory)
        let n = if crate::COMPACT { need + need / 4 } else { need.next_power_of_two() }.max(1024);
        self.hot.reserve_exact(n - self.hot.len());
        self.lab.reserve_exact(n - self.lab.len());
        self.par.reserve_exact(n - self.par.len());
        self.hot.resize(n, EMPTY_HOT);
        self.lab.resize(n, [NO_LABEL; R]);
        self.par.resize(n, NO_PAR);
    }

    fn heap_bytes(&self) -> usize {
        use std::mem::size_of;
        self.stop_slot.heap_bytes()
            + self.sflags.heap_bytes()
            + self.queue_pos.heap_bytes()
            + self.hot.capacity() * size_of::<SlotHot>()
            + self.lab.capacity() * size_of::<[Label; R]>()
            + self.par.capacity() * size_of::<SlotPar>()
            + (self.egress.capacity() + self.touched.capacity() + self.queue.capacity()) * 4
            + (self.marked.capacity() + self.improved.capacity()) * 8
            + self.acc_stops.capacity() * size_of::<(StopIdx, u32, Secs, Secs)>()
            + self.boards.capacity() * size_of::<Board>()
            + self.seeds.capacity() * size_of::<Seed>()
    }
}

static SCRATCH: kante_core::pool::Pool<Scratch> = kante_core::pool::Pool::new(Scratch::default);

struct BwdRadix {
    last: u32,
    len: usize,
    b: [Vec<(u32, Secs, u32)>; 33],
}

impl Default for BwdRadix {
    fn default() -> Self {
        BwdRadix { last: 0, len: 0, b: std::array::from_fn(|_| Vec::new()) }
    }
}

impl BwdRadix {
    fn clear(&mut self) {
        (self.last, self.len) = (0, 0);
        for b in &mut self.b {
            b.clear();
        }
    }
    #[inline(always)]
    fn bucket(&self, k: u32) -> usize {
        32 - (k ^ self.last).leading_zeros() as usize
    }
    #[inline(always)]
    fn push(&mut self, k: u32, t: Secs, v: u32) {
        debug_assert!(k >= self.last);
        let i = self.bucket(k);
        self.b[i].push((k, t, v));
        self.len += 1;
    }
    #[inline(always)]
    fn peek(&mut self) -> Option<u32> {
        if self.len == 0 {
            return None;
        }
        if self.b[0].is_empty() {
            let i = (1..33).find(|&i| !self.b[i].is_empty()).unwrap();
            let mut items = std::mem::take(&mut self.b[i]);
            self.last = items.iter().map(|x| x.0).min().unwrap();
            for &(k, t, v) in &items {
                let j = self.bucket(k);
                self.b[j].push((k, t, v));
            }
            items.clear();
            self.b[i] = items;
        }
        Some(self.last)
    }
    #[inline(always)]
    fn pop(&mut self) -> Option<(u32, Secs, u32)> {
        self.peek()?;
        self.len -= 1;
        self.b[0].pop()
    }
    fn heap_bytes(&self) -> usize {
        self.b.iter().map(|v| v.capacity() * size_of::<(u32, Secs, u32)>()).sum()
    }
}

/// Reusable scratch for exact station-level Backward TD-A* (`compute_bwd_bound`).
#[derive(Default)]
struct BwdWork {
    stamp: u32,
    best: Vec<Secs>,
    seen: Vec<u32>,
    popped: Vec<u32>,
    pat_seen: Vec<u32>,
    pat_trip: Vec<(TripIdx, TripIdx, i8, u16, Secs)>,
    heap: BwdRadix,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_BOUNDS }>,
}

impl BwdWork {
    fn start(&mut self, n: usize, n_pats: usize) -> u32 {
        if self.best.len() < n {
            self.best.resize(n, Secs::MIN);
            self.seen.resize(n, 0);
            self.popped.resize(n, 0);
        }
        if self.pat_seen.len() < n_pats {
            self.pat_seen.resize(n_pats, 0);
            self.pat_trip.resize(n_pats, (0, NONE, 0, 0, Secs::MAX));
        }
        self.stamp = self.stamp.wrapping_add(1);
        if self.stamp == 0 {
            self.seen.fill(0);
            self.popped.fill(0);
            self.pat_seen.fill(0);
            self.stamp = 1;
        }
        self.heap.clear();
        self.stamp
    }
    fn finish(&mut self) {
        self.heap.clear();
        let bytes = self.best.capacity() * 4
            + (self.seen.capacity() + self.popped.capacity() + self.pat_seen.capacity()) * 4
            + self.pat_trip.capacity() * size_of::<(TripIdx, TripIdx, i8, u16, Secs)>()
            + self.heap.heap_bytes();
        self.kept.set(bytes);
    }
}

static BWD_WORK: kante_core::pool::Pool<BwdWork> = kante_core::pool::Pool::new(BwdWork::default);

#[derive(Clone, Copy)]
struct Cur<'a> {
    base: usize,
    shift: Secs,
    t0: Secs,
    live: Option<&'a TripLive>,
    trip: TripIdx,
    rec: u32,
    prev: u32,
    // First boardable slot in scheduled order on this day. With live delays
    // it may precede this trip, so alternatives must start there too.
    slot: u32,
    pos: u16,
    day: i8,
    onboard: bool,
    lay: u8,
    blay: u8,
    vstart: bool,
}

impl Cur<'_> {
    #[inline]
    fn arr(&self, times: &[Secs], i: usize) -> Secs {
        times[self.base + 2 * i] + self.t0 + self.live.map_or(0, |l| l.arr_delay_at(i))
    }
    #[inline]
    fn dep(&self, times: &[Secs], i: usize) -> Secs {
        times[self.base + 2 * i + 1] + self.t0 + self.live.map_or(0, |l| l.dep_delay_at(i))
    }
    #[inline]
    fn skipped(&self, i: usize) -> bool {
        self.live.is_some_and(|l| if self.onboard { l.is_stop_skipped(i) } else { l.is_skipped(i) })
    }
}

struct Engine<'a> {
    rt: &'a Router,
    tt: &'a Timetable,
    patterns: &'a [Pattern],
    pattern_stops: &'a [StopIdx],
    pattern_flags: &'a [u8],
    times: &'a [Secs],
    trips: &'a [Trip],
    trip_times: &'a [TripTimes],
    days: &'a DaySet,
    q: &'a Query<'a>,
    live: Option<&'a dyn LiveView>,
    max_delay: Secs,
    bounds: [DelayBounds<'a>; 3],
    fp: Option<&'a Footpaths>,
    s: &'a mut Scratch,
    rounds: usize,
    speed: f32,
    margin: Secs,
    min_egress: Secs,
    lb: crate::lower_bounds::TargetBounds<'a>,
    vlb: [crate::lower_bounds::TargetBounds<'a>; MAX_VIA],
    places: u8,
    target_best: [Secs; R],
    hits: [StopIdx; R],
    ride_stamp: u32,
    ready_stamp: u32,
    eve: Cell<bool>,
    nl: usize,
    stays: [Secs; MAX_VIA],
    vbest: [[[(Secs, u32); 2]; R]; MAX_VIA],
    vdirty: u8,
    w0: Secs,
    to_dest: Secs,
    has_direct_bits: bool,
    can_board_1: Vec<u64>,
    can_reach_1: Vec<u64>,
    direct_end: Vec<u16>,
    bwd_cap: Secs,
    bwd_stamp: u32,
    bwd_w: Option<Box<BwdWork>>,
}

fn pick(v: [Secs; 2], own: bool) -> (Secs, usize) {
    if own || v[0] <= v[1] {
        (v[0], 0)
    } else {
        (v[1], 1)
    }
}

pub(crate) fn plan_forward(
    rt: &Router,
    q: &Query,
    want: Option<(usize, Secs)>,
    safe_dep: Option<(Secs, usize)>,
    access_slack: &[Secs],
) -> Vec<Journey> {
    if !q.via.is_empty() || q.onboard.is_some() || q.window <= 0 {
        return plan(rt, q);
    }
    if q.egress.is_empty() || q.access.is_empty() {
        return Vec::new();
    }
    let days = rt.days.set(&rt.tt, &rt.pat_meta, q.date);
    SCRATCH.with(|s| run_forward(rt, &days, q, s, &[(q.from, q.window, q.max_arr)], want, safe_dep, access_slack))
}

pub(crate) fn plan_forward_intervals(
    rt: &Router,
    q: &Query,
    intervals: &[(Secs, Secs, Option<Secs>)],
) -> Vec<Journey> {
    if !q.via.is_empty() || q.onboard.is_some() || q.egress.is_empty() || q.access.is_empty() || intervals.is_empty() {
        return Vec::new();
    }
    let days = rt.days.set(&rt.tt, &rt.pat_meta, q.date);
    SCRATCH.with(|s| run_forward(rt, &days, q, s, intervals, None, None, &[]))
}

#[allow(clippy::too_many_arguments)]
fn run_forward(
    rt: &Router,
    days: &DaySet,
    q: &Query,
    s: &mut Scratch,
    intervals: &[(Secs, Secs, Option<Secs>)],
    want: Option<(usize, Secs)>,
    safe_dep: Option<(Secs, usize)>,
    access_slack: &[Secs],
) -> Vec<Journey> {
    let tt = &*rt.tt;
    let anchor_stop = q.access.first().or_else(|| q.egress.first()).map_or(0, |&(st, _)| st as usize);
    let anchor_pat = if anchor_stop < tt.stops.len() {
        days.first_boardable_pat(tt, anchor_stop as StopIdx)
    } else {
        0
    };
    s.ensure(tt.stops.len(), 1, tt.patterns.len(), anchor_stop, anchor_pat);
    let fp = (q.footpaths.off.len() == tt.stops.len() + 1).then_some(q.footpaths);
    let speed =
        if q.walk_speed.is_finite() && q.walk_speed > 0.05 { q.walk_speed } else { kante_core::DEFAULT_SPEED_MPS };
    let live =
        q.live.filter(|l| (-(MAX_DAY as i32)..=MAX_DAY as i32).any(|d| l.delay_bounds(q.date.saturating_add(d)).any()));
    let bounds = live.map_or([DelayBounds::NONE; 3], |l| {
        [0, 1, 2].map(|d| l.delay_bounds(q.date + d - 1).fit(tt.patterns.len(), tt.stops.len()))
    });
    let mut e = Engine {
        rt,
        tt,
        patterns: tt.patterns.as_slice(),
        pattern_stops: tt.pattern_stops.as_slice(),
        pattern_flags: tt.pattern_flags.as_slice(),
        times: tt.times.as_slice(),
        trips: tt.trips.as_slice(),
        trip_times: tt.trip_times.as_slice(),
        days,
        q,
        live,
        max_delay: live.map_or(0, |l| l.max_delay().max(0)),
        bounds,
        fp,
        s,
        rounds: (q.max_transfers as usize + 1).min(MAX_RIDES),
        speed,
        margin: q.transfer_margin.max(0),
        min_egress: INF,
        lb: crate::lower_bounds::TargetBounds::new(rt, q, live, fp, speed),
        vlb: std::array::from_fn(|j| crate::lower_bounds::TargetBounds::to_via(rt, q, live, fp, speed, j)),
        places: 0,
        target_best: [INF; R],
        hits: [NONE; R],
        ride_stamp: 0,
        ready_stamp: 0,
        eve: Cell::new(false),
        nl: 1,
        stays: [0; MAX_VIA],
        vbest: [[[(INF, NONE); 2]; R]; MAX_VIA],
        vdirty: 0,
        w0: INF,
        to_dest: INF,
        has_direct_bits: false,
        can_board_1: Vec::new(),
        can_reach_1: Vec::new(),
        direct_end: Vec::new(),
        bwd_cap: Secs::MIN,
        bwd_stamp: 0,
        bwd_w: None,
    };
    let mut all = Vec::new();
    if e.set_egress() {
        all = e.run_forward_loop(q, intervals, want, safe_dep, access_slack);
    }
    if let Some(mut bw) = e.bwd_w.take() {
        bw.finish();
        BWD_WORK.give(bw);
    }
    if let Some(eve) = q.eve.filter(|_| e.eve.get()) {
        eve.store(true, Ordering::Relaxed);
    }
    timed!(18, e.reset());
    finalize(all)
}

pub(crate) fn plan(rt: &Router, q: &Query) -> Vec<Journey> {
    let walk = |w: Option<Secs>| w.is_some_and(|w| w >= 0);
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    let (via_start, via_end) =
        (vias.first().is_some_and(|v| walk(v.from_origin)), vias.last().is_some_and(|v| walk(v.to_dest)));
    if (q.egress.is_empty() && !via_end) || (q.onboard.is_none() && q.access.is_empty() && !via_start) {
        return Vec::new();
    }
    let days = rt.days.set(&rt.tt, &rt.pat_meta, q.date);
    if q.via.is_empty() {
        SCRATCH.with(|s| run::<1>(rt, &days, q, s))
    } else {
        // Via searches use fresh scratch and release heap memory immediately on drop (even on panic) so pooled plain sets never grow.
        struct Fresh(Scratch);
        impl Drop for Fresh {
            fn drop(&mut self) {
                drop(std::mem::take(&mut self.0));
                kante_core::pool::released();
            }
        }
        run::<L>(rt, &days, q, &mut Fresh(Scratch::default()).0)
    }
}

fn run<const N: usize>(rt: &Router, days: &DaySet, q: &Query, s: &mut Scratch) -> Vec<Journey> {
    let tt = &*rt.tt;
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    debug_assert_eq!(N == 1, vias.is_empty());
    let anchor_stop = q.access.first().or_else(|| q.egress.first()).map_or(0, |&(st, _)| st as usize);
    let anchor_pat = if anchor_stop < tt.stops.len() {
        days.first_boardable_pat(tt, anchor_stop as StopIdx)
    } else {
        0
    };
    s.ensure(tt.stops.len(), vias.len() + 1, tt.patterns.len(), anchor_stop, anchor_pat);
    let mut stays = [0; MAX_VIA];
    for (st, v) in stays.iter_mut().zip(vias) {
        *st = v.stay.max(0);
    }
    let fp = (q.footpaths.off.len() == tt.stops.len() + 1).then_some(q.footpaths);
    let speed =
        if q.walk_speed.is_finite() && q.walk_speed > 0.05 { q.walk_speed } else { kante_core::DEFAULT_SPEED_MPS };
    let live =
        q.live.filter(|l| (-(MAX_DAY as i32)..=MAX_DAY as i32).any(|d| l.delay_bounds(q.date.saturating_add(d)).any()));
    let bounds = live.map_or([DelayBounds::NONE; 3], |l| {
        [0, 1, 2].map(|d| l.delay_bounds(q.date + d - 1).fit(tt.patterns.len(), tt.stops.len()))
    });
    let mut e = Engine {
        rt,
        tt,
        patterns: tt.patterns.as_slice(),
        pattern_stops: tt.pattern_stops.as_slice(),
        pattern_flags: tt.pattern_flags.as_slice(),
        times: tt.times.as_slice(),
        trips: tt.trips.as_slice(),
        trip_times: tt.trip_times.as_slice(),
        days,
        q,
        live,
        max_delay: live.map_or(0, |l| l.max_delay().max(0)),
        bounds,
        fp,
        s,
        rounds: (q.max_transfers as usize + q.onboard.is_none() as usize).min(MAX_RIDES),
        speed,
        margin: q.transfer_margin.max(0),
        min_egress: INF,
        lb: crate::lower_bounds::TargetBounds::new(rt, q, live, fp, speed),
        vlb: std::array::from_fn(|j| crate::lower_bounds::TargetBounds::to_via(rt, q, live, fp, speed, j)),
        places: vias.iter().enumerate().fold(0, |m, (j, v)| m | ((v.stops.is_empty() as u8) << j)),
        target_best: [q.max_arr.map_or(INF, |m| m.saturating_add(1)); R],
        hits: [NONE; R],
        ride_stamp: 0,
        ready_stamp: 0,
        eve: Cell::new(false),
        nl: vias.len() + 1,
        stays,
        vbest: [[[(INF, NONE); 2]; R]; MAX_VIA],
        vdirty: 0,
        w0: INF,
        to_dest: INF,
        has_direct_bits: false,
        can_board_1: Vec::new(),
        can_reach_1: Vec::new(),
        direct_end: Vec::new(),
        bwd_cap: Secs::MIN,
        bwd_stamp: 0,
        bwd_w: None,
    };
    let mut out = Vec::new();
    let mut ok = e.set_egress();
    if N > 1 {
        e.set_vias(vias);
        ok = e.min_egress != INF;
    }
    if ok {
        match q.onboard {
            Some(ob) => e.run_onboard::<N>(ob, &mut out),
            None => e.run_access::<N>(&mut out),
        }
    }
    if let Some(eve) = q.eve.filter(|_| e.eve.get()) {
        eve.store(true, Ordering::Relaxed);
    }
    if N == 1 {
        timed!(18, e.reset());
    }
    finalize(out)
}

fn trim_slots<T>(v: &mut Vec<T>) {
    v.truncate(MAX_KEEP_SLOTS);
    v.shrink_to_fit();
}

impl<'a> Engine<'a> {
    fn next_stamp(&mut self) -> u32 {
        let s = &mut *self.s;
        s.stamp = s.stamp.wrapping_add(1);
        if s.stamp == 0 {
            for h in &mut s.hot[..s.touched.len()] {
                (h.star_ride, h.star_ready) = (Star::default(), Star::default());
            }
            s.stamp = 1;
        }
        s.stamp
    }

    #[inline]
    fn last_off(&self) -> u32 {
        ((self.nl - 1) * self.s.n_stops) as u32
    }

    fn set_egress(&mut self) -> bool {
        let (n, off) = (self.s.n_stops, self.last_off());
        self.s.egress.clear();
        for &(st, secs) in self.q.egress {
            if (st as usize) < n && secs >= 0 {
                let st = off + st;
                let slot = self.s.stop_slot.get(st);
                if slot == NONE {
                    let slot = self.s.alloc_slot(st);
                    debug_assert_eq!(slot as usize, self.s.egress.len());
                    self.s.egress.push(secs);
                    self.s.hot[slot as usize].sflags |= F_EGRESS;
                    *self.s.sflags.get_mut(st, 0) |= F_EGRESS;
                } else {
                    self.s.egress[slot as usize] = self.s.egress[slot as usize].min(secs);
                }
                self.min_egress = self.min_egress.min(secs);
            }
        }
        self.min_egress != INF
    }

    fn egress_slot(&mut self, vs: u32) -> usize {
        let mut slot = self.s.stop_slot.get(vs);
        if slot == NONE {
            slot = self.s.alloc_slot(vs);
            debug_assert_eq!(slot as usize, self.s.egress.len());
            self.s.egress.push(INF);
        }
        slot as usize
    }

    fn set_vias(&mut self, vias: &[Via]) {
        let n = self.s.n_stops;
        for (j, v) in vias.iter().enumerate() {
            let f = if self.stays[j] == 0 { F_VIA | F_PASS } else { F_VIA };
            for &s in v.stops.iter().filter(|&&s| (s as usize) < n) {
                let vs = (j * n) as u32 + s;
                let slot = self.egress_slot(vs);
                self.s.hot[slot].sflags |= f;
                *self.s.sflags.get_mut(vs, 0) |= f;
            }
            for &(s, secs) in v.arrive.iter().filter(|&&(s, secs)| (s as usize) < n && secs >= 0) {
                let vs = (j * n) as u32 + s;
                let slot = self.egress_slot(vs);
                self.s.hot[slot].sflags |= F_EGRESS;
                *self.s.sflags.get_mut(vs, 0) |= F_EGRESS;
                self.s.egress[slot] = self.s.egress[slot].min(secs);
            }
        }
        let ok = |w: Option<Secs>| w.filter(|&w| w >= 0).unwrap_or(INF);
        if let (Some(first), Some(last)) = (vias.first(), vias.last()) {
            (self.w0, self.to_dest) = (ok(first.from_origin), ok(last.to_dest));
            self.min_egress = self.min_egress.min(self.to_dest);
        }
    }

    fn start_layers(
        &self,
        s: StopIdx,
        first: usize,
    ) -> std::iter::Take<std::iter::Skip<std::array::IntoIter<(usize, Secs, bool), L>>> {
        let (n, mut v) = (self.s.n_stops, [(first, 0, true); L]);
        let (mut j, mut extra) = (first, 0);
        while j + 1 < self.nl && self.s.sflags.get((j * n) as u32 + s) & F_VIA != 0 {
            v[j].2 = self.stays[j] > 0;
            extra += self.stays[j];
            j += 1;
            v[j] = (j, extra, true);
        }
        v.into_iter().skip(first).take(j + 1 - first)
    }

    fn reset(&mut self) {
        let s = &mut *self.s;
        for &st in &s.touched {
            *s.stop_slot.get_existing_mut(st) = NONE;
            *s.sflags.get_existing_mut(st) = 0;
        }
        s.touched.clear();
        s.stop_slot.trim();
        s.sflags.trim();
        s.queue_pos.trim();
        if s.hot.len() > MAX_KEEP_SLOTS {
            trim_slots(&mut s.hot);
            trim_slots(&mut s.lab);
            trim_slots(&mut s.par);
        }
        s.egress.clear();
        s.acc_stops.clear();
        s.marked.clear();
        s.improved.clear();
        s.boards.clear();
        s.seeds.clear();
        s.cont_done.clear();
        if s.touched.capacity() > MAX_KEEP_SLOTS * 2 {
            s.touched.shrink_to(MAX_KEEP_SLOTS);
        }
        if s.boards.capacity() > MAX_KEEP_BOARDS {
            s.boards.shrink_to(MAX_KEEP_BOARDS);
        }
        if s.cont_done.capacity() > 4096 {
            s.cont_done.shrink_to(1024);
        }
        s.kept.set(s.heap_bytes());
    }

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
            lay: 0,
            blay: 0,
            vstart: false,
        }
    }

    #[inline]
    fn rec(&mut self, cur: &mut Cur<'a>) -> u32 {
        if cur.rec == NONE {
            cur.rec = self.s.boards.len() as u32;
            self.s.boards.push(Board {
                trip: cur.trip,
                prev: cur.prev,
                pos: cur.pos,
                day: cur.day,
                bits: lv(cur.blay, cur.vstart) << 1 | cur.onboard as u8,
            });
        }
        cur.rec
    }

    #[inline]
    fn pat_back(&self, d: usize, p: PatternIdx) -> Option<Secs> {
        self.bounds[d].pattern(p).map(|b| b.min(self.max_delay))
    }
    #[inline]
    fn stop_back(&self, d: usize, s: StopIdx) -> Option<Secs> {
        self.bounds[d].stop(s).map(|b| b.min(self.max_delay))
    }
    #[inline]
    fn earliest(&self, h: &PatDays, p: PatternIdx, i: usize, t: Secs, before: Secs) -> Option<Cur<'a>> {
        count!(5);
        let ((pmin, pmax), wraps, mut best_dep, mut best) = ((h.min, h.max), h.wraps(), before, None);
        for d in 0..3usize {
            let (shift, date) = (self.days.shift(d as i32 - 1), self.q.date + d as Date - 1);
            let live_check = self.live.and_then(|lv| {
                let back = self.pat_back(d, p)?;
                let lo = t.saturating_sub(back);
                if pmax + shift < lo {
                    return Some((lv, back, 0, true));
                }
                let early = self.bounds[d].early(p);
                let hi = best_dep.saturating_add(early);
                if pmin + shift >= hi {
                    return Some((lv, back, early, true));
                }
                let (slo, shi) = (sub_shift(lo, shift), sub_shift(hi, shift));
                self.bounds[d].pat_has_live(p, slo, shi).then_some((lv, back, early, false))
            });
            if let Some((lv, back, early, skip_day)) = live_check {
                if skip_day {
                    continue;
                }
                let lo = t.saturating_sub(back);
                let col = self.days.column(self.tt, h, p, d, i);
                let target = sub_shift(lo, shift);
                let mut first_slot = None;
                for j in col.first_at(target)..col.trips.len() {
                    let sd = col.at(j) + shift;
                    if sd >= best_dep.saturating_add(early) {
                        break;
                    }
                    let l = lv.trip(date, col.trips[j]);
                    let Some(ld) = live_dep(l, i, sd) else { continue };
                    if ld >= t {
                        let slot = *first_slot.get_or_insert(j);
                        if ld < best_dep {
                            (best_dep, best) = (ld, Some((col.trips[j], d, slot, l)));
                        }
                    }
                }
            } else {
                if pmax + shift < t {
                    continue;
                }
                if pmin + shift >= best_dep {
                    if self.live.is_none() {
                        break;
                    }
                    continue;
                }
                let col = self.days.column(self.tt, h, p, d, i);
                let target = sub_shift(t, shift);
                let j = col.first_at(target);
                if j < col.trips.len() {
                    let dep = col.at(j) + shift;
                    if dep < best_dep {
                        (best_dep, best) = (dep, Some((col.trips[j], d, j, None)));
                    }
                    if !wraps {
                        if self.live.is_none() {
                            break;
                        }
                        if d + 1 < 3 {
                            let next_shift = self.days.shift(d as i32);
                            let next_early = self.bounds[d + 1].early(p);
                            if pmin + next_shift - next_early >= best_dep {
                                break;
                            }
                        }
                    }
                }
            }
        }
        best.map(|(trip, d, j, live)| {
            if d == 0 {
                self.eve.set(true);
            }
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
                lay: 0,
                blay: 0,
                vstart: false,
            }
        })
    }

    #[inline(always)]
    fn prev_dep_ge(&self, h: &PatDays, p: PatternIdx, i: usize, c: &Cur<'a>, r: Secs) -> bool {
        let d = (c.day + 1) as usize;
        if c.slot > 0 {
            return self.days.column(self.tt, h, p, d, i).at(c.slot as usize - 1) + c.shift >= r;
        }
        for dd in (0..d).rev() {
            let shift = self.days.shift(dd as i32 - 1);
            if h.max + shift < r {
                return false;
            }
            let col = self.days.column(self.tt, h, p, dd, i);
            if !col.trips.is_empty() {
                return col.at(col.trips.len() - 1) + shift >= r;
            }
        }
        false
    }

    fn trips_in(&self, h: &PatDays, p: PatternIdx, i: usize, lo: Secs, hi: Secs, mut f: impl FnMut(TripIdx, i8, Secs)) {
        let (pmin, pmax) = (h.min, h.max);
        for d in 0..3usize {
            let shift = self.days.shift(d as i32 - 1);
            let (back, ahead, live) =
                self.pat_back(d, p).map_or((0, 0, None), |b| (b, self.bounds[d].early(p), self.live));
            let (slo, shi) = (lo.saturating_sub(back), hi.saturating_add(ahead));
            if pmax + shift < slo || pmin + shift > shi {
                continue;
            }
            let (col, date) = (self.days.column(self.tt, h, p, d, i), self.q.date + d as Date - 1);
            let target = sub_shift(slo, shift);
            for j in col.first_at(target)..col.trips.len() {
                let sd = col.at(j) + shift;
                if sd > shi {
                    break;
                }
                let Some(ld) = live_dep(live.and_then(|l| l.trip(date, col.trips[j])), i, sd) else { continue };
                if ld >= lo && ld <= hi {
                    f(col.trips[j], d as i8 - 1, ld);
                }
            }
        }
    }

    #[inline(always)]
    fn can_reach_1_stop(&self, s: StopIdx) -> bool {
        let st = self.rt.lb_graph.st[s as usize] as usize;
        ((self.can_reach_1[st >> 6] >> (st & 63)) & 1) != 0
    }

    #[inline(always)]
    fn can_board_1_stop(&self, s: StopIdx) -> bool {
        let st = self.rt.lb_graph.st[s as usize] as usize;
        ((self.can_board_1[st >> 6] >> (st & 63)) & 1) != 0
    }

    #[inline(always)]
    #[allow(clippy::too_many_arguments)]
    fn try_arrive<const N: usize>(
        &mut self,
        k: usize,
        off: u32,
        s: StopIdx,
        sf: u8,
        a: Secs,
        cur: &mut Cur<'a>,
        i: usize,
    ) -> (u32, bool) {
        let terminal = sf & (F_EGRESS | F_VIA) != 0;
        if !terminal {
            let need_k = if N == 1 && self.has_direct_bits && !self.can_reach_1_stop(s) { k + 2 } else { k + 1 };
            if need_k > self.rounds
                || a.saturating_add(self.margin).saturating_add(self.min_egress) >= self.target_best[need_k]
            {
                return (NONE, false);
            }
        } else if a.saturating_add(self.min_egress) >= self.target_best[k] {
            return (NONE, false);
        }
        let vs = if N == 1 { s } else { off + s };
        let (slot, loaded) = if sf & F_SLOT != 0 { (self.s.stop_slot.get(vs), true) } else { (NONE, false) };
        let slot = self.arrive_checked::<N>(k, off, s, slot, terminal, a, cur, i);
        (slot, loaded || slot != NONE)
    }

    /// Whether being at `vs` at `t` after `k` rides, with at least `more` to come, cannot improve any answer.
    #[inline]
    fn hopeless(&mut self, k: usize, vs: u32, t: Secs, boarding: bool, more: usize) -> bool {
        let eff_more = if self.has_direct_bits && more == 1 {
            let ok = if boarding { self.can_board_1_stop(vs) } else { self.can_reach_1_stop(vs) };
            if ok { 1 } else { 2 }
        } else {
            more
        };
        let all = k + self.q.rides.map_or(eff_more, |r| r.left(self.rt, vs, boarding).max(eff_more));
        if all > self.rounds {
            return true;
        }
        if self.bwd_stamp != 0 && self.target_best[all] <= self.bwd_cap {
            let u = self.rt.lb_graph.st[vs as usize] as usize;
            let bw = self.bwd_w.as_deref().unwrap();
            if bw.popped[u] != self.bwd_stamp || t > bw.best[u] {
                return true;
            }
        }
        self.lb.prune(vs, t, self.target_best[all]) || self.via_hopeless(vs, t, k + eff_more)
    }

    #[inline(always)]
    fn bwd_limit(&self, s: StopIdx, nk: usize) -> Secs {
        if self.bwd_stamp != 0 && nk <= self.rounds && self.target_best[nk] <= self.bwd_cap {
            let u = self.rt.lb_graph.st[s as usize] as usize;
            let bw = self.bwd_w.as_deref().unwrap();
            if bw.popped[u] == self.bwd_stamp {
                bw.best[u].saturating_add(1)
            } else {
                Secs::MIN
            }
        } else {
            INF
        }
    }

    /// Whether being in layer `j` of a place via at `t`, with at least `m` rides once there, can only reach the place after
    /// an arrival already there with at most `m` rides. The place is the only way out of the layer, such an arrival would be
    /// dropped (`via_arrived`), and `vlb` never overestimates. Strictly after, so a pruned label never ties at the place: then
    /// it, and all that would follow from it, is on the way to no answer. Only the order patterns are scanned in can change by it,
    /// and with it which of two journeys with equal times and changes is found first.
    #[inline]
    fn via_hopeless(&mut self, vs: u32, t: Secs, m: usize) -> bool {
        let j = vs as usize / self.s.n_stops;
        if self.nl == 1 || j + 1 >= self.nl || self.places & (1 << j) == 0 {
            return false;
        }
        #[cfg(test)]
        if VIA_PRUNES.get().is_none() {
            return false;
        }
        let cut = self.vbest[j][..=m].iter().map(|b| b[0].0).min().unwrap();
        let pruned = self.vlb[j].prune(vs, t, cut.saturating_add(1));
        #[cfg(test)]
        VIA_PRUNES.set(VIA_PRUNES.get().map(|n| n + pruned as u64));
        pruned
    }

    #[inline]
    #[allow(clippy::too_many_arguments)]
    fn arrive_checked<const N: usize>(
        &mut self,
        k: usize,
        off: u32,
        stop: StopIdx,
        mut slot: u32,
        terminal: bool,
        a: Secs,
        cur: &mut Cur<'a>,
        pos: usize,
    ) -> u32 {
        if slot != NONE {
            let (s, si) = (&mut *self.s, slot as usize);
            let st = &mut s.hot[si].star_ride;
            if st.stamp != self.ride_stamp {
                *st = Star { v: s.lab[si][..=k].iter().map(|l| l.ride).min().unwrap(), stamp: self.ride_stamp };
            }
            if a >= st.v {
                return slot;
            }
        }
        let is_hopeless = if terminal {
            self.hopeless(k, off + stop, a, false, 0)
        } else {
            self.hopeless(k, off + stop, a.saturating_add(self.margin), false, 1)
        };
        if is_hopeless {
            return slot;
        }
        let vs = if N == 1 { stop } else { off + stop };
        if slot == NONE {
            slot = self.s.alloc_slot(vs);
        }
        let si = slot as usize;
        self.s.hot[si].star_ride = Star { v: a, stamp: self.ride_stamp };
        count!(8);
        let rec = self.rec(cur);
        let s = &mut *self.s;
        (s.lab[si][k].ride, s.par[si].board[k], s.par[si].pos[k]) = (a, rec, pos as u16);
        let fl = s.hot[si].sflags;
        if fl & F_IMPROVED == 0 {
            s.hot[si].sflags = fl | F_IMPROVED;
            s.improved.push((vs, slot));
        }
        if fl & F_EGRESS != 0 {
            let at = a + s.egress[si];
            if N > 1 && (vs as usize) < (self.nl - 1) * s.n_stops {
                self.via_arrived(k, vs, at, fl & F_VIA != 0);
            } else if at < self.target_best[k] {
                for t in &mut self.target_best[k..] {
                    *t = (*t).min(at);
                }
                self.hits[k] = vs;
            }
        }
        if N > 1 && fl & F_VIA != 0 {
            self.via_reached(k, off, stop, a, cur, pos);
        }
        slot
    }

    fn arrive(&mut self, k: usize, off: u32, stop: StopIdx, a: Secs, cur: &mut Cur<'a>, pos: usize) {
        let sf = self.s.sflags.get(off + stop);
        let terminal = sf & (F_EGRESS | F_VIA) != 0;
        if !terminal {
            if k >= self.rounds
                || a.saturating_add(self.margin).saturating_add(self.min_egress) >= self.target_best[k + 1]
            {
                return;
            }
        } else if a.saturating_add(self.min_egress) >= self.target_best[k] {
            return;
        }
        let slot = self.s.stop_slot.get(off + stop);
        self.arrive_checked::<L>(k, off, stop, slot, terminal, a, cur, pos);
    }

    #[cold]
    #[inline(never)]
    fn via_reached(&mut self, k: usize, off: u32, stop: StopIdx, a: Secs, cur: &mut Cur<'a>, pos: usize) {
        let n = self.s.n_stops as u32;
        self.arrive(k, off + n, stop, a + self.stays[(off / n) as usize], cur, pos);
    }

    #[cold]
    #[inline(never)]
    fn via_arrived(&mut self, k: usize, vs: u32, at: Secs, own: bool) {
        let (j, o) = (vs as usize / self.s.n_stops, own as usize);
        if self.vbest[j][..=k].iter().any(|b| b[o].0 <= at) {
            return;
        }
        self.vbest[j][k][o] = (at, vs);
        self.vdirty |= 1 << j;
        if j + 2 == self.nl && self.to_dest != INF {
            let t = at + self.stays[j] + self.to_dest;
            if t < self.target_best[k] {
                for x in &mut self.target_best[k..] {
                    *x = (*x).min(t);
                }
                self.hits[k] = VIA_PAR + 2 * j as u32 + o as u32;
            }
        }
    }

    #[cold]
    #[inline(never)]
    fn via_left(&mut self, k: usize, j: usize) {
        let (n, best) = (self.s.n_stops, self.vbest[j][k].map(|b| b.0));
        for &(t, w) in self.q.via[j].leave {
            if t as usize >= n || w < 0 {
                continue;
            }
            let (b, o) = pick(best, self.s.sflags.get((j * n) as u32 + t) & F_VIA != 0);
            if b == INF {
                continue;
            }
            let (off, cand, from) =
                (((j + 1) * n) as u32, b + self.stays[j] + w + self.margin, VIA_PAR + (2 * j + o) as u32);
            self.ready_at(k, off, t, cand, from);
            self.via_walked(k, off, t, cand, from);
        }
    }

    #[inline]
    fn passed(&self, mut lay: u8, stop: StopIdx) -> u8 {
        let n = self.s.n_stops as u32;
        while self.s.sflags.get(lay as u32 * n + stop) & F_PASS != 0 {
            lay += 1;
        }
        lay
    }

    fn ready_at(&mut self, k: usize, off: u32, to: StopIdx, cand: Secs, from: StopIdx) {
        let slot = self.s.stop_slot.get(off + to);
        let best = if slot != NONE { self.ready_star(k, slot) } else { INF };
        self.set_ready::<L>(k, off, to, slot, cand, from, best);
    }

    #[cold]
    #[inline(never)]
    fn via_walked(&mut self, k: usize, mut off: u32, to: StopIdx, mut cand: Secs, from: StopIdx) {
        let n = self.s.n_stops as u32;
        while self.s.sflags.get(off + to) & F_VIA != 0 {
            cand += self.stays[(off / n) as usize];
            off += n;
            self.ready_at(k, off, to, cand, from);
        }
    }

    #[inline]
    fn ready_star(&mut self, k: usize, slot: u32) -> Secs {
        let (s, si) = (&mut *self.s, slot as usize);
        let st = &mut s.hot[si].star_ready;
        if st.stamp != self.ready_stamp {
            *st = Star { v: s.lab[si][..=k].iter().map(|l| l.ready).min().unwrap(), stamp: self.ready_stamp };
        }
        st.v
    }

    #[inline]
    #[allow(clippy::too_many_arguments)]
    fn set_ready<const N: usize>(
        &mut self,
        k: usize,
        off: u32,
        to: StopIdx,
        mut to_slot: u32,
        cand: Secs,
        from: StopIdx,
        best: Secs,
    ) {
        if cand >= best
            || cand.saturating_add(self.min_egress) >= self.target_best[k + 1]
            || self.hopeless(k, off + to, cand, true, 1)
        {
            return;
        }
        count!(10);
        let to = if N == 1 { to } else { off + to };
        if to_slot == NONE {
            to_slot = self.s.alloc_slot(to);
        }
        let (ti, s) = (to_slot as usize, &mut *self.s);
        (s.hot[ti].star_ready, s.lab[ti][k].ready, s.par[ti].from[k]) =
            (Star { v: cand, stamp: self.ready_stamp }, cand, from);
        let fl = s.hot[ti].sflags;
        if fl & F_MARKED == 0 {
            s.hot[ti].sflags = fl | F_MARKED;
            *s.sflags.get_mut(to, 0) |= F_MARKED;
            s.marked.push((to, to_slot));
            s.hot[ti].bound = best;
        }
    }

    fn ride<const N: usize>(&mut self, k: usize, cur: &mut Cur<'a>, from: usize) {
        if cur.day < 0 {
            self.eve.set(true);
        }
        let pat = &self.patterns[self.trips[cur.trip as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times);
        let mut lo = if N == 1 { 0 } else { cur.lay as u32 * self.s.n_stops as u32 };
        count!(7, n - from - 1);
        for i in from + 1..n {
            let (s, sf) = (stops[i], self.s.sflags.get(lo + stops[i]));
            let (slot, loaded) = if flags[i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                self.try_arrive::<N>(k, lo, s, sf, cur.arr(times, i), cur, i)
            } else {
                (NONE, false)
            };
            if k >= 2 && sf & F_ACCESS != 0 {
                let sl = if loaded { slot } else { self.s.stop_slot.get(lo + s) };
                if sl != NONE && self.walkable(sl, flags[i], cur, i, n) {
                    return;
                }
            }
            if N > 1 && !cur.skipped(i) {
                cur.lay = self.passed(cur.lay, s);
                lo = cur.lay as u32 * self.s.n_stops as u32;
            }
        }
        self.follow::<N>(k, cur);
    }

    #[inline]
    fn walkable(&self, slot: u32, flag: u8, cur: &Cur<'a>, i: usize, n: usize) -> bool {
        i + 1 < n
            && flag & FLAG_NO_PICKUP == 0
            && !cur.skipped(i)
            && cur.dep(self.times, i) >= self.s.lab[slot as usize][0].ready
    }

    fn follow<const N: usize>(&mut self, k: usize, cur: &mut Cur<'a>) {
        if !self.rt.trip_has_cont(cur.trip) {
            return;
        }
        let tt = self.tt;
        let n = tt.patterns[tt.trips[cur.trip as usize].pattern as usize].n_stops as usize;
        let arrival = cur.arr(self.times, n - 1);
        if cur.skipped(n - 1) || arrival.saturating_add(self.min_egress) >= self.target_best[k] {
            return;
        }
        let (date_a, sched_arr) = (self.q.date + cur.day as Date, tt.times[cur.base + 2 * (n - 1)] + cur.t0);
        for c in tt.continuations_from(cur.trip) {
            let b = c.to;
            let pb = &tt.patterns[tt.trips[b as usize].pattern as usize];
            if (c.service != NONE && !tt.service_active(c.service, date_a)) || pb.n_stops < 2 {
                continue;
            }
            let TripTimes { off, start } = tt.trip_times[b as usize];
            let (base, dep0) = (off as usize, tt.times[off as usize + 1] + start);
            let Some(day) = [0, 1, -1].into_iter().find_map(|dd| {
                let day = cur.day as i32 + dd;
                (day.abs() <= MAX_DAY as i32
                    && tt.trip_active(b, date_a + dd)
                    && (0..=MAX_CONT_GAP).contains(&(dep0 + self.days.shift(day) - sched_arr)))
                .then_some(day as i8)
            }) else {
                continue;
            };
            let live: Option<&'a dyn LiveView> = self.live;
            let live_b = live.and_then(|l| l.trip(self.q.date + day as Date, b));
            let shift = self.days.shift(day as i32);
            if live_b.is_some_and(|l| l.is_skipped(0))
                || dep0 + shift + live_b.map_or(0, |l| l.dep_delay_at(0)) < arrival
            {
                continue;
            }
            let lay = if N == 1 { 0 } else { self.passed(cur.lay, tt.pattern_stops[pb.stops_off as usize]) };
            let key = (b, day + 8 * lay as i8);
            if self.s.cont_done.get(&key).is_some_and(|&done| done as usize <= k) {
                continue;
            }
            self.s.cont_done.insert(key, k as u8);
            if cur.day < 0 {
                self.eve.set(true);
            }
            let prev = self.rec(cur);
            let mut child = Cur {
                base,
                shift,
                t0: start + shift,
                live: live_b,
                trip: b,
                rec: NONE,
                prev,
                slot: NONE,
                pos: 0,
                day,
                onboard: false,
                lay,
                blay: cur.blay,
                vstart: false,
            };
            self.ride::<N>(k, &mut child, 0);
        }
    }

    fn leave<const N: usize>(&mut self, k: usize, c: &mut Cur<'a>, stops: &[StopIdx], i: usize) {
        if N > 1 && self.rt.trip_has_cont(c.trip) {
            for (p, &s) in stops.iter().enumerate().skip(i) {
                if !c.skipped(p) {
                    c.lay = self.passed(c.lay, s);
                }
            }
        }
        self.follow::<N>(k, c);
    }

    // Scheduled order holds within a service day, not across midnight.
    // Even a slower trip can be the only one that continues beyond the pattern.
    fn needs_alternatives(&self, h: &PatDays, p: PatternIdx) -> bool {
        h.through || h.wraps() || (self.live.is_some() && (0..3).any(|d| self.pat_back(d, p).is_some()))
    }

    /// A trip already boarded upstream is still a useful comparison at a
    /// marked stop, but its departure there is no upper bound on a faster ride.
    fn ride_alternatives<const N: usize>(
        &mut self,
        k: usize,
        h: &PatDays,
        p: PatternIdx,
        i: usize,
        first: &Cur<'a>,
        ready: std::ops::Range<Secs>,
    ) {
        if ready.start >= ready.end.min(self.target_best[k]) {
            return;
        }
        let pat = &self.patterns[p as usize];
        let rest = i + 1..pat.n_stops as usize;
        let through = h.through;
        let last = rest.end - 1;
        // A transfer ride stops at a walkable pickup. In a window search the
        // departure there may be too late to have been seeded from the origin.
        let ride_end = |e: &Self, c: &Cur<'_>| {
            if k >= 2 && e.q.window > 0 && first.lay == 0 {
                for j in i + 1..last {
                    let pos = pat.stops_off as usize + j;
                    let s = e.pattern_stops[pos];
                    let sf = e.s.sflags.get(s);
                    if sf & F_ACCESS != 0 && e.walkable(e.s.stop_slot.get(s), e.pattern_flags[pos], c, j, rest.end) {
                        return j;
                    }
                    if sf & F_PASS != 0 && !c.skipped(j) {
                        break;
                    }
                }
            }
            last
        };
        let first_end = ride_end(self, first);
        let complete = |c: &Cur<'_>| !c.live.is_some_and(|l| l.any_skipped_after(i));
        // A trip cannot arrive before boarding, so only a complete ride
        // bounds alternative departures by its final arrival.
        let mut limit = if first_end == last && complete(first) { first.arr(self.times, last) } else { ready.end };
        let only_live_can_beat =
            !through && !h.wraps() && first.live.is_none() && first_end == last && i == first.pos as usize;
        for d in 0..3 {
            let day = d as i8 - 1;
            let shift = self.days.shift(day as i32);
            let (back, early) = self.pat_back(d, p).map_or((0, 0), |b| (b, self.bounds[d].early(p)));
            let lo = sub_shift(ready.start.saturating_sub(back), shift);
            let before = if through { ready.end } else { ready.end.min(limit) };
            let hi_cut = before.min(self.target_best[k]);
            if h.max < lo || h.min + shift - early >= hi_cut {
                continue;
            }
            if only_live_can_beat
                && !self.bounds[d].pat_has_live(p, lo, sub_shift(hi_cut.saturating_add(early), shift))
            {
                continue;
            }
            let col = self.days.column(self.tt, h, p, d, i);
            let start = if day == first.day && i == first.pos as usize && first.slot != NONE {
                first.slot as usize
            } else {
                col.first_at(lo)
            };
            let mut reference = *first;
            let mut end = first_end;
            let mut scheduled = false;
            for j in start..col.trips.len() {
                let earliest_dep = col.at(j) + shift - early;
                let cutoff = before.min(self.target_best[k]);
                if earliest_dep >= cutoff {
                    break;
                }
                let trip = col.trips[j];
                if trip == first.trip && day == first.day {
                    scheduled |= first.live.is_none() && first_end == last;
                    continue;
                }
                // Within this service day, later scheduled rides cannot
                // overtake a boardable scheduled ride. Live ones still can.
                let continues = through && self.rt.trip_has_cont(trip);
                if earliest_dep >= limit || (scheduled && early == 0) {
                    if !through {
                        break;
                    }
                    if !continues {
                        continue;
                    }
                }
                let mut c = self.inst(trip, day, i as u16);
                let dominated = earliest_dep >= limit || (scheduled && c.live.is_none());
                if dominated && !continues {
                    continue;
                }
                if c.skipped(i) || !(ready.start..cutoff).contains(&c.dep(self.times, i)) {
                    continue;
                }
                let improves = !dominated
                    && rest.clone().any(|j| {
                        !c.skipped(j)
                            && (j > end || reference.skipped(j) || c.arr(self.times, j) < reference.arr(self.times, j))
                    });
                // A later trip skipping a walkable pickup can reach stops beyond it.
                let reaches = if improves || c.live.is_none() { ride_end(self, &c) } else { i };
                scheduled |= c.live.is_none() && reaches == last;
                (c.lay, c.blay, c.vstart) = (first.lay, first.lay, first.vstart);
                if improves {
                    // A partial ride still bounds the stops it serves, even during a shared closure.
                    reference = c;
                    end = reaches;
                    if end == last && complete(&c) {
                        limit = limit.min(c.arr(self.times, last));
                    }
                    self.ride::<N>(k, &mut c, i);
                } else if continues && c.arr(self.times, last) < self.target_best[k] {
                    // Keep the original boarding for reconstruction, but only visit vias en route.
                    self.leave::<N>(k, &mut c, self.tt.pattern_stops(p), i + 1);
                }
            }
        }
    }

    #[inline(never)]
    fn scan_pattern(&mut self, k: usize, p: PatternIdx, start: usize) {
        let pat = &self.patterns[p as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times);
        let h = &self.days.pat_of(&self.rt.pat_meta, p);
        if h.mode & self.q.modes == 0 {
            return;
        }
        let check_others = self.needs_alternatives(h, p);
        let plain = !h.wraps();
        let p_direct_end = if self.has_direct_bits { self.direct_end[p as usize] as usize } else { usize::MAX };
        count!(3);
        count!(4, n - start);
        let mut i = start;
        'outer: while i < n {
            let mut c = loop {
                if i + 1 >= n {
                    return;
                }
                let (s, f) = (stops[i], flags[i]);
                if f & FLAG_NO_PICKUP == 0 && self.s.sflags.get(s) & F_MARKED != 0 {
                    let si = self.s.stop_slot.get(s) as usize;
                    let nk = if self.has_direct_bits && i >= p_direct_end { k + 1 } else { k };
                    let cap_hi = if nk > self.rounds {
                        Secs::MIN
                    } else if self.target_best[nk] < INF {
                        self.target_best[nk].saturating_sub(self.min_egress).min(self.bwd_limit(s, nk))
                    } else {
                        INF
                    };
                    let (r, upper) = (self.s.lab[si][k - 1].ready, self.s.hot[si].bound.min(cap_hi));
                    if r < upper {
                        if let Some(nc) = self.earliest(h, p, i, r, upper) {
                            count!(6);
                            let need_alts = if !check_others {
                                false
                            } else if !h.through && plain && nc.live.is_none() {
                                let hi_t = upper.min(self.target_best[k]);
                                (0..3usize).any(|d| {
                                    let Some(back) = self.pat_back(d, p) else { return false };
                                    let shift = self.days.shift(d as i32 - 1);
                                    let early = self.bounds[d].early(p);
                                    self.bounds[d].pat_has_live(
                                        p,
                                        sub_shift(r.saturating_sub(back), shift),
                                        sub_shift(hi_t.saturating_add(early), shift),
                                    )
                                })
                            } else {
                                true
                            };
                            if need_alts {
                                self.ride_alternatives::<1>(k, h, p, i, &nc, r..upper);
                            }
                            i += 1;
                            break nc;
                        }
                    }
                }
                i += 1;
            };
            while i < n {
                let (s, f) = (stops[i], flags[i]);
                let sf = self.s.sflags.get(s);
                let (slot, loaded) = if f & FLAG_NO_DROPOFF == 0 && !c.skipped(i) {
                    let a = c.arr(times, i);
                    self.try_arrive::<1>(k, 0, s, sf, a, &mut c, i)
                } else {
                    (NONE, false)
                };
                if k >= 2 && sf & F_ACCESS != 0 {
                    let sl = if loaded { slot } else { self.s.stop_slot.get(s) };
                    if sl != NONE && self.walkable(sl, f, &c, i, n) {
                        continue 'outer;
                    }
                }
                if i + 1 < n && sf & F_MARKED != 0 && f & FLAG_NO_PICKUP == 0 {
                    let si = if loaded { slot } else { self.s.stop_slot.get(s) } as usize;
                    let nk = if self.has_direct_bits && i >= p_direct_end { k + 1 } else { k };
                    let cap_hi = if nk > self.rounds {
                        Secs::MIN
                    } else if self.target_best[nk] < INF {
                        self.target_best[nk].saturating_sub(self.min_egress).min(self.bwd_limit(s, nk))
                    } else {
                        INF
                    };
                    let (r, bound) = (self.s.lab[si][k - 1].ready, self.s.hot[si].bound.min(cap_hi));
                    let upper = bound.min(times[c.base + 2 * i + 1] + c.t0);
                    let need_alts = if !check_others {
                        false
                    } else if !h.through && plain && c.live.is_none() {
                        let hi_t = bound.min(self.target_best[k]);
                        (0..3usize).any(|d| {
                            let Some(back) = self.pat_back(d, p) else { return false };
                            let shift = self.days.shift(d as i32 - 1);
                            let early = self.bounds[d].early(p);
                            self.bounds[d].pat_has_live(
                                p,
                                sub_shift(r.saturating_sub(back), shift),
                                sub_shift(hi_t.saturating_add(early), shift),
                            )
                        })
                    } else {
                        true
                    };
                    if need_alts {
                        self.ride_alternatives::<1>(k, h, p, i, &c, r..bound);
                    } else if r < upper && (!(plain && c.slot != NONE) || self.prev_dep_ge(h, p, i, &c, r)) {
                        if let Some(nc) = self.earliest(h, p, i, r, upper) {
                            self.follow::<1>(k, &mut c);
                            count!(6);
                            let nc_alts = if !check_others {
                                false
                            } else if !h.through && plain && nc.live.is_none() {
                                let hi_t = upper.min(self.target_best[k]);
                                (0..3usize).any(|d| {
                                    let Some(back) = self.pat_back(d, p) else { return false };
                                    let shift = self.days.shift(d as i32 - 1);
                                    let early = self.bounds[d].early(p);
                                    self.bounds[d].pat_has_live(
                                        p,
                                        sub_shift(r.saturating_sub(back), shift),
                                        sub_shift(hi_t.saturating_add(early), shift),
                                    )
                                })
                            } else {
                                true
                            };
                            if nc_alts {
                                self.ride_alternatives::<1>(k, h, p, i, &nc, r..upper);
                            }
                            c = nc;
                        }
                    }
                }
                i += 1;
            }
            self.follow::<1>(k, &mut c);
            return;
        }
    }

    #[inline(never)]
    fn scan_pattern_via(&mut self, k: usize, p: PatternIdx, start: usize) {
        let pat = &self.patterns[p as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times);
        let h = &self.days.pat_of(&self.rt.pat_meta, p);
        if h.mode & self.q.modes == 0 {
            return;
        }
        let check_others = self.needs_alternatives(h, p);
        let plain = !h.wraps();
        let (nl, n_st) = (self.nl, self.s.n_stops as u32);
        let mut curs: [Option<Cur<'a>>; L] = [None; L];
        count!(3);
        count!(4, n - start);
        for i in start..n {
            let (s, f) = (stops[i], flags[i]);
            for (j, cur) in curs.iter_mut().enumerate().take(nl) {
                if let Some(c) = cur.as_mut() {
                    let vs = j as u32 * n_st + s;
                    if f & FLAG_NO_DROPOFF == 0 && !c.skipped(i) {
                        self.arrive(k, vs - s, s, c.arr(times, i), c, i);
                    }
                    if k >= 2
                        && self.s.sflags.get(vs) & F_ACCESS != 0
                        && self.walkable(self.s.stop_slot.get(vs), f, c, i, n)
                    {
                        *cur = None;
                    }
                }
            }
            for j in 0..nl - 1 {
                if self.s.sflags.get(j as u32 * n_st + s) & F_PASS == 0 {
                    continue;
                }
                let Some(mut c) = curs[j].take_if(|c| !c.skipped(i)) else { continue };
                c.lay += 1;
                let mut left = match &curs[j + 1] {
                    // Live rides can change order again. Keep the existing cursor
                    // scanning and finish the incoming ride from its original boarding.
                    Some(o) if c.day != o.day || c.live.is_some() || o.live.is_some() => {
                        c.lay = self.passed(c.lay, s);
                        self.ride::<L>(k, &mut c, i);
                        continue;
                    }
                    Some(o) if o.arr(times, i) <= c.arr(times, i) => c,
                    _ => match curs[j + 1].replace(c) {
                        Some(o) => o,
                        None => continue,
                    },
                };
                self.leave::<L>(k, &mut left, stops, i);
            }
            if i + 1 == n || f & FLAG_NO_PICKUP != 0 {
                continue;
            }
            for (j, cur) in curs.iter_mut().enumerate().take(nl) {
                let vs = j as u32 * n_st + s;
                if self.s.sflags.get(vs) & F_MARKED == 0 {
                    continue;
                }
                let si = self.s.stop_slot.get(vs) as usize;
                let (r, bound) = (self.s.lab[si][k - 1].ready, self.s.hot[si].bound);
                let again = j > 0 && self.s.sflags.get(vs - n_st) & F_VIA != 0;
                if check_others {
                    if let Some(c) = cur.as_mut() {
                        // Alternatives skip this trip. Prefer boarding it at the via to riding past and back.
                        if again && !c.skipped(i) && (r..bound).contains(&c.dep(times, i)) {
                            *c = Cur { pos: i as u16, blay: j as u8, rec: NONE, slot: NONE, ..*c };
                        }
                        self.ride_alternatives::<L>(k, h, p, i, c, r..bound);
                        continue;
                    }
                }
                let upper = cur.as_ref().map_or(bound, |c| bound.min(c.dep(times, i) + again as Secs));
                let worth = match cur {
                    Some(c) if plain && c.slot != NONE && !again => self.prev_dep_ge(h, p, i, c, r),
                    _ => true,
                };
                if r < upper && worth {
                    if let Some(mut nc) = self.earliest(h, p, i, r, upper) {
                        (nc.lay, nc.blay) = (j as u8, j as u8);
                        if let Some(mut old) = cur.take() {
                            self.leave::<L>(k, &mut old, stops, i);
                        }
                        count!(6);
                        if check_others {
                            self.ride_alternatives::<L>(k, h, p, i, &nc, r..bound);
                        }
                        *cur = Some(nc);
                    }
                }
            }
        }
        for c in curs.iter_mut().take(nl).flatten() {
            self.follow::<L>(k, c);
        }
    }

    #[inline(never)]
    fn scan_round<const N: usize>(&mut self, k: usize) {
        self.ride_stamp = self.next_stamp();
        let (mut marked, mut queue) = (std::mem::take(&mut self.s.marked), std::mem::take(&mut self.s.queue));
        let (modes, has_live, days, tt) = (self.q.modes, self.live.is_some(), self.days, self.tt);
        count!(11, marked.len());
        let enqueue = |qp: &mut PatPos, queue: &mut Vec<PatternIdx>, p: PatternIdx, pos: u16| {
            let slot = qp.get_mut(p, u16::MAX);
            if *slot == u16::MAX {
                queue.push(p);
                *slot = pos;
            } else if pos < *slot {
                *slot = pos;
            }
        };
        timed!(
            14,
            for &(s, slot) in &marked {
                let s = if N == 1 { s } else { s % self.s.n_stops as u32 };
                let (all_len, si) = (days.boardable_len(tt, s), slot as usize);
                let ready = self.s.lab[si][k - 1].ready;
                let mut bound = self.s.hot[si].bound;
                if N == 1 && self.has_direct_bits {
                    let cap_non_direct = if k + 1 > self.rounds {
                        Secs::MIN
                    } else if self.target_best[k + 1] < INF {
                        self.target_best[k + 1].saturating_sub(self.min_egress).min(self.bwd_limit(s, k + 1))
                    } else {
                        INF
                    };
                    let cap_direct = if !self.can_board_1_stop(s) {
                        Secs::MIN
                    } else if self.target_best[k] < INF {
                        self.target_best[k].saturating_sub(self.min_egress).min(self.bwd_limit(s, k))
                    } else {
                        INF
                    };
                    let cap_any = cap_non_direct.max(cap_direct);
                    bound = bound.min(cap_any);
                    if ready >= bound {
                        continue;
                    }
                    // When only a direct-to-egress ride can beat `target_best[k]` (e.g. `target_best[2] >> target_best[3]`),
                    // skip every non-direct pattern at this stop!
                    if ready >= cap_non_direct {
                        days.for_each_boardable_in(
                            tt,
                            &self.rt.pat_meta,
                            s,
                            modes,
                            ready,
                            bound,
                            has_live,
                            Some(&self.direct_end),
                            |p, pos| enqueue(&mut self.s.queue_pos, &mut queue, p, pos),
                        );
                        continue;
                    }
                } else if N == 1 {
                    let cap_hi = if self.target_best[k] < INF {
                        self.target_best[k].saturating_sub(self.min_egress).min(self.bwd_limit(s, k))
                    } else {
                        INF
                    };
                    bound = bound.min(cap_hi);
                    if ready >= bound {
                        continue;
                    }
                } else if ready >= bound {
                    continue;
                }
                let mut listed =
                    !(N == 1 && self.has_direct_bits)
                        && bound != INF
                        && all_len > 1
                        && (!crate::COMPACT || all_len >= 24 || days.days[1].has_stop_departures(s));
                if listed {
                    let (mut budget, list) = (2 * all_len + 8, tt.stop_patterns(s));
                    'days: for d in 0..3usize {
                        let (day, shift) = (&days.days[d], days.shift(d as i32 - 1));
                        let (lo_t, hi_t) = if has_live {
                            let (back, ahead) =
                                self.stop_back(d, s).map_or((0, 0), |b| (b, self.bounds[d].early_departure(s)));
                            (ready.saturating_sub(back), bound.saturating_add(ahead))
                        } else {
                            (ready, bound)
                        };
                        if day.t_max.saturating_add(shift) < lo_t || day.t_min.saturating_add(shift) >= hi_t {
                            continue;
                        }
                        let Some(deps) = day.stop_departures(tt, s) else {
                            listed = false;
                            break;
                        };
                        let from =
                            ((lo_t as i64 - shift as i64).clamp(0, (MAX_PACKED_TIME - 1) as i64) as u32) << ENT_BITS;
                        for &x in &deps[deps.partition_point(|&x| x < from)..] {
                            if (x >> ENT_BITS) as Secs + shift >= hi_t {
                                break;
                            }
                            if budget == 0 {
                                listed = false;
                                break 'days;
                            }
                            budget -= 1;
                            count!(2);
                            let (p, pos) = list[(x & ((1 << ENT_BITS) - 1)) as usize];
                            enqueue(&mut self.s.queue_pos, &mut queue, p, pos);
                        }
                    }
                }
                if !listed {
                    count!(2, all_len);
                    days.for_each_boardable_in(
                        tt,
                        &self.rt.pat_meta,
                        s,
                        modes,
                        ready,
                        bound,
                        has_live,
                        None,
                        |p, pos| enqueue(&mut self.s.queue_pos, &mut queue, p, pos),
                    );
                }
            }
        );
        #[cfg(test)]
        if ORDERED.get() {
            queue.sort_unstable();
        }
        timed!(
            15,
            for &p in &queue {
                let start = std::mem::replace(self.s.queue_pos.get_existing_mut(p), u16::MAX);
                if N == 1 {
                    self.scan_pattern(k, p, start as usize);
                } else {
                    self.scan_pattern_via(k, p, start as usize);
                }
            }
        );
        for &(st, slot) in &marked {
            *self.s.sflags.get_existing_mut(st) &= !F_MARKED;
            self.s.hot[slot as usize].sflags &= !F_MARKED;
        }
        queue.clear();
        self.s.queue = queue;
        debug_assert!(self.s.marked.is_empty());
        marked.clear();
        self.s.marked = marked;
    }

    fn transfers<const N: usize>(&mut self, k: usize) {
        let mut improved = std::mem::take(&mut self.s.improved);
        #[cfg(test)]
        let ordered = ORDERED.get();
        #[cfg(not(test))]
        let ordered = false;
        if ordered {
            improved.sort_unstable();
        } else if N == 1 && improved.len() > 8 {
            let lab = &self.s.lab;
            improved.sort_unstable_by_key(|&(_, slot)| lab[slot as usize][k].ride);
        }
        let (onward, n_stops) = (k < self.rounds, self.s.n_stops);
        self.ready_stamp = self.next_stamp();
        let fp_slices = self.fp.map(|fp| (fp.off.as_slice(), fp.edges.as_slice()));
        let (speed, max_walk) = (self.speed, self.q.max_walk);
        for &(vs, slot) in &improved {
            let si = slot as usize;
            self.s.hot[si].sflags &= !F_IMPROVED;
            if !onward {
                continue;
            }
            let s = if N == 1 { vs } else { vs % n_stops as u32 };
            let off = vs - s;
            let a = self.s.lab[si][k].ride + self.margin;
            let reach_k = if N == 1 && self.has_direct_bits && !self.can_reach_1_stop(s) { k + 2 } else { k + 1 };
            if reach_k > self.rounds
                || a.saturating_add(self.min_egress) >= self.target_best[reach_k]
                || self.hopeless(k, vs, a, false, 1)
            {
                continue;
            }
            let best = self.ready_star(k, slot);
            self.set_ready::<N>(k, off, s, slot, a, vs, best);
            if let Some((fp_off, fp_edges)) = fp_slices {
                for &e in &fp_edges[fp_off[s as usize] as usize..fp_off[s as usize + 1] as usize] {
                    if e.to == s || e.to as usize >= n_stops || e.fix_s as Secs > max_walk {
                        continue;
                    }
                    let board_k =
                        if N == 1 && self.has_direct_bits && !self.can_board_1_stop(e.to) { k + 2 } else { k + 1 };
                    if board_k > self.rounds || a.saturating_add(self.min_egress) >= self.target_best[board_k] {
                        continue;
                    }
                    let bwd_lim = if N == 1 { self.bwd_limit(e.to, board_k) } else { INF };
                    let a_fix = a.saturating_add(e.fix_s as Secs);
                    if a_fix >= bwd_lim || a_fix.saturating_add(self.min_egress) >= self.target_best[board_k] {
                        continue;
                    }
                    let w = if e.var_m == 0 { e.fix_s as Secs } else { ceil_walk_secs(e.var_m, e.fix_s, speed) };
                    if w > max_walk {
                        continue;
                    }
                    count!(9);
                    let cand = a + w;
                    if cand >= bwd_lim || cand.saturating_add(self.min_egress) >= self.target_best[board_k] {
                        continue;
                    }
                    let to_slot = self.s.stop_slot.get(off + e.to);
                    let best = if to_slot != NONE { self.ready_star(k, to_slot) } else { INF };
                    if cand < best {
                        self.set_ready::<N>(k, off, e.to, to_slot, cand, vs, best);
                    }
                    if N > 1 && self.s.sflags.get(off + e.to) & F_VIA != 0 {
                        self.via_walked(k, off, e.to, cand, vs);
                    }
                }
            }
        }
        improved.clear();
        self.s.improved = improved;
        if N > 1 {
            let mut d = std::mem::take(&mut self.vdirty);
            while onward && d != 0 {
                let j = d.trailing_zeros() as usize;
                d &= d - 1;
                self.via_left(k, j);
            }
        }
    }

    fn rounds_from<const N: usize>(&mut self, first: usize) {
        let mut k = first;
        while k <= self.rounds && !self.s.marked.is_empty() {
            self.scan_round::<N>(k);
            timed!(16, self.transfers::<N>(k));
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

    /// The label slots of the access stops, in every layer a journey can start in, with the way there.
    fn access_slots(&mut self) -> Vec<(u32, Secs)> {
        let mut slots = Vec::with_capacity(self.s.acc_stops.len());
        for n in 0..self.s.acc_stops.len() {
            let (s, _, a, late) = self.s.acc_stops[n];
            if late > 0 {
                continue;
            }
            for (layer, extra, _) in self.start_layers(s, 0) {
                let vs = (layer * self.s.n_stops) as u32 + s;
                let mut slot = self.s.stop_slot.get(vs);
                if slot == NONE {
                    slot = self.s.alloc_slot(vs);
                }
                slots.push((slot, a + extra));
            }
        }
        slots
    }

    #[inline]
    fn ride_seed<const N: usize>(&mut self, sd: &Seed) {
        let mut cur = self.inst(sd.trip, sd.day, sd.pos);
        if N > 1 {
            (cur.lay, cur.blay, cur.vstart) = (sd.lv >> 1, sd.lv >> 1, sd.lv & 1 != 0);
        }
        let first = cur;
        self.ride::<N>(1, &mut cur, sd.pos as usize);
        if self.q.window <= 0 {
            let p = self.trips[sd.trip as usize].pattern;
            let h = &self.days.pat_of(&self.rt.pat_meta, p);
            if self.needs_alternatives(h, p) {
                self.ride_alternatives::<N>(1, h, p, sd.pos as usize, &first, sd.tau..INF);
            }
        }
    }

    #[inline]
    fn seeds_at(&self, s: StopIdx, a: Secs, walk: Secs, layer: u8, vstart: bool, seeds: &mut Vec<Seed>) {
        let (q, window) = (self.q, self.q.window.max(0));
        let r0 = q.from.saturating_add(walk);
        self.days.for_each_boardable(self.tt, &self.rt.pat_meta, s, |p, pos, mode| {
            if mode & q.modes == 0 {
                return;
            }
            let (i, h) = (pos as usize, self.days.pat_of(&self.rt.pat_meta, p));
            if window == 0 {
                if let Some(first) = self.earliest(&h, p, i, r0, INF) {
                    seeds.push(Seed { tau: r0, trip: first.trip, pos, day: first.day, lv: lv(layer, vstart) });
                }
            } else {
                self.trips_in(&h, p, i, r0, r0.saturating_add(window), |trip, day, dep| {
                    seeds.push(Seed { tau: dep - a, trip, pos, day, lv: lv(layer, vstart) });
                });
            }
        });
    }

    fn run_seed_batch<const N: usize>(
        &mut self,
        tau: Secs,
        batch: &[Seed],
        access: &[(u32, Secs)],
        out: &mut Vec<Journey>,
    ) {
        count!(0);
        for &(slot, a) in access {
            self.s.lab[slot as usize][0].ready = tau.max(self.q.from) + a;
        }
        self.ride_stamp = self.next_stamp();
        timed!(
            13,
            for sd in batch {
                self.ride_seed::<N>(sd);
            }
        );
        timed!(16, self.transfers::<N>(1));
        self.rounds_from::<N>(2);
        timed!(17, self.collect(out));
    }

    /// Ultra-fast Phase-1 upper-bound scout BEFORE `other_seeds` runs Round 1 (< 0.15 ms):
    /// establishes a tight `ub[2..=rounds]` via direct 1-transfer meet on top `mr == 2` seeds so
    /// 80-95% of `other_seeds` are pruned before touching any stops.
    fn scout_ub_direct(
        &mut self,
        t_cur: Secs,
        direct_seeds: &[(Secs, Secs, StopIdx, TripIdx, u16, i8, Secs, Secs)],
        other_seeds: &[(Secs, Secs, StopIdx, TripIdx, u16, i8, Secs, Secs, u8)],
    ) {
        if self.rounds < 2 || !self.has_direct_bits || other_seeds.is_empty() {
            return;
        }
        let mut ub = self.target_best;
        let ref_best = ub[self.rounds].min(t_cur.saturating_add(6 * 3600));
        let lb_cap = 21_600;
        let fp_slices = self.fp.map(|fp| (fp.off.as_slice(), fp.edges.as_slice()));
        let (speed, max_walk, n_stops) = (self.speed, self.q.max_walk, self.s.n_stops);
        let mut stop_lb: FxHashMap<StopIdx, Secs> = FxHashMap::default();
        let mut best_by_trip: FxHashMap<TripIdx, (Secs, bool, TripIdx, u16, i8)> = FxHashMap::default();

        for &(dep, _, stop, trip, pos, day, ..) in direct_seeds {
            let lb = *stop_lb.entry(stop).or_insert_with(|| self.lb.lb_val(stop, lb_cap, ref_best));
            let score = dep.saturating_add(lb);
            if score < ub[2] {
                let is_trunk = (self.rt.pat_meta[self.trips[trip as usize].pattern as usize].mode & TRUNK_MODES) != 0;
                best_by_trip
                    .entry(trip)
                    .and_modify(|e| {
                        if score < e.0 {
                            *e = (score, is_trunk, trip, pos, day);
                        }
                    })
                    .or_insert((score, is_trunk, trip, pos, day));
            }
        }
        for &(dep, _, stop, trip, pos, day, _, _, mr) in other_seeds {
            if mr != 2 {
                continue;
            }
            let lb = *stop_lb.entry(stop).or_insert_with(|| self.lb.lb_val(stop, lb_cap, ref_best));
            let score = dep.saturating_add(lb);
            if score < ub[2] {
                let is_trunk = (self.rt.pat_meta[self.trips[trip as usize].pattern as usize].mode & TRUNK_MODES) != 0;
                best_by_trip
                    .entry(trip)
                    .and_modify(|e| {
                        if score < e.0 {
                            *e = (score, is_trunk, trip, pos, day);
                        }
                    })
                    .or_insert((score, is_trunk, trip, pos, day));
            }
        }
        if best_by_trip.is_empty() {
            return;
        }
        let mut all_m2: Vec<(Secs, bool, TripIdx, u16, i8)> = best_by_trip.into_values().collect();
        let mut picked: FxHashMap<TripIdx, (Secs, u16, i8)> = FxHashMap::default();
        let take_all = all_m2.len().min(16);
        if all_m2.len() > take_all {
            all_m2.select_nth_unstable_by_key(take_all - 1, |x| x.0);
        }
        for &(sc, _, tr, pos, day) in &all_m2[..take_all] {
            picked.insert(tr, (sc, pos, day));
        }
        let mut trunk_m2: Vec<(Secs, TripIdx, u16, i8)> =
            all_m2.iter().filter(|x| x.1).map(|x| (x.0, x.2, x.3, x.4)).collect();
        let take_trunk = trunk_m2.len().min(12);
        if trunk_m2.len() > take_trunk {
            trunk_m2.select_nth_unstable_by_key(take_trunk - 1, |x| x.0);
        }
        for &(sc, tr, pos, day) in &trunk_m2[..take_trunk] {
            picked.insert(tr, (sc, pos, day));
        }
        let mut m2: Vec<(Secs, TripIdx, u16, i8)> =
            picked.into_iter().map(|(tr, (sc, pos, day))| (sc, tr, pos, day)).collect();
        m2.sort_unstable_by_key(|x| x.0);

        let can_transfer_at = |e: &Self, bs: StopIdx, cand: Secs| -> bool {
            if e.s.sflags.get(bs) & F_ACCESS != 0 {
                let sl = e.s.stop_slot.get(bs);
                if sl != NONE && cand >= e.s.lab[sl as usize][0].ready {
                    return false;
                }
            }
            true
        };
        let mut tried_bs: FxHashMap<StopIdx, Secs> = FxHashMap::default();
        let mut direct_pats: Vec<(PatternIdx, u16)> = Vec::new();
        let mut bstops: Vec<(StopIdx, Secs)> = Vec::with_capacity(8);
        for &(f, trip, pos, day) in &m2 {
            if f >= ub[2] {
                break;
            }
            let cur = self.inst(trip, day, pos);
            let pat = &self.patterns[self.trips[trip as usize].pattern as usize];
            let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
            let (stops, flags, times) =
                (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times);
            for i in pos as usize + 1..n {
                if flags[i] & FLAG_NO_DROPOFF != 0 || cur.skipped(i) {
                    continue;
                }
                let s = stops[i];
                if !self.can_reach_1_stop(s) {
                    continue;
                }
                let ready = cur.arr(times, i).saturating_add(self.margin);
                if ready.saturating_add(self.min_egress) >= ub[2] {
                    continue;
                }
                bstops.clear();
                if self.can_board_1_stop(s) && can_transfer_at(self, s, ready) {
                    bstops.push((s, ready));
                }
                if let Some((fp_off, fp_edges)) = fp_slices {
                    for &e in &fp_edges[fp_off[s as usize] as usize..fp_off[s as usize + 1] as usize] {
                        if e.to == s
                            || e.to as usize >= n_stops
                            || e.fix_s as Secs > max_walk
                            || !self.can_board_1_stop(e.to)
                        {
                            continue;
                        }
                        let w = ceil_walk_secs(e.var_m, e.fix_s, speed);
                        if w <= max_walk {
                            let cand = ready.saturating_add(w);
                            if cand.saturating_add(self.min_egress) < ub[2] && can_transfer_at(self, e.to, cand) {
                                bstops.push((e.to, cand));
                            }
                        }
                    }
                }
                for &(bs, b_ready) in &bstops {
                    if tried_bs.get(&bs).is_some_and(|&prev| b_ready >= prev) {
                        continue;
                    }
                    tried_bs.insert(bs, b_ready);
                    direct_pats.clear();
                    self.days.for_each_boardable_in(
                        self.tt,
                        &self.rt.pat_meta,
                        bs,
                        self.q.modes,
                        b_ready,
                        ub[2],
                        self.live.is_some(),
                        Some(&self.direct_end),
                        |p2, pos2| direct_pats.push((p2, pos2)),
                    );
                    for &(p2, pos2) in &direct_pats {
                        let h = self.days.pat_of(&self.rt.pat_meta, p2);
                        let Some(c2) = self.earliest(&h, p2, pos2 as usize, b_ready, ub[2]) else { continue };
                        let pat2 = &self.patterns[p2 as usize];
                        let (off2, n2) = (pat2.stops_off as usize, pat2.n_stops as usize);
                        let (stops2, flags2) =
                            (&self.pattern_stops[off2..off2 + n2], &self.pattern_flags[off2..off2 + n2]);
                        for j in pos2 as usize + 1..n2 {
                            let s2 = stops2[j];
                            let sf2 = self.s.sflags.get(s2);
                            if sf2 & F_EGRESS != 0 && flags2[j] & FLAG_NO_DROPOFF == 0 && !c2.skipped(j) {
                                let slot = self.s.stop_slot.get(s2) as usize;
                                let bound = c2.arr(times, j).saturating_add(self.s.egress[slot]).saturating_add(1);
                                if bound < ub[2] {
                                    for r in 2..=self.rounds {
                                        ub[r] = ub[r].min(bound);
                                    }
                                }
                            }
                            if sf2 & F_ACCESS != 0 {
                                let sl = self.s.stop_slot.get(s2);
                                if sl != NONE && self.walkable(sl, flags2[j], &c2, j, n2) {
                                    break;
                                }
                            }
                        }
                    }
                }
            }
        }
        self.target_best = ub;
    }

    /// Ultra-lean Phase-2 trunk/direct A* scout initialized from Round-1 `self.s.marked` (~0.3-0.5 ms):
    /// only expands same-station quays + `can_board_1_stop` neighbors and trunk/direct patterns (rural bus fallback),
    /// finding tight `ub[3..=rounds]` (e.g. Basel -> Zürich -> Lugano) in <= 32 pops.
    fn scout_ub_from_marked(&mut self, t_cur: Secs, min_lb_origin: Secs) {
        use std::cmp::Reverse;
        use std::collections::BinaryHeap;

        if self.rounds < 2 || self.s.marked.is_empty() {
            return;
        }
        let mut ub = self.target_best;
        let ref_best = ub[self.rounds].min(t_cur.saturating_add(6 * 3600));
        let lb_cap = 21_600;
        let fp_slices = self.fp.map(|fp| (fp.off.as_slice(), fp.edges.as_slice()));
        let (speed, max_walk, n_stops) = (self.speed, self.q.max_walk, self.s.n_stops);
        let st_map = &self.rt.lb_graph.st;

        let can_transfer_at = |e: &Self, bs: StopIdx, cand: Secs| -> bool {
            if e.s.sflags.get(bs) & F_ACCESS != 0 {
                let sl = e.s.stop_slot.get(bs);
                if sl != NONE && cand >= e.s.lab[sl as usize][0].ready {
                    return false;
                }
            }
            true
        };

        // Tiny direct check on top 12 `can_board_1` marked stops in case Round 1 discovered a better 1-transfer stop.
        if self.has_direct_bits {
            let mut m2: Vec<(Secs, StopIdx, Secs)> = Vec::new();
            for &(s, slot) in &self.s.marked {
                if !self.can_board_1_stop(s) {
                    continue;
                }
                let ready = self.s.lab[slot as usize][1].ready;
                if ready.saturating_add(self.min_egress) >= ub[2] {
                    continue;
                }
                let lb = self.lb.lb_val(s, ub[2].saturating_sub(ready).min(lb_cap), ref_best);
                let f = ready.saturating_add(lb);
                if f < ub[2] {
                    m2.push((f, s, ready));
                }
            }
            let take = m2.len().min(12);
            if m2.len() > take {
                m2.select_nth_unstable_by_key(take - 1, |x| x.0);
                m2.truncate(take);
            }
            m2.sort_unstable_by_key(|x| x.0);
            let mut direct_pats: Vec<(PatternIdx, u16)> = Vec::new();
            for &(f, bs, b_ready) in &m2 {
                if f >= ub[2] {
                    break;
                }
                direct_pats.clear();
                self.days.for_each_boardable_in(
                    self.tt,
                    &self.rt.pat_meta,
                    bs,
                    self.q.modes,
                    b_ready,
                    ub[2],
                    self.live.is_some(),
                    Some(&self.direct_end),
                    |p2, pos2| direct_pats.push((p2, pos2)),
                );
                for &(p2, pos2) in &direct_pats {
                    let h = self.days.pat_of(&self.rt.pat_meta, p2);
                    let Some(c2) = self.earliest(&h, p2, pos2 as usize, b_ready, ub[2]) else { continue };
                    let pat2 = &self.patterns[p2 as usize];
                    let (off2, n2) = (pat2.stops_off as usize, pat2.n_stops as usize);
                    let (stops2, flags2, times) =
                        (&self.pattern_stops[off2..off2 + n2], &self.pattern_flags[off2..off2 + n2], self.times);
                    for j in pos2 as usize + 1..n2 {
                        let s2 = stops2[j];
                        let sf2 = self.s.sflags.get(s2);
                        if sf2 & F_EGRESS != 0 && flags2[j] & FLAG_NO_DROPOFF == 0 && !c2.skipped(j) {
                            let slot = self.s.stop_slot.get(s2) as usize;
                            let bound = c2.arr(times, j).saturating_add(self.s.egress[slot]).saturating_add(1);
                            if bound < ub[2] {
                                for r in 2..=self.rounds {
                                    ub[r] = ub[r].min(bound);
                                }
                            }
                        }
                        if sf2 & F_ACCESS != 0 {
                            let sl = self.s.stop_slot.get(s2);
                            if sl != NONE && self.walkable(sl, flags2[j], &c2, j, n2) {
                                break;
                            }
                        }
                    }
                }
            }
        }

        let tight_cut = t_cur.saturating_add(min_lb_origin).saturating_add(1800);
        if self.rounds < 3 || ub[self.rounds] <= tight_cut {
            self.target_best = ub;
            return;
        }

        let mut heap: BinaryHeap<Reverse<(Secs, Secs, u8, StopIdx)>> = BinaryHeap::with_capacity(64);
        let mut best_arr: FxHashMap<(StopIdx, u8), Secs> = FxHashMap::default();
        let mut best_st_init: FxHashMap<u32, (Secs, Secs, StopIdx)> = FxHashMap::default();
        for &(s, slot) in &self.s.marked {
            let ready = self.s.lab[slot as usize][1].ready;
            let nk_lim = if self.has_direct_bits && !self.can_board_1_stop(s) { 3 } else { 2 };
            if nk_lim > self.rounds || ready.saturating_add(self.min_egress) >= ub[nk_lim] {
                continue;
            }
            let need = ub[nk_lim].saturating_sub(ready).min(lb_cap);
            let lb = self.lb.lb_val(s, need, ub[nk_lim].min(ref_best));
            let f = ready.saturating_add(lb);
            if f < ub[nk_lim] {
                let st_u = st_map[s as usize];
                best_st_init
                    .entry(st_u)
                    .and_modify(|e| {
                        if (f, ready) < (e.0, e.1) {
                            *e = (f, ready, s);
                        }
                    })
                    .or_insert((f, ready, s));
            }
        }
        let mut init_list: Vec<(Secs, Secs, StopIdx)> = best_st_init.into_values().collect();
        let take = init_list.len().min(20);
        if init_list.len() > take {
            init_list.select_nth_unstable_by_key(take - 1, |x| x.0);
            init_list.truncate(take);
        }
        for (f, ready, s) in init_list {
            best_arr.insert((s, 1), ready);
            heap.push(Reverse((f, ready, 1, s)));
        }

        let init_ub_r = ub[self.rounds];
        let trunk_modes = self.q.modes & TRUNK_MODES;
        let has_live = self.live.is_some();
        let mut pops = 0usize;
        let mut best_st_pop: FxHashMap<(u32, u8), Secs> = FxHashMap::default();
        let mut board_stops: Vec<(StopIdx, Secs)> = Vec::with_capacity(16);
        let mut pats: Vec<(PatternIdx, u16)> = Vec::with_capacity(24);
        while let Some(Reverse((f, ready, k, s))) = heap.pop() {
            let nk = k as usize + 1;
            if nk > self.rounds || f >= ub[nk] {
                continue;
            }
            if best_arr.get(&(s, k)).is_some_and(|&b| ready > b) {
                continue;
            }
            let st_u = st_map[s as usize];
            if best_st_pop.get(&(st_u, k)).is_some_and(|&prev| ready >= prev.saturating_add(90)) {
                continue;
            }
            best_st_pop.entry((st_u, k)).and_modify(|p| *p = (*p).min(ready)).or_insert(ready);
            pops += 1;
            let got_better_r = ub[self.rounds] < init_ub_r;
            if pops > 32 || (got_better_r && pops >= 10) || (ub[self.rounds] <= tight_cut && pops >= 6) {
                break;
            }
            board_stops.clear();
            if k == 1 || can_transfer_at(self, s, ready) {
                board_stops.push((s, ready));
            }
            // Only intra-station quays + direct-to-egress transfer stops: catches Basel SBB Tram -> Rail and
            // Lugano Rail -> Funicular without wandering into hundreds of city bus/tram stops.
            // Note: `k == 1` stops come from `self.s.marked`, which already include Round-1 footpath transfers,
            // so never chain a second footpath when `k == 1`!
            if k >= 2 {
                if let Some((fp_off, fp_edges)) = fp_slices {
                    for &e in &fp_edges[fp_off[s as usize] as usize..fp_off[s as usize + 1] as usize] {
                        if e.to == s || e.to as usize >= n_stops || e.fix_s as Secs > max_walk {
                            continue;
                        }
                        let direct_to = self.has_direct_bits && self.can_board_1_stop(e.to);
                        if st_map[e.to as usize] != st_u && !direct_to {
                            continue;
                        }
                        let w = ceil_walk_secs(e.var_m, e.fix_s, speed);
                        if w > max_walk {
                            continue;
                        }
                        let cand = ready.saturating_add(w);
                        let bk = if self.has_direct_bits && !direct_to { nk + 1 } else { nk };
                        if bk > self.rounds || cand.saturating_add(self.min_egress) >= ub[bk] || !can_transfer_at(self, e.to, cand)
                        {
                            continue;
                        }
                        board_stops.push((e.to, cand));
                    }
                }
            }
            for &(bs, b_ready) in &board_stops {
                pats.clear();
                // Trunk modes + direct-to-egress patterns first; fall back to all allowed modes at rural non-rail stops.
                if trunk_modes != 0 {
                    self.days.for_each_boardable_in(
                        self.tt,
                        &self.rt.pat_meta,
                        bs,
                        trunk_modes,
                        b_ready,
                        ub[nk],
                        has_live,
                        None,
                        |p, pos| pats.push((p, pos)),
                    );
                }
                let non_trunk = self.q.modes & !TRUNK_MODES;
                if non_trunk != 0 && self.has_direct_bits && self.can_board_1_stop(bs) {
                    self.days.for_each_boardable_in(
                        self.tt,
                        &self.rt.pat_meta,
                        bs,
                        non_trunk,
                        b_ready,
                        ub[nk],
                        has_live,
                        Some(&self.direct_end),
                        |p, pos| pats.push((p, pos)),
                    );
                }
                if pats.is_empty() && non_trunk != 0 {
                    self.days.for_each_boardable_in(
                        self.tt,
                        &self.rt.pat_meta,
                        bs,
                        non_trunk,
                        b_ready,
                        ub[nk],
                        has_live,
                        None,
                        |p, pos| pats.push((p, pos)),
                    );
                }
                for &(p, pos) in &pats {
                    let h = self.days.pat_of(&self.rt.pat_meta, p);
                    let Some(c) = self.earliest(&h, p, pos as usize, b_ready, ub[nk]) else { continue };
                    let pat = &self.patterns[p as usize];
                    let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
                    let (stops, flags, times) =
                        (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times);
                    for i in pos as usize + 1..n {
                        let s2 = stops[i];
                        let sf = self.s.sflags.get(s2);
                        if flags[i] & FLAG_NO_DROPOFF == 0 && !c.skipped(i) {
                            let a = c.arr(times, i);
                            if sf & F_EGRESS != 0 {
                                let slot = self.s.stop_slot.get(s2) as usize;
                                let at = a.saturating_add(self.s.egress[slot]);
                                let bound = at.saturating_add(1);
                                if bound < ub[nk] {
                                    for j in nk..=self.rounds {
                                        ub[j] = ub[j].min(bound);
                                    }
                                }
                            } else if nk < self.rounds {
                                let r2 = a.saturating_add(self.margin);
                                let rk =
                                    if self.has_direct_bits && !self.can_reach_1_stop(s2) { nk + 2 } else { nk + 1 };
                                if rk <= self.rounds && r2.saturating_add(self.min_egress) < ub[rk] {
                                    let e = best_arr.entry((s2, nk as u8)).or_insert(INF);
                                    if r2 < *e {
                                        *e = r2;
                                        let need = ub[rk].saturating_sub(r2).min(lb_cap);
                                        let lb2 = self.lb.lb_val(s2, need, ub[rk].min(ref_best));
                                        let f2 = r2.saturating_add(lb2);
                                        if f2 < ub[rk] {
                                            heap.push(Reverse((f2, r2, nk as u8, s2)));
                                        }
                                    }
                                }
                            }
                        }
                        if nk >= 2 && sf & F_ACCESS != 0 {
                            let sl = self.s.stop_slot.get(s2);
                            if sl != NONE && self.walkable(sl, flags[i], &c, i, n) {
                                break;
                            }
                        }
                    }
                }
            }
        }
        self.target_best = ub;
    }

    /// Exact station-level Backward TD-A* from `egress` arriving strictly before `cap_arr`,
    /// guided by exact forward CH lower bounds `fwd_ch` from `access`.
    /// When it returns `(true, pops)`, `self.bwd_stamp` is active and `bw.popped[u] == self.bwd_stamp`
    /// with `bw.best[u]` = exact latest time at station `u` that can still reach `egress` `< cap_arr`.
    #[inline(never)]
    fn compute_bwd_bound(
        &mut self,
        t_min: Secs,
        _q_from: Secs,
        cap_arr: Secs,
        fwd_ch: &mut crate::ch::ChWork,
        ch: &crate::ch::ChGraph,
        walks: Option<&crate::lower_bounds::Walks>,
    ) -> (bool, usize) {
        let lb_graph = &self.rt.lb_graph;
        let st = &lb_graph.st;
        let n_st = lb_graph.nodes();
        let bw = self.bwd_w.get_or_insert_with(|| BWD_WORK.take());
        let stamp = bw.start(n_st, self.patterns.len());
        let max_walk = self.q.max_walk;
        let speed = self.speed;
        let margin = self.margin;
        let modes = self.q.modes;
        let tt = self.tt;
        let patterns = self.patterns;
        let pattern_stops = self.pattern_stops;
        let pattern_flags = self.pattern_flags;
        let times = self.times;
        let trip_times = self.trip_times;
        let days = self.days;
        let pat_meta = &self.rt.pat_meta;

        let max_key = cap_arr.saturating_sub(1);
        if max_key < t_min {
            self.bwd_cap = cap_arr;
            self.bwd_stamp = stamp;
            return (true, 0);
        }
        let max_dist = (max_key - t_min) as u32;

        macro_rules! push_st {
            ($u:expr, $t_u:expr) => {{
                let u = $u;
                let t_u = $t_u;
                if t_u >= t_min {
                    let ui = u as usize;
                    if bw.popped[ui] != stamp && (bw.seen[ui] != stamp || t_u > bw.best[ui]) {
                        let lb_u = fwd_ch.query_from_access(ch, u);
                        bw.seen[ui] = stamp;
                        if lb_u < INF {
                            let key = t_u.saturating_sub(lb_u);
                            if key >= t_min {
                                let dist = max_key.saturating_sub(key).max(0) as u32;
                                bw.best[ui] = t_u;
                                bw.heap.push(dist, t_u, u);
                            } else {
                                // Memoize the exact minimum `t_u` required for `u` to become viable so
                                // subsequent out-of-corridor hits reject in 1 array load without touching CH.
                                bw.best[ui] = t_min.saturating_add(lb_u).saturating_sub(1);
                            }
                        } else {
                            bw.best[ui] = INF;
                        }
                    }
                }
            }};
        }

        let n_stops = self.s.n_stops;
        for &(es, w_e) in self.q.egress {
            if (es as usize) < n_stops && w_e >= 0 {
                let t_v = max_key.saturating_sub(w_e);
                push_st!(st[es as usize], t_v);
            }
        }

        let tom_shift = days.shift(1);
        let mut pops = 0usize;
        while let Some((dist, t_v, v)) = bw.heap.pop() {
            if dist > max_dist {
                break;
            }
            let vi = v as usize;
            if bw.popped[vi] == stamp || t_v < bw.best[vi] {
                continue;
            }
            bw.popped[vi] = stamp;
            pops += 1;
            if pops > 4_500 {
                self.bwd_stamp = 0;
                return (false, pops);
            }
            if let Some(wk) = walks {
                wk.for_each_rev(v, |u, (vm, fs)| {
                    if fs as Secs <= max_walk {
                        let w = ceil_walk_secs(vm, fs, speed);
                        if w <= max_walk {
                            push_st!(u, t_v.saturating_sub(w).saturating_sub(margin));
                        }
                    }
                });
            }
            let daytime = t_min >= 0 && t_v < tom_shift;
            for a in days.station_alightable(tt, pat_meta, lb_graph, v) {
                let fast_d1 = daytime && (a.flags & crate::ALIGHT_LATE_YEST == 0) && a.min_t >= 0;
                if fast_d1 {
                    if a.min_t > t_v {
                        break;
                    }
                    if a.flags & 2 == 0 || a.max_t < t_min {
                        continue;
                    }
                }
                if a.mode & modes == 0 {
                    continue;
                }
                let p = a.p;
                let pi = p as usize;
                let pos = a.pos;
                let pos_u = pos as usize;
                let wraps = a.flags & crate::ALIGHT_WRAPS != 0;
                let has_cont = a.flags & crate::ALIGHT_HAS_CONT != 0;
                let mut stop_at_pos = 0usize;
                let mut cached_hit: Option<(TripIdx, i8)> = None;
                if !wraps && bw.pat_seen[pi] == stamp {
                    let (prev_tr, next_tr, prev_day, prev_pos, next_dep0) = bw.pat_trip[pi];
                    let next_day_ok =
                        prev_day >= 1 || t_v < a.min_t.saturating_add(days.shift(prev_day as i32 + 1));
                    let covered = next_day_ok
                        && (next_tr == NONE
                            || t_v < next_dep0
                            || {
                                let ntm = trip_times[next_tr as usize];
                                let next_arr = times[ntm.off as usize + 2 * pos_u]
                                    + ntm.start
                                    + days.shift(prev_day as i32);
                                t_v < next_arr
                            });
                    if covered {
                        if prev_pos >= pos {
                            continue;
                        }
                        let ptm = trip_times[prev_tr as usize];
                        let prev_arr = times[ptm.off as usize + 2 * pos_u]
                            + ptm.start
                            + days.shift(prev_day as i32);
                        if prev_arr <= t_v {
                            stop_at_pos = prev_pos as usize;
                            cached_hit = Some((prev_tr, prev_day));
                            bw.pat_trip[pi] = (prev_tr, next_tr, prev_day, pos, next_dep0);
                        } else {
                            stop_at_pos = prev_pos as usize;
                        }
                    }
                }
                let pat = &patterns[pi];
                let poff = pat.stops_off as usize;
                if let Some((tr, day_i8)) = cached_hit {
                    let shift = days.shift(day_i8 as i32);
                    let tm = trip_times[tr as usize];
                    let base = tm.off as usize;
                    let t0 = tm.start + shift;
                    let arr_v = times[base + 2 * pos_u] + t0;
                    for i in (stop_at_pos..pos_u).rev() {
                        if pattern_flags[poff + i] & FLAG_NO_PICKUP != 0 {
                            continue;
                        }
                        let dep_i = times[base + 2 * i + 1] + t0;
                        if dep_i > arr_v {
                            self.bwd_stamp = 0;
                            return (false, pops);
                        }
                        if dep_i < t_min {
                            break;
                        }
                        let u = st[pattern_stops[poff + i] as usize];
                        push_st!(u, dep_i);
                    }
                    continue;
                }
                let (d_lo, d_hi) = if fast_d1 { (1usize, 2usize) } else { (0usize, 3usize) };
                for d in (d_lo..d_hi).rev() {
                    if d == 1 {
                        if a.flags & 2 == 0 {
                            continue;
                        }
                    } else if !days.days[d].has_any_trip(tt, p) {
                        continue;
                    }
                    let shift = days.shift(d as i32 - 1);
                    let day = &days.days[d];
                    if day.t_min.saturating_add(shift) > t_v
                        || a.min_t.saturating_add(shift) > t_v
                        || a.max_t.saturating_add(shift) < t_min
                    {
                        continue;
                    }
                    let col = days.column_day_arr(tt, p, d, pos_u);
                    if col.trips.is_empty() {
                        continue;
                    }
                    let target = sub_shift(t_v, shift);
                    let k = if !col.vals.is_empty() {
                        col.first_at(target.saturating_add(1))
                    } else {
                        let dep_col = days.column_day(tt, p, d, pos_u);
                        let mut k = dep_col.first_at(target.saturating_add(1));
                        while k < dep_col.trips.len() {
                            let tm = trip_times[dep_col.trips[k] as usize];
                            if times[tm.off as usize + 2 * pos_u] + tm.start <= target {
                                k += 1;
                            } else {
                                break;
                            }
                        }
                        k
                    };
                    let day_i8 = d as i8 - 1;
                    let dep0_of = |tr_id: TripIdx| -> Secs {
                        if tr_id == NONE {
                            Secs::MAX
                        } else {
                            let ntm = trip_times[tr_id as usize];
                            times[ntm.off as usize] + ntm.start + shift
                        }
                    };
                    if k == 0 {
                        continue;
                    }
                    let tr = col.trips[k - 1];
                    let next_tr = if k < col.trips.len() { col.trips[k] } else { NONE };
                    if !wraps {
                        if bw.pat_seen[pi] != stamp {
                            bw.pat_seen[pi] = stamp;
                            bw.pat_trip[pi] = (tr, next_tr, day_i8, pos, dep0_of(next_tr));
                        } else {
                            let (prev_tr, _, prev_day, prev_pos, _) = bw.pat_trip[pi];
                            if prev_tr != NONE && (day_i8, tr) <= (prev_day, prev_tr) {
                                if pos <= prev_pos {
                                    break;
                                }
                                stop_at_pos = prev_pos as usize;
                                if (day_i8, tr) == (prev_day, prev_tr) {
                                    bw.pat_trip[pi] = (tr, next_tr, day_i8, pos, dep0_of(next_tr));
                                }
                            } else {
                                bw.pat_trip[pi] = (tr, next_tr, day_i8, pos, dep0_of(next_tr));
                                stop_at_pos = 0;
                            }
                        }
                    }
                    let tm = trip_times[tr as usize];
                    let base = tm.off as usize;
                    let t0 = tm.start + shift;
                    let arr_v = times[base + 2 * pos_u] + t0;
                    if has_cont && stop_at_pos == 0 {
                        let dep0 = times[base + 1] + t0;
                        if dep0 > arr_v {
                            self.bwd_stamp = 0;
                            return (false, pops);
                        }
                        if dep0 >= t_min {
                            let u0 = st[pattern_stops[poff] as usize];
                            lb_graph.conts_of(p, |pa| {
                                let pa_pat = &patterns[pa as usize];
                                if pa_pat.n_stops > 0 {
                                    let s_end =
                                        pattern_stops[pa_pat.stops_off as usize + pa_pat.n_stops as usize - 1];
                                    let u_end = st[s_end as usize];
                                    if u_end != u0 {
                                        push_st!(u_end, dep0);
                                    }
                                }
                            });
                        }
                    }
                    for i in (stop_at_pos..pos_u).rev() {
                        if pattern_flags[poff + i] & FLAG_NO_PICKUP != 0 {
                            continue;
                        }
                        let dep_i = times[base + 2 * i + 1] + t0;
                        if dep_i > arr_v {
                            self.bwd_stamp = 0;
                            return (false, pops);
                        }
                        if dep_i < t_min {
                            break;
                        }
                        let u = st[pattern_stops[poff + i] as usize];
                        push_st!(u, dep_i);
                    }
                    if !wraps {
                        break;
                    }
                }
            }
        }
        self.bwd_cap = cap_arr;
        self.bwd_stamp = stamp;
        (true, pops)
    }

    fn run_forward_loop(
        &mut self,
        outer_q: &Query,
        intervals: &[(Secs, Secs, Option<Secs>)],
        want: Option<(usize, Secs)>,
        safe_dep: Option<(Secs, usize)>,
        access_slack: &[Secs],
    ) -> Vec<Journey> {
        #[derive(Clone, Copy)]
        struct SeedSrc {
            stop: StopIdx,
            p: PatternIdx,
            pos: u16,
            min_rides: u8,
            total: Secs,
            walk: Secs,
            slack: Secs,
            cached_from: Secs,
            cached_trip: TripIdx,
            cached_day: i8,
            cached_dep: Secs,
            cached_empty: bool,
        }

        let n_stops = self.s.n_stops;
        self.s.acc_stops.clear();
        let default_slack = want.map_or(0, |w| w.1);
        let mut acc_slacks: Vec<Secs> = Vec::with_capacity(outer_q.access.len());
        let mut max_h: Secs = 0;
        let mut max_walk_acc: Secs = 0;
        for (n, &(s, secs)) in outer_q.access.iter().enumerate() {
            if (s as usize) < n_stops && secs >= 0 {
                let h = outer_q.access_late.get(n).copied().unwrap_or(0).clamp(0, DAY);
                let slk = access_slack.get(n).copied().unwrap_or(default_slack).max(0);
                max_h = max_h.max(h);
                max_walk_acc = max_walk_acc.max(secs);
                let (total, mut slot) = (secs.saturating_add(h), self.s.stop_slot.get(s));
                if slot != NONE && self.s.hot[slot as usize].sflags & F_ACCESS != 0 {
                    if let Some(pos_e) = self.s.acc_stops.iter().position(|x| x.0 == s) {
                        if total < self.s.acc_stops[pos_e].2 {
                            (self.s.acc_stops[pos_e].2, self.s.acc_stops[pos_e].3) = (total, h);
                            acc_slacks[pos_e] = slk;
                        } else if total == self.s.acc_stops[pos_e].2 {
                            acc_slacks[pos_e] = acc_slacks[pos_e].max(slk);
                        }
                    }
                } else {
                    if slot == NONE {
                        slot = self.s.alloc_slot(s);
                    }
                    self.s.hot[slot as usize].sflags |= F_ACCESS;
                    *self.s.sflags.get_mut(s, 0) |= F_ACCESS;
                    self.s.acc_stops.push((s, slot, total, h));
                    acc_slacks.push(slk);
                }
            }
        }
        let access = self.access_slots();
        let n_init = self.s.touched.len();

        // Mark patterns that directly visit any egress stop (dropoff allowed), or continue in-seat into one,
        // along with the highest reachable egress stop index `pat_direct_end[p]`.
        let mut pat_direct_end: FxHashMap<PatternIdx, u16> = FxHashMap::default();
        let mut direct_stack: Vec<PatternIdx> = Vec::new();
        for &(es, _) in outer_q.egress {
            if (es as usize) < n_stops {
                for &(p, pos) in self.tt.stop_patterns(es) {
                    if self.tt.pattern_flags(p)[pos as usize] & FLAG_NO_DROPOFF == 0 {
                        let e = pat_direct_end.entry(p).or_insert_with(|| {
                            direct_stack.push(p);
                            pos
                        });
                        if pos > *e {
                            *e = pos;
                        }
                    }
                }
            }
        }
        while let Some(p) = direct_stack.pop() {
            self.rt.lb_graph.conts_of(p, |prev| {
                let prev_len = self.patterns[prev as usize].n_stops;
                let e = pat_direct_end.entry(prev).or_insert_with(|| {
                    direct_stack.push(prev);
                    prev_len
                });
                *e = prev_len;
            });
        }
        // Build compact 1-ride station bitsets (`can_board_1`, `can_reach_1`) and flat `direct_end[p]` for O(1) pruning.
        let n_st = self.rt.lb_graph.nodes();
        let words = n_st.div_ceil(64);
        self.can_board_1.clear();
        self.can_board_1.resize(words, 0);
        self.direct_end.clear();
        self.direct_end.resize(self.patterns.len(), 0);
        for (&p, &end) in &pat_direct_end {
            if self.tt.lines[self.patterns[p as usize].line as usize].mode.bit() & outer_q.modes == 0 {
                continue;
            }
            self.direct_end[p as usize] = end;
            let pat = &self.patterns[p as usize];
            let off = pat.stops_off as usize;
            let lim = (end as usize).min(pat.n_stops as usize);
            let stops = &self.pattern_stops[off..off + lim];
            let flags = &self.pattern_flags[off..off + lim];
            for i in 0..lim {
                if flags[i] & FLAG_NO_PICKUP == 0 {
                    let st = self.rt.lb_graph.st[stops[i] as usize] as usize;
                    self.can_board_1[st >> 6] |= 1u64 << (st & 63);
                }
            }
        }
        self.can_reach_1.clear();
        self.can_reach_1.extend_from_slice(&self.can_board_1);
        if let Some(fp) = self.fp {
            self.rt.lb_graph.expand_reverse_walks(fp, &self.can_board_1, &mut self.can_reach_1);
        }
        self.has_direct_bits = true;

        let min_iv_from = intervals.iter().map(|&(f, _, _)| f).min().unwrap_or(outer_q.from);
        let max_iv_end = intervals
            .iter()
            .map(|&(f, w, _)| f.saturating_add(w.max(0)))
            .max()
            .unwrap_or(outer_q.from);
        let global_lo = min_iv_from.saturating_sub(self.max_delay);
        let global_hi =
            max_iv_end.saturating_add(max_walk_acc).saturating_add(if self.live.is_some() { 3600 } else { 0 });

        let fast_ch = self.lb.has_fast_ch();
        let mut seed_srcs: Vec<SeedSrc> = Vec::with_capacity(self.s.acc_stops.len() * 4);
        for n in 0..self.s.acc_stops.len() {
            let (s, _, total, late) = self.s.acc_stops[n];
            let walk = total - late;
            let mut tmp_pats: Vec<(PatternIdx, u16)> = Vec::new();
            self.days.for_each_boardable(self.tt, &self.rt.pat_meta, s, |p, pos, mode| {
                if mode & outer_q.modes != 0 {
                    tmp_pats.push((p, pos));
                }
            });
            for (p, pos) in tmp_pats {
                let h = self.days.pat_of(&self.rt.pat_meta, p);
                let active_in_span = (0..3usize).any(|d| {
                    let shift = self.days.shift(d as i32 - 1);
                    h.max + shift >= global_lo
                        && h.min + shift <= global_hi
                        && !self.days.days[d].pattern_trips(self.tt, p).is_empty()
                });
                if !active_in_span {
                    continue;
                }
                let direct = self.direct_end[p as usize] > pos;
                let reaches_1 = if !direct && !h.through {
                    let pat = &self.patterns[p as usize];
                    let (off, np) = (pat.stops_off as usize, pat.n_stops as usize);
                    let (stops, flags) = (&self.pattern_stops[off..off + np], &self.pattern_flags[off..off + np]);
                    (pos as usize + 1..np)
                        .any(|j| flags[j] & FLAG_NO_DROPOFF == 0 && self.can_reach_1_stop(stops[j]))
                } else {
                    false
                };
                let min_rides = if direct {
                    1
                } else if h.through || reaches_1 {
                    2
                } else {
                    3
                };
                if min_rides as usize > self.rounds {
                    continue;
                }
                seed_srcs.push(SeedSrc {
                    stop: s,
                    p,
                    pos,
                    min_rides,
                    total,
                    walk,
                    slack: acc_slacks[n],
                    cached_from: Secs::MAX,
                    cached_trip: NONE,
                    cached_day: 0,
                    cached_dep: Secs::MIN,
                    cached_empty: false,
                });
            }
        }
        if seed_srcs.is_empty() {
            return Vec::new();
        }

        struct FwdChGuard(Option<Box<crate::ch::ChWork>>);
        impl Drop for FwdChGuard {
            fn drop(&mut self) {
                if let Some(mut w) = self.0.take() {
                    w.finish();
                    crate::ch::CH_WORK.give(w);
                }
            }
        }
        let mut fwd_ch = FwdChGuard(None);
        let min_lb_origin = if fast_ch && self.live.is_none() {
            outer_q
                .access
                .iter()
                .map(|&(s, w)| w.saturating_add(self.lb.lb_val(s, INF, INF)))
                .min()
                .unwrap_or(INF)
        } else {
            INF
        };
        let mut bwd_walks = None;

        let mut heavy_near = false;
        let mut bwd_fail_slack: Secs = INF;
        let mut best_dur_seen: Secs = INF;
        let mut cached_bwd: Option<(Secs, Secs, u32)> = None;
        let mut direct_seeds: Vec<(Secs, Secs, StopIdx, TripIdx, u16, i8, Secs, Secs)> = Vec::new();
        let mut other_seeds: Vec<(Secs, Secs, StopIdx, TripIdx, u16, i8, Secs, Secs, u8)> = Vec::new();
        let mut all: Vec<Journey> = Vec::new();
        // Intervals `(t_start, t_end, cap)` where the very first eval returned empty: any sub-interval
        // with `t_start' >= s && t_end' <= e && cap' <= c` is proven empty without re-running RAPTOR.
        let mut empty_cover: Vec<(Secs, Secs, Secs)> = Vec::new();

        for &(q_from, q_win, q_max_arr) in intervals {
            let max_cap = [q_max_arr.map_or(INF, |m| m.saturating_add(1)); R];
            let t_start = q_from.saturating_sub(max_h);
            let t_end = q_from.saturating_add(q_win.max(0));
            if empty_cover.iter().any(|&(es, ee, ec)| t_start >= es && t_end <= ee && max_cap[1] <= ec) {
                continue;
            }
            if intervals.len() > 1 {
                self.lb.set_time_window(q_from, q_max_arr);
            }
            for src in &mut seed_srcs {
                if src.cached_empty {
                    src.cached_from = Secs::MAX;
                    src.cached_empty = false;
                }
            }

            let mut eval_at = |e: &mut Self,
                               t_cur: Secs,
                               cap: [Secs; R],
                               dom_cap: Option<(Secs, [Secs; R])>|
             -> ([Secs; R], Vec<Journey>) {
                let s = &mut *e.s;
                for &st in &s.touched[n_init..] {
                    *s.stop_slot.get_existing_mut(st) = NONE;
                    *s.sflags.get_existing_mut(st) = 0;
                }
                s.touched.truncate(n_init);
                for i in 0..n_init {
                    s.lab[i] = [NO_LABEL; R];
                    s.hot[i].star_ride.stamp = 0;
                    s.hot[i].star_ready.stamp = 0;
                    s.hot[i].sflags &= F_EGRESS | F_ACCESS | F_SLOT;
                    *s.sflags.get_existing_mut(s.touched[i]) &= F_EGRESS | F_ACCESS | F_SLOT;
                }
                s.boards.clear();
                s.cont_done.clear();
                s.marked.clear();
                s.improved.clear();
                e.hits = [NONE; R];
                e.target_best = cap;
                e.bwd_stamp = 0;

                direct_seeds.clear();
                other_seeds.clear();
                let top_cap = cap[1];
                for src in &mut seed_srcs {
                    let r0 = t_cur.saturating_add(src.total).max(q_from.saturating_add(src.walk));
                    let r_max = t_end.saturating_add(src.walk);
                    if r0 > r_max || r0.saturating_add(e.min_egress) >= top_cap {
                        continue;
                    }
                    let req_cap = match dom_cap {
                        Some((last_dep, ref dcap)) if src.slack == 0 || t_cur > last_dep.saturating_add(src.slack) => {
                            dcap[src.min_rides as usize]
                        }
                        _ => cap[src.min_rides as usize],
                    };
                    if req_cap < INF && (r0.saturating_add(e.min_egress) >= req_cap || e.lb.prune(src.stop, r0, req_cap))
                    {
                        continue;
                    }
                    let (trip, day, dep) = if src.cached_from <= r0 && (src.cached_empty || src.cached_dep >= r0) {
                        if src.cached_empty || src.cached_dep > r_max {
                            continue;
                        }
                        (src.cached_trip, src.cached_day, src.cached_dep)
                    } else {
                        let h = e.days.pat_of(&e.rt.pat_meta, src.p);
                        match e.earliest(&h, src.p, src.pos as usize, r0, r_max.saturating_add(1)) {
                            Some(c) => {
                                let dep = c.dep(e.times, src.pos as usize);
                                src.cached_from = r0;
                                src.cached_trip = c.trip;
                                src.cached_day = c.day;
                                src.cached_dep = dep;
                                src.cached_empty = false;
                                (c.trip, c.day, dep)
                            }
                            None => {
                                src.cached_from = r0;
                                src.cached_empty = true;
                                continue;
                            }
                        }
                    };
                    let req_cap = match dom_cap {
                        Some((last_dep, ref dcap))
                            if src.slack == 0 || (dep - src.total) > last_dep.saturating_add(src.slack) =>
                        {
                            dcap[src.min_rides as usize]
                        }
                        _ => req_cap,
                    };
                    if dep.saturating_add(e.min_egress) >= req_cap
                        || (req_cap < INF && e.lb.prune(src.stop, dep, req_cap))
                    {
                        continue;
                    }
                    if src.min_rides == 1 {
                        direct_seeds.push((dep, dep - src.total, src.stop, trip, src.pos, day, r0, r_max));
                    } else {
                        other_seeds.push((
                            dep,
                            dep - src.total,
                            src.stop,
                            trip,
                            src.pos,
                            day,
                            r0,
                            r_max,
                            src.min_rides,
                        ));
                    }
                }
                if direct_seeds.is_empty() && other_seeds.is_empty() {
                    return (e.target_best, Vec::new());
                }
                // Exact Pareto deduplication of `(trip, day)` seeds: boarding the exact same trip at a later
                // stop with earlier/equal origin departure `tau` is strictly dominated.
                if max_h == 0 && e.live.is_none() {
                    if direct_seeds.len() > 1 {
                        direct_seeds.sort_unstable_by(|a, b| {
                            a.3.cmp(&b.3).then(a.5.cmp(&b.5)).then(a.4.cmp(&b.4)).then(b.1.cmp(&a.1))
                        });
                        let (mut w, mut prev_tr, mut prev_day, mut best_tau) = (0usize, NONE, i8::MIN, Secs::MIN);
                        for i in 0..direct_seeds.len() {
                            let x = direct_seeds[i];
                            if x.3 != prev_tr || x.5 != prev_day {
                                (prev_tr, prev_day, best_tau) = (x.3, x.5, x.1);
                                direct_seeds[w] = x;
                                w += 1;
                            } else {
                                let p = e.trips[x.3 as usize].pattern;
                                let h = e.days.pat_of(&e.rt.pat_meta, p);
                                if x.1 > best_tau || e.needs_alternatives(&h, p) {
                                    best_tau = best_tau.max(x.1);
                                    direct_seeds[w] = x;
                                    w += 1;
                                }
                            }
                        }
                        direct_seeds.truncate(w);
                    }
                    if other_seeds.len() > 1 {
                        other_seeds.sort_unstable_by(|a, b| {
                            a.3.cmp(&b.3).then(a.5.cmp(&b.5)).then(a.4.cmp(&b.4)).then(b.1.cmp(&a.1))
                        });
                        let (mut w, mut prev_tr, mut prev_day, mut best_tau) = (0usize, NONE, i8::MIN, Secs::MIN);
                        for i in 0..other_seeds.len() {
                            let x = other_seeds[i];
                            if x.3 != prev_tr || x.5 != prev_day {
                                (prev_tr, prev_day, best_tau) = (x.3, x.5, x.1);
                                other_seeds[w] = x;
                                w += 1;
                            } else {
                                let p = e.trips[x.3 as usize].pattern;
                                let h = e.days.pat_of(&e.rt.pat_meta, p);
                                if x.1 > best_tau || e.needs_alternatives(&h, p) {
                                    best_tau = best_tau.max(x.1);
                                    other_seeds[w] = x;
                                    w += 1;
                                }
                            }
                        }
                        other_seeds.truncate(w);
                    }
                }

                let ready_base = t_cur.max(q_from);
                for &(slot, a) in &access {
                    e.s.lab[slot as usize][0].ready = ready_base.saturating_add(a);
                }
                let run_one = |e: &mut Self, trip: TripIdx, pos: u16, day: i8, r0: Secs, r_max: Secs| {
                    let mut cur = e.inst(trip, day, pos);
                    let first = cur;
                    e.ride::<1>(1, &mut cur, pos as usize);
                    let p = e.trips[trip as usize].pattern;
                    let h = &e.days.pat_of(&e.rt.pat_meta, p);
                    if e.needs_alternatives(h, p) {
                        e.ride_alternatives::<1>(1, h, p, pos as usize, &first, r0..r_max.saturating_add(1));
                    }
                };

                e.ride_stamp = e.next_stamp();
                if !direct_seeds.is_empty() {
                    let d0 = direct_seeds.iter().map(|x| x.0).min().unwrap();
                    let cut = d0.saturating_add(900);
                    direct_seeds.sort_unstable_by(|a, b| {
                        (a.0 > cut).cmp(&(b.0 > cut)).then(b.1.cmp(&a.1)).then(a.3.cmp(&b.3))
                    });
                    for &(dep, _, stop, trip, pos, day, r0, r_max) in &direct_seeds {
                        if dep.saturating_add(e.min_egress) >= e.target_best[1]
                            || e.lb.prune(stop, dep, e.target_best[1])
                        {
                            continue;
                        }
                        run_one(e, trip, pos, day, r0, r_max);
                    }
                }

                // Round-1-seeded Backward TD-A*: uses exact Round-1 `s.marked` ready times as `fwd_ch`
                // sources, eliminating origin waiting slack + Round-1 dwell slack (4-8x fewer bwd pops).
                let run_bwd_marked = |e: &mut Self,
                                      cap_bwd_in: Secs,
                                      heavy_near: bool,
                                      bwd_fail_slack: &mut Secs,
                                      cached_bwd: &mut Option<(Secs, Secs, u32)>,
                                      fwd_ch: &mut FwdChGuard,
                                      bwd_walks: &mut Option<std::borrow::Cow<'a, crate::lower_bounds::Walks>>| {
                    if e.rounds < 2
                        || e.live.is_some()
                        || !fast_ch
                        || cap_bwd_in >= INF
                        || e.s.marked.len() < 32
                    {
                        return;
                    }
                    let mut t_base = INF;
                    let mut min_r1_f = INF;
                    for i in 0..e.s.marked.len() {
                        let (st_s, slot) = e.s.marked[i];
                        let r1 = e.s.lab[slot as usize][1].ready;
                        if r1 < t_base {
                            t_base = r1;
                        }
                        let lb_s = e.lb.lb_val(st_s, INF, cap_bwd_in);
                        let f = r1.saturating_add(lb_s);
                        if f < min_r1_f {
                            min_r1_f = f;
                        }
                    }
                    if min_r1_f >= cap_bwd_in {
                        return;
                    }
                    let r1_slack = cap_bwd_in.saturating_sub(min_r1_f);
                    let want_bwd = r1_slack > 500
                        && r1_slack < bwd_fail_slack.saturating_sub(200)
                        && (heavy_near || min_lb_origin >= 5400 || q_max_arr.is_some());
                    if !want_bwd {
                        return;
                    }
                    let Some(ch) = e.rt.lb_graph.ch.as_ref() else { return };
                    if bwd_walks.is_none() {
                        *bwd_walks = e.fp.map(|fp| e.rt.lb_graph.walks(fp));
                    }
                    if let (Some((t_p, c_p, st_p)), Some(fch)) = (*cached_bwd, fwd_ch.0.as_deref_mut()) {
                        if cap_bwd_in <= c_p && c_p.saturating_sub(cap_bwd_in) <= 900 {
                            let st_map = &e.rt.lb_graph.st;
                            let dom_ok = e.s.marked.iter().all(|&(st_s, slot)| {
                                let r1 = e.s.lab[slot as usize][1].ready;
                                let lb_u = fch.query_from_access(ch, st_map[st_s as usize]);
                                lb_u < INF && r1 >= t_p.saturating_add(lb_u)
                            });
                            if dom_ok {
                                e.bwd_cap = c_p;
                                e.bwd_stamp = st_p;
                                return;
                            }
                        }
                    }
                    let fch = fwd_ch.0.get_or_insert_with(|| crate::ch::CH_WORK.take());
                    let st_map = &e.rt.lb_graph.st;
                    fch.init_forward_iter(
                        ch,
                        st_map,
                        e.s.marked
                            .iter()
                            .map(|&(st_s, slot)| (st_s, e.s.lab[slot as usize][1].ready.saturating_sub(t_base))),
                    );
                    let (ok, _) = e.compute_bwd_bound(t_base, q_from, cap_bwd_in, fch, ch, bwd_walks.as_deref());
                    if ok {
                        *cached_bwd = Some((t_base, cap_bwd_in, e.bwd_stamp));
                    } else {
                        *bwd_fail_slack = (*bwd_fail_slack).min(r1_slack);
                        *cached_bwd = None;
                    }
                };

                // Phase 1 (< 0.15 ms): establish tight `ub[2]` BEFORE `other_seeds` runs Round 1.
                if e.rounds >= 2
                    && !other_seeds.is_empty()
                    && (e.target_best[2] == INF
                        || (fast_ch && e.target_best[2] > t_cur.saturating_add(min_lb_origin).saturating_add(1800)))
                {
                    e.scout_ub_direct(t_cur, &direct_seeds, &other_seeds);
                }

                let tight_dur = if best_dur_seen < INF {
                    best_dur_seen.saturating_add(900)
                } else if fast_ch {
                    min_lb_origin.saturating_add(2400)
                } else {
                    INF
                };
                if e.rounds >= 2 && !other_seeds.is_empty() {
                    if e.target_best[2] < INF {
                        other_seeds.retain(|&(dep, _, stop, _, _, _, _, _, mr)| {
                            let rc = e.target_best[mr as usize];
                            dep.saturating_add(e.min_egress) < rc && !e.lb.prune(stop, dep, rc)
                        });
                        other_seeds.sort_unstable_by(|a, b| b.1.cmp(&a.1).then(a.3.cmp(&b.3)));
                        for &(dep, _, stop, trip, pos, day, r0, r_max, mr) in &other_seeds {
                            let rc = e.target_best[mr as usize];
                            if dep.saturating_add(e.min_egress) >= rc || e.lb.prune(stop, dep, rc) {
                                continue;
                            }
                            run_one(e, trip, pos, day, r0, r_max);
                        }
                        timed!(16, e.transfers::<1>(1));
                        if !e.s.marked.is_empty() {
                            if q_max_arr.is_none()
                                && (e.target_best[e.rounds] == INF
                                    || e.target_best[e.rounds] > t_cur.saturating_add(tight_dur))
                            {
                                e.scout_ub_from_marked(t_cur, min_lb_origin);
                            }
                            let tb3 = e.target_best[3.min(e.rounds)];
                            let tbr = e.target_best[e.rounds];
                            let cap_bwd = if tb3 <= tbr.saturating_add(900) { tb3 } else { tbr };
                            run_bwd_marked(
                                e,
                                cap_bwd,
                                heavy_near,
                                &mut bwd_fail_slack,
                                &mut cached_bwd,
                                &mut fwd_ch,
                                &mut bwd_walks,
                            );
                        }
                        e.rounds_from::<1>(2);
                    } else {
                        let d0 = other_seeds.iter().map(|x| x.0).min().unwrap();
                        let cut = d0.saturating_add(1800);
                        other_seeds.sort_unstable_by(|a, b| {
                            (a.0 > cut).cmp(&(b.0 > cut)).then(b.1.cmp(&a.1)).then(a.3.cmp(&b.3))
                        });
                        let split = other_seeds.partition_point(|x| x.0 <= cut);
                        for &(dep, _, stop, trip, pos, day, r0, r_max, mr) in &other_seeds[..split] {
                            let rc = e.target_best[mr as usize];
                            if dep.saturating_add(e.min_egress) >= rc || e.lb.prune(stop, dep, rc) {
                                continue;
                            }
                            run_one(e, trip, pos, day, r0, r_max);
                        }
                        timed!(16, e.transfers::<1>(1));
                        if !e.s.marked.is_empty() {
                            if q_max_arr.is_none()
                                && (e.target_best[e.rounds] == INF
                                    || e.target_best[e.rounds] > t_cur.saturating_add(tight_dur))
                            {
                                e.scout_ub_from_marked(t_cur, min_lb_origin);
                            }
                            let tb3 = e.target_best[3.min(e.rounds)];
                            let tbr = e.target_best[e.rounds];
                            let cap_bwd = if tb3 <= tbr.saturating_add(900) { tb3 } else { tbr };
                            run_bwd_marked(
                                e,
                                cap_bwd,
                                heavy_near,
                                &mut bwd_fail_slack,
                                &mut cached_bwd,
                                &mut fwd_ch,
                                &mut bwd_walks,
                            );
                        }
                        e.rounds_from::<1>(2);
                        if split < other_seeds.len() {
                            e.bwd_stamp = 0;
                            e.ride_stamp = e.next_stamp();
                            for &(dep, _, stop, trip, pos, day, r0, r_max, mr) in &other_seeds[split..] {
                                let rc = e.target_best[mr as usize];
                                if dep.saturating_add(e.min_egress) >= rc || e.lb.prune(stop, dep, rc) {
                                    continue;
                                }
                                run_one(e, trip, pos, day, r0, r_max);
                            }
                            if !e.s.improved.is_empty() {
                                timed!(16, e.transfers::<1>(1));
                                e.rounds_from::<1>(2);
                            }
                        }
                    }
                } else if e.rounds >= 2 && !e.s.improved.is_empty() {
                    timed!(16, e.transfers::<1>(1));
                    e.rounds_from::<1>(2);
                }
                let mut out = Vec::new();
                timed!(17, e.collect(&mut out));
                // Exact latest-departure upgrade for multi-ride journeys: replaces dominated early feeder
                // Ride_1 legs catching the same Ride_2 in ~0.02 ms, avoiding repeated full-graph evals.
                if max_h == 0 && e.rounds >= 2 && !out.is_empty() {
                    let fp_opt = e.fp;
                    let (speed, max_walk, margin, q_date) = (e.speed, e.q.max_walk, e.margin, e.q.date);
                    for j in &mut out {
                        if j.dep >= t_end || j.legs.len() < 4 {
                            continue;
                        }
                        let (
                            Leg::Access { .. },
                            Leg::Ride { stay_seated: false, onboard: false, .. },
                            Leg::Transfer { .. },
                            Leg::Ride { trip: t2, from_pos: fp2, dep: r2_dep, stay_seated: false, .. },
                        ) = (j.legs[0], j.legs[1], j.legs[2], j.legs[3])
                        else {
                            continue;
                        };
                        let pat2 = &e.patterns[e.trips[t2 as usize].pattern as usize];
                        let b2 = e.pattern_stops[pat2.stops_off as usize + fp2 as usize];
                        let b2_walk_opt = if e.s.sflags.get(b2) & F_ACCESS != 0 {
                            let sl = e.s.stop_slot.get(b2);
                            (sl != NONE).then(|| e.s.lab[sl as usize][0].ready - ready_base)
                        } else {
                            None
                        };
                        let mut reach_b2: FxHashMap<StopIdx, (u16, u16, Secs)> = FxHashMap::default();
                        reach_b2.insert(b2, (0, 0, 0));
                        if let Some(fp) = fp_opt {
                            if (b2 as usize) < n_stops {
                                for edge in fp.row(b2) {
                                    let u = edge.to;
                                    if u != b2 && (u as usize) < n_stops {
                                        if let Some(back) = fp.row(u).iter().find(|x| x.to == b2) {
                                            if back.fix_s as Secs <= max_walk {
                                                let w = ceil_walk_secs(back.var_m, back.fix_s, speed);
                                                if w <= max_walk {
                                                    reach_b2.insert(u, (back.var_m, back.fix_s, w));
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        let mut b2_pats: FxHashMap<PatternIdx, Vec<(StopIdx, u16, u16, u16, Secs)>> =
                            FxHashMap::default();
                        for (&u, &(vm, fs, w_u)) in &reach_b2 {
                            for &(p, pos_u) in e.tt.stop_patterns(u) {
                                if e.tt.pattern_flags(p)[pos_u as usize] & FLAG_NO_DROPOFF == 0 {
                                    b2_pats.entry(p).or_default().push((u, pos_u, vm, fs, w_u));
                                }
                            }
                        }
                        if b2_pats.is_empty() {
                            continue;
                        }
                        let mut best_dep = j.dep;
                        let mut best_repl: Option<(
                            StopIdx,
                            Secs,
                            TripIdx,
                            i8,
                            u16,
                            u16,
                            Secs,
                            Secs,
                            StopIdx,
                            u16,
                            u16,
                            Secs,
                        )> = None;
                        for src in seed_srcs.iter() {
                            let Some(alights) = b2_pats.get(&src.p) else { continue };
                            let max_dep_at_src = t_end.saturating_add(src.walk);
                            let h = e.days.pat_of(&e.rt.pat_meta, src.p);
                            let pos_i = src.pos as usize;
                            for &(u, pos_u, vm, fs, w_u) in alights {
                                if pos_u <= src.pos {
                                    continue;
                                }
                                let arr_lim = r2_dep.saturating_sub(margin).saturating_sub(w_u);
                                let min_dep_at_src =
                                    best_dep.saturating_add(1).saturating_add(src.walk).max(q_from.saturating_add(src.walk));
                                if min_dep_at_src > max_dep_at_src || min_dep_at_src > arr_lim && e.live.is_none() {
                                    continue;
                                }
                                for d in 0..3usize {
                                    let day = d as i8 - 1;
                                    let shift = e.days.shift(day as i32);
                                    let (back, early) =
                                        e.pat_back(d, src.p).map_or((0, 0), |b| (b, e.bounds[d].early(src.p)));
                                    let slo = min_dep_at_src.saturating_sub(back);
                                    let shi = max_dep_at_src.saturating_add(early);
                                    if h.max + shift < slo || h.min + shift > shi {
                                        continue;
                                    }
                                    let col = e.days.column(e.tt, &h, src.p, d, pos_i);
                                    let lo_idx = col.first_at(sub_shift(slo, shift));
                                    let hi_idx = col.first_at(sub_shift(shi.saturating_add(1), shift));
                                    for idx in (lo_idx..hi_idx).rev() {
                                        let trip = col.trips[idx];
                                        let c = e.inst(trip, day, src.pos);
                                        if c.skipped(pos_i) || c.skipped(pos_u as usize) {
                                            continue;
                                        }
                                        let d_at = c.dep(e.times, pos_i);
                                        let dep_new = d_at - src.walk;
                                        if dep_new <= best_dep || dep_new > t_end || d_at < q_from + src.walk {
                                            if e.live.is_none() && dep_new <= best_dep {
                                                break;
                                            }
                                            continue;
                                        }
                                        let a_at = c.arr(e.times, pos_u as usize);
                                        if a_at > arr_lim {
                                            continue;
                                        }
                                        if let Some(w_b2) = b2_walk_opt {
                                            if a_at.saturating_add(margin).saturating_add(w_u)
                                                >= dep_new.saturating_add(w_b2)
                                            {
                                                continue;
                                            }
                                        }
                                        best_dep = dep_new;
                                        best_repl = Some((
                                            src.stop,
                                            src.walk,
                                            trip,
                                            day,
                                            src.pos,
                                            pos_u,
                                            d_at,
                                            a_at,
                                            u,
                                            vm,
                                            fs,
                                            w_u,
                                        ));
                                        if e.live.is_none() {
                                            break;
                                        }
                                    }
                                }
                            }
                        }
                        if let Some((acc_s, acc_w, trip, day, fp1, tp1, d_at, a_at, u, vm, fs, w_u)) = best_repl {
                            if day < 0 {
                                e.eve.set(true);
                            }
                            j.dep = d_at - acc_w;
                            j.legs[0] = Leg::Access { to: acc_s, dep: j.dep, arr: d_at };
                            j.legs[1] = Leg::Ride {
                                trip,
                                date: q_date + day as Date,
                                from_pos: fp1,
                                to_pos: tp1,
                                dep: d_at,
                                arr: a_at,
                                stay_seated: false,
                                onboard: false,
                            };
                            j.legs[2] = Leg::Transfer {
                                from: u,
                                to: b2,
                                dep: a_at,
                                arr: a_at + w_u,
                                var_m: vm,
                                fix_s: fs,
                                stay: 0,
                            };
                        }
                    }
                }
                if q_max_arr.is_none() && e.s.touched.len() > 6000 {
                    heavy_near = true;
                }
                for j in &out {
                    best_dur_seen = best_dur_seen.min(j.arr.saturating_sub(j.dep));
                }
                (e.target_best, out)
            };

            let rounds = self.rounds;
            let compute_need_cap = |js: &[Journey], t_next: Secs| -> Option<([Secs; R], [Secs; R], Secs)> {
                let (want_n, extra_slack) = want?;
                if js.len() < want_n {
                    return None;
                }
                let last = &js[want_n - 1];
                if t_next <= last.dep {
                    return None;
                }
                let safe_ok = safe_dep
                    .map_or(true, |(sd, min_n)| t_next > sd || js.iter().filter(|j| j.dep <= sd).count() >= min_n);
                if !safe_ok {
                    return None;
                }
                let in_slack = t_next <= last.dep.saturating_add(extra_slack);
                let last_rides = last.transfers as usize + 1;
                let mut cap = [Secs::MIN; R];
                let mut dcap = [Secs::MIN; R];
                for k in 1..=rounds {
                    let dom = js[..want_n]
                        .iter()
                        .filter(|a| a.transfers as usize + 1 >= k)
                        .map(|a| a.arr.saturating_add(1))
                        .max()
                        .unwrap_or(Secs::MIN);
                    let shift = if in_slack {
                        if k >= last_rides {
                            last.arr
                        } else {
                            INF
                        }
                    } else {
                        Secs::MIN
                    };
                    dcap[k] = dom.min(max_cap[k]);
                    cap[k] = dom.max(shift).min(max_cap[k]);
                }
                dcap[0] = dcap[1];
                cap[0] = cap[1];
                for k in 1..R {
                    dcap[k] = dcap[k].min(dcap[k - 1]);
                    cap[k] = cap[k].min(cap[k - 1]);
                }
                Some((cap, dcap, last.dep))
            };

            // Carry-Forward Profile Jump: retain still-valid journeys (`dep >= t_cur`) across evaluations
            // so `cap[k]` is immediately tightened to strictly beat already-known arrivals and dominated/redundant
            // evaluations disappear without binary-search plateau probing.
            let mut carry: Vec<Journey> = Vec::new();
            let mut t_cur = t_start;
            while t_cur <= t_end {
                carry.retain(|j| j.dep >= t_cur);

                let mut cap = max_cap;
                let mut need_opt: Option<([Secs; R], [Secs; R], Secs)> = None;
                if want.is_some() && all.len() >= want.unwrap().0 {
                    all = finalize(all);
                    if let Some((nc, dc, ldep)) = compute_need_cap(&all, t_cur) {
                        cap = std::array::from_fn(|k| cap[k].min(nc[k]));
                        need_opt = Some((nc, dc, ldep));
                    }
                }
                for j in &carry {
                    let r = j.transfers as usize + 1;
                    for k in r..=rounds {
                        cap[k] = cap[k].min(j.arr);
                    }
                }
                for k in 1..R {
                    cap[k] = cap[k].min(cap[k - 1]);
                }
                let dom_cap = need_opt.map(|(_, mut dc, ldep)| {
                    for k in 0..R {
                        dc[k] = dc[k].min(cap[k]);
                    }
                    (ldep, dc)
                });

                let (_p, new_js) = if cap[1] > Secs::MIN {
                    eval_at(self, t_cur, cap, dom_cap)
                } else {
                    (cap, Vec::new())
                };
                if !new_js.is_empty() {
                    all.extend(new_js.iter().cloned());
                    carry.extend(new_js);
                    carry = finalize(carry);
                }
                if carry.is_empty() {
                    if t_cur == t_start && need_opt.is_none() {
                        empty_cover.push((t_start, t_end, max_cap[1]));
                    }
                    break;
                }
                if want.is_some() && all.len() >= want.unwrap().0 {
                    if need_opt.is_none() {
                        all = finalize(all);
                        need_opt = compute_need_cap(&all, t_cur);
                    }
                    if let Some((nc, _, _)) = need_opt {
                        if carry.iter().all(|j| j.arr >= nc[j.transfers as usize + 1]) {
                            break;
                        }
                    }
                }
                let min_dep = carry.iter().map(|j| j.dep).min().unwrap().max(t_cur);
                t_cur = min_dep.saturating_add(1);
            }
        }
        all
    }

    fn run_access<const N: usize>(&mut self, out: &mut Vec<Journey>) {
        let (q, window, n_stops) = (self.q, self.q.window.max(0), self.s.n_stops);
        self.s.acc_stops.clear();
        for (n, &(s, secs)) in q.access.iter().enumerate() {
            if (s as usize) < n_stops && secs >= 0 {
                let h = q.access_late.get(n).copied().unwrap_or(0).clamp(0, DAY);
                let (total, mut slot) = (secs.saturating_add(h), self.s.stop_slot.get(s));
                if slot != NONE && self.s.hot[slot as usize].sflags & F_ACCESS != 0 {
                    if let Some(entry) = self.s.acc_stops.iter_mut().find(|x| x.0 == s && total < x.2) {
                        (entry.2, entry.3) = (total, h);
                    }
                } else {
                    if slot == NONE {
                        slot = self.s.alloc_slot(s);
                    }
                    self.s.hot[slot as usize].sflags |= F_ACCESS;
                    *self.s.sflags.get_mut(s, 0) |= F_ACCESS;
                    self.s.acc_stops.push((s, slot, total, h));
                }
            }
        }
        let mut seeds = std::mem::take(&mut self.s.seeds);
        timed!(12, {
            for n in 0..self.s.acc_stops.len() {
                let (s, _, a, late) = self.s.acc_stops[n];
                if N == 1 {
                    self.seeds_at(s, a, a - late, 0, false, &mut seeds);
                    continue;
                }
                for (layer, extra, board) in self.start_layers(s, 0) {
                    if !board {
                        continue;
                    }
                    let a = a + extra;
                    self.seeds_at(s, a, a - late, layer as u8, false, &mut seeds);
                }
            }
            if N > 1 && self.w0 != INF {
                for &(t, w) in q.via[0].leave.iter().filter(|&&(t, w)| (t as usize) < n_stops && w >= 0) {
                    for (layer, extra, _) in self.start_layers(t, 1).filter(|l| l.2) {
                        let a = self.w0 + self.stays[0] + w + extra;
                        self.seeds_at(t, a, a, layer as u8, true, &mut seeds);
                    }
                }
            }
        });
        count!(1, seeds.len());
        let access = self.access_slots();
        if window == 0 {
            self.run_seed_batch::<N>(q.from, &seeds, &access, out);
        } else {
            if N == 1 {
                seeds.sort_unstable_by(|a, b| b.tau.cmp(&a.tau).then(a.trip.cmp(&b.trip)).then(a.pos.cmp(&b.pos)));
            } else {
                seeds.sort_unstable_by(|a, b| {
                    b.tau.cmp(&a.tau).then(a.trip.cmp(&b.trip)).then(a.pos.cmp(&b.pos)).then(a.lv.cmp(&b.lv))
                });
            }
            let (mut i, mut known) = (0, q.known.iter().peekable());
            while i < seeds.len() {
                let (tau, start) = (seeds[i].tau, i);
                while let Some(&(_, arr, transfers)) = known.next_if(|j| j.0 >= tau) {
                    for t in self.target_best.iter_mut().skip(transfers as usize + 1) {
                        *t = (*t).min(arr);
                    }
                }
                while i < seeds.len() && seeds[i].tau == tau {
                    i += 1;
                }
                self.run_seed_batch::<N>(tau, &seeds[start..i], &access, out);
            }
        }
        seeds.clear();
        self.s.seeds = seeds;
    }

    fn run_onboard<const N: usize>(&mut self, ob: Onboard, out: &mut Vec<Journey>) {
        let day = ob.date - self.q.date;
        if ob.trip as usize >= self.tt.trips.len() || day.abs() > MAX_DAY as i32 {
            return;
        }
        let pat = &self.patterns[self.trips[ob.trip as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        if ob.next_pos as usize >= n {
            return;
        }
        let mut cur = self.inst(ob.trip, day as i8, ob.next_pos);
        if day < 0 {
            self.eve.set(true);
        }
        cur.onboard = true;
        self.ride_stamp = self.next_stamp();
        for i in ob.next_pos as usize..n {
            let st = self.pattern_stops[off + i];
            if self.pattern_flags[off + i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(self.times, i).max(self.q.from);
                let lo = if N == 1 { 0 } else { cur.lay as u32 * self.s.n_stops as u32 };
                let sf = self.s.sflags.get(lo + st);
                self.try_arrive::<N>(0, lo, st, sf, a, &mut cur, i);
            }
            if N > 1 && !cur.skipped(i) {
                cur.lay = self.passed(cur.lay, st);
            }
        }
        self.follow::<N>(0, &mut cur);
        self.transfers::<N>(0);
        self.rounds_from::<N>(1);
        self.collect(out);
    }

    fn to_via(&self, k: usize, x: u32, legs: &mut Vec<Leg>) -> Option<(usize, usize, Secs)> {
        let s = &*self.s;
        let (j, o) = ((x - VIA_PAR) as usize / 2, (x - VIA_PAR) as usize % 2);
        let fv = opt_idx(self.vbest[j][k][o].1)?;
        let slot = opt_idx(s.stop_slot.get(fv))? as usize;
        let a = s.lab[slot][k].ride;
        let at = a + s.egress[slot];
        legs.push(Leg::ToVia { via: j as u8, from: fv % s.n_stops as u32, dep: a, arr: at });
        Some((j, slot, at))
    }

    fn leave_walk(&self, j: usize, t: StopIdx) -> Option<Secs> {
        self.q.via[j].leave.iter().filter(|l| l.0 == t && l.1 >= 0).map(|l| l.1).min()
    }

    fn build(&self, mut k: usize, vs: StopIdx) -> Option<Journey> {
        let (tt, s, q, n_st) = (self.tt, &*self.s, self.q, self.s.n_stops as u32);
        let slot_of = |vs: u32| opt_idx(s.stop_slot.get(vs)).map(|x| x as usize);
        let mut legs = Vec::with_capacity(2 * k + 3);
        let (arr, mut slot) = if vs >= VIA_PAR {
            let mut to = Vec::with_capacity(1);
            let (j, slot, at) = self.to_via(k, vs, &mut to)?;
            let dep = at + self.stays[j];
            let arr = dep + self.to_dest;
            legs.push(Leg::FromVia { via: j as u8, to: NONE, dep, arr });
            legs.extend(to);
            (arr, slot)
        } else {
            let slot = slot_of(vs)?;
            let a = s.lab[slot][k].ride;
            let arr = a + s.egress[slot];
            legs.push(Leg::Egress { from: vs % n_st, dep: a, arr });
            (arr, slot)
        };
        let dep;
        loop {
            let mut rec = *s.boards.get(s.par[slot].board[k] as usize)?;
            let mut to_pos = s.par[slot].pos[k] as usize;
            let (first_dep, board_stop);
            loop {
                let c = self.inst(rec.trip, rec.day, rec.pos);
                let pat = &self.patterns[self.trips[rec.trip as usize].pattern as usize];
                let (r_dep, r_arr) = if rec.onboard() {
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
                    onboard: rec.onboard(),
                });
                if rec.prev == NONE {
                    (first_dep, board_stop) = (r_dep, self.pattern_stops[pat.stops_off as usize + rec.pos as usize]);
                    break;
                }
                rec = *s.boards.get(rec.prev as usize)?;
                to_pos = self.patterns[self.trips[rec.trip as usize].pattern as usize].n_stops as usize - 1;
            }
            if rec.onboard() {
                dep = q.from;
                break;
            }
            if k == 0 {
                return None;
            }
            let off = rec.layer() as u32 * n_st;
            let after = |j: usize| -> Secs { self.stays[j + 1..rec.layer()].iter().sum() };
            if rec.vstart() {
                let (w, on) = (self.leave_walk(0, board_stop)?, first_dep - after(0));
                dep = on - w - self.stays[0] - self.w0;
                legs.push(Leg::FromVia { via: 0, to: board_stop, dep: on - w, arr: on });
                legs.push(Leg::ToVia { via: 0, from: NONE, dep, arr: dep + self.w0 });
                break;
            }
            if k == 1 && q.onboard.is_none() {
                let acc = s.acc_stops.iter().find(|x| x.0 == board_stop)?.2;
                let extra: Secs = self.stays[..rec.layer()].iter().sum();
                dep = first_dep - acc - extra;
                legs.push(Leg::Access { to: board_stop, dep, arr: dep + acc });
                break;
            }
            k -= 1;
            let from_vs = opt_idx(s.par[slot_of(off + board_stop)?].from[k])?;
            if from_vs >= VIA_PAR {
                let j = (from_vs - VIA_PAR) as usize / 2;
                let (on, w) = (first_dep - self.margin - after(j), self.leave_walk(j, board_stop)?);
                legs.push(Leg::FromVia { via: j as u8, to: board_stop, dep: on - w, arr: on });
                slot = self.to_via(k, from_vs, &mut legs)?.1;
                continue;
            }
            let (from, from_slot) = (from_vs % n_st, slot_of(from_vs)?);
            let t_dep = s.lab[from_slot][k].ride;
            let (var_m, fix_s, walk) = if from == board_stop {
                (0, 0, 0)
            } else {
                let (v, f) = self.fp?.get(from, board_stop)?;
                (v, f, ceil_walk_secs(v, f, self.speed))
            };
            let stay: Secs = self.stays[(from_vs / n_st) as usize..rec.layer()].iter().sum();
            legs.push(Leg::Transfer { from, to: board_stop, dep: t_dep, arr: t_dep + walk, var_m, fix_s, stay });
            slot = from_slot;
        }
        legs.reverse();
        for i in 1..legs.len() {
            if let (Leg::Ride { arr: r, .. }, Leg::Transfer { dep, stay, .. }) = (legs[i - 1], &mut legs[i]) {
                *stay += (*dep - r).max(0);
            }
        }
        let rides = legs.iter().filter(|l| matches!(l, Leg::Ride { stay_seated: false, .. })).count();
        Some(Journey { dep, arr, transfers: rides.saturating_sub(1) as u8, legs })
    }
}

fn finalize(mut v: Vec<Journey>) -> Vec<Journey> {
    v.sort_by(|a, b| a.dep.cmp(&b.dep).then(a.arr.cmp(&b.arr)).then(a.transfers.cmp(&b.transfers)));
    let keep: Vec<bool> = (0..v.len())
        .map(|i| {
            let a = &v[i];
            !(0..v.len()).any(|j| {
                if i == j {
                    return false;
                }
                let b = &v[j];
                b.dep >= a.dep
                    && b.arr <= a.arr
                    && b.transfers <= a.transfers
                    && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers || j < i)
            })
        })
        .collect();
    let mut it = keep.into_iter();
    v.retain(|_| it.next().unwrap());
    v
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_layer_keys_fit_below_the_via_codes() {
        use super::{layers_fit, L, VIA_PAR};
        let most = VIA_PAR as usize / L;
        assert!(layers_fit(66_694) && layers_fit(most));
        assert!(!layers_fit(most + 1) && !layers_fit(usize::MAX / 2));
    }
}
