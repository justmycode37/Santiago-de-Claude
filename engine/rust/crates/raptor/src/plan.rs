//! Range RAPTOR journey search with per-round labels and query-anchored paged scratch.

use crate::{
    Boardable, DaySet, Journey, Leg, Onboard, PatDays, Query, Router, Via, ENT_BITS, MAX_DAY, MAX_RIDES, MAX_VIA,
};
use kante_core::time::{Date, Secs, DAY};
use kante_core::timetable::{Pattern, Trip, TripTimes};
use kante_core::{
    walk_secs, DelayBounds, Footpaths, LiveView, PatternIdx, StopIdx, Timetable, TripIdx, TripLive, FLAG_NO_DROPOFF,
    FLAG_NO_PICKUP, NONE,
};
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
pub(crate) const L: usize = MAX_VIA + 1;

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
        self.ensure_within(n, anchor, init, WIN)
    }
    /// With a window of `win`, a power of two.
    pub(crate) fn ensure_within(&mut self, n: usize, anchor: usize, init: T, win: usize) -> bool {
        debug_assert!(win.is_power_of_two() && win >= Self::PAGE);
        let (want_win, pages, mut reset) = (n.min(win), n.div_ceil(Self::PAGE).max(1), false);
        if self.win.len() != want_win {
            self.win = vec![init; want_win];
            reset = true;
        }
        self.win_base = if n <= win { 0 } else { anchor & !(win - 1) };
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
            if crate::COMPACT && self.pool.capacity() < need {
                self.pool.reserve_exact(need - self.pool.len() + (4 << PAGE_BITS));
            }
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

/// What a search knows of a stop it has come to.
#[derive(Clone, Copy)]
struct SlotHot {
    /// The soonest so far with the rides of the round, valid with the stamp of it.
    ride: Secs,
    ready: Secs,
    bound: Secs,
    ride_stamp: u16,
    ready_stamp: u16,
    /// Its label with the fewest rides, the others are linked from there.
    first: Label,
}
const NO_LABEL: u8 = u8::MAX;
const EMPTY_HOT: SlotHot = SlotHot {
    ride: INF,
    ready: INF,
    bound: INF,
    ride_stamp: 0,
    ready_stamp: 0,
    first: Label { ride: INF, ready: INF, board: NONE, from: NONE, next: NONE, pos: 0, k: NO_LABEL, sflags: 0 },
};

/// A stop with `k` rides: when a ride gets there, on what (`board`, `pos`), and when one is ready to board there, from where.
/// Only where that is sooner than with fewer rides, so that most stops have one or two of the up to [`R`].
#[derive(Clone, Copy)]
struct Label {
    ride: Secs,
    ready: Secs,
    board: u32,
    from: StopIdx,
    next: u32,
    pos: u16,
    k: u8,
    /// Of the stop, only in its first label.
    sflags: u8,
}
const _: () = assert!(std::mem::size_of::<Label>() == 24 && std::mem::size_of::<SlotHot>() == 40);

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
    labels: Vec<Label>,
    /// Labels that are free again.
    free: u32,
    stamp: u16,
    egress: Vec<Secs>,
    queue_pos: PatPos,
    touched: Vec<StopIdx>,
    marked: Vec<(StopIdx, u32)>,
    improved: Vec<(StopIdx, u32)>,
    queue: Vec<PatternIdx>,
    acc_stops: Vec<(StopIdx, u32, Secs, Secs)>,
    /// Compact: what leaves from the stop that is looked at.
    here: Vec<Boardable>,
    due: Vec<(Secs, u32)>,
    boards: Vec<Board>,
    seeds: Vec<Seed>,
    cont_done: FxHashMap<u32, u8>,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_PLAN }>,
}

#[inline]
fn add<T>(v: &mut Vec<T>, x: T) {
    room(v, 1);
    v.push(x);
}
/// Room for `more`: an eighth at a time where memory is dear (all of it counts once it is written to).
#[inline]
fn room<T>(v: &mut Vec<T>, more: usize) {
    if v.capacity() - v.len() < more {
        let len = v.len();
        v.reserve_exact(more.max(if crate::COMPACT { len / 8 } else { len }).max(1024));
    }
}

/// Of `more`, which is in order, what may be among the `most` first of all that was added. `last`: none after it is.
fn add_first<T: Copy + Ord>(all: &mut Vec<T>, last: &mut T, more: impl Iterator<Item = T>, most: usize) {
    all.extend(more.take_while(|x| x < last).take(most));
    if all.len() > 2 * most {
        *last = *all.select_nth_unstable(most - 1).1;
        all.truncate(most);
    }
}

impl Scratch {
    fn ensure(&mut self, n_stops: usize, layers: usize, n_patterns: usize, anchor_stop: usize, anchor_pat: usize) {
        (self.n_stops, self.n_patterns) = (n_stops, n_patterns);
        debug_assert!(self.labels.is_empty());
        self.free = NONE;
        self.stop_slot.ensure(n_stops * layers, anchor_stop, NONE);
        self.sflags.ensure(n_stops * layers, anchor_stop, 0);
        self.queue_pos.ensure(n_patterns, anchor_pat, u16::MAX);
    }

    #[inline]
    fn alloc_slot(&mut self, stop: StopIdx) -> u32 {
        let id = self.touched.len() as u32;
        add(&mut self.touched, stop);
        *self.stop_slot.get_mut(stop, NONE) = id;
        *self.sflags.get_mut(stop, 0) |= F_SLOT;
        room(&mut self.hot, 1);
        self.hot.push(EMPTY_HOT);
        id
    }

    /// The label of a slot with `k` rides, if it is still of use.
    #[inline]
    fn label(&self, slot: usize, k: usize) -> Option<&Label> {
        let mut l = &self.hot[slot].first;
        while (l.k as usize) < k && l.next != NONE {
            l = &self.labels[l.next as usize];
        }
        (l.k as usize == k).then_some(l)
    }

    /// The soonest with at most `k` rides.
    #[inline]
    fn soonest(&self, slot: usize, k: usize, of: impl Fn(&Label) -> Secs) -> Secs {
        let (mut l, mut best) = (&self.hot[slot].first, INF);
        while l.k as usize <= k {
            best = best.min(of(l));
            if l.next == NONE {
                break;
            }
            l = &self.labels[l.next as usize];
        }
        best
    }

    /// Puts a label where there is room.
    #[inline]
    fn keep_label(&mut self, l: Label) -> u32 {
        let at = self.free;
        if at == NONE {
            room(&mut self.labels, 1);
            self.labels.push(l);
            return self.labels.len() as u32 - 1;
        }
        self.free = std::mem::replace(&mut self.labels[at as usize], l).next;
        at
    }

    /// Sets the label with `k` rides. With more rides only what is sooner than `ride` and `ready` stays: rounds go up
    /// within a batch, so those are of later departures, and no journey is made of them any more.
    #[inline]
    fn set_label(&mut self, slot: usize, k: usize, ride: Secs, ready: Secs, set: impl FnOnce(&mut Label)) {
        let first = self.hot[slot].first;
        let new = Label { ride: INF, ready: INF, board: NONE, from: NONE, next: NONE, pos: 0, k: k as u8, sflags: 0 };
        // (NONE: the first one)
        let mut at = NONE;
        if first.k as usize > k {
            let next = if first.k == NO_LABEL { NONE } else { self.keep_label(first) };
            self.hot[slot].first = Label { next, sflags: first.sflags, ..new };
        } else if (first.k as usize) < k {
            let mut before = NONE;
            at = first.next;
            while at != NONE && (self.labels[at as usize].k as usize) < k {
                (before, at) = (at, self.labels[at as usize].next);
            }
            if at == NONE || self.labels[at as usize].k as usize != k {
                at = self.keep_label(Label { next: at, ..new });
                self.at_mut(slot, before).next = at;
            }
        }
        let l = self.at_mut(slot, at);
        set(l);
        let (mut before, mut at) = (at, l.next);
        while at != NONE {
            let l = &mut self.labels[at as usize];
            if l.ride >= ride {
                l.ride = INF;
            }
            if l.ready >= ready {
                l.ready = INF;
            }
            let next = l.next;
            if l.ride == INF && l.ready == INF {
                l.next = self.free;
                self.free = at;
                self.at_mut(slot, before).next = next;
            } else {
                before = at;
            }
            at = next;
        }
    }

    #[inline]
    fn at_mut(&mut self, slot: usize, at: u32) -> &mut Label {
        match at {
            NONE => &mut self.hot[slot].first,
            at => &mut self.labels[at as usize],
        }
    }

    fn heap_bytes(&self) -> usize {
        use std::mem::size_of;
        self.stop_slot.heap_bytes()
            + self.sflags.heap_bytes()
            + self.queue_pos.heap_bytes()
            + self.hot.capacity() * size_of::<SlotHot>()
            + self.labels.capacity() * size_of::<Label>()
            + (self.egress.capacity() + self.touched.capacity() + self.queue.capacity()) * 4
            + (self.marked.capacity() + self.improved.capacity()) * 8
            + self.acc_stops.capacity() * size_of::<(StopIdx, u32, Secs, Secs)>()
            + self.boards.capacity() * size_of::<Board>()
            + self.seeds.capacity() * size_of::<Seed>()
            + self.here.capacity() * size_of::<Boardable>()
            + self.due.capacity() * 8
    }
}

static SCRATCH: kante_core::pool::Pool<Scratch> = kante_core::pool::Pool::new(Scratch::default);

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
    ride_stamp: u16,
    ready_stamp: u16,
    eve: Cell<bool>,
    nl: usize,
    stays: [Secs; MAX_VIA],
    vbest: [[[(Secs, u32); 2]; R]; MAX_VIA],
    vdirty: u8,
    w0: Secs,
    to_dest: Secs,
}

fn pick(v: [Secs; 2], own: bool) -> (Secs, usize) {
    if own || v[0] <= v[1] {
        (v[0], 0)
    } else {
        (v[1], 1)
    }
}

pub(crate) fn plan(rt: &Router, q: &Query) -> Vec<Journey> {
    let walk = |w: Option<Secs>| w.is_some_and(|w| w >= 0);
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    let (via_start, via_end) =
        (vias.first().is_some_and(|v| walk(v.from_origin)), vias.last().is_some_and(|v| walk(v.to_dest)));
    if (q.egress.is_empty() && !via_end) || (q.onboard.is_none() && q.access.is_empty() && !via_start) {
        return Vec::new();
    }
    let days = rt.days.set(rt, q.date);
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
        days.boardable(rt, anchor_stop as StopIdx).next().map_or(0, |b| b.pattern as usize)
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

impl<'a> Engine<'a> {
    fn next_stamp(&mut self) -> u16 {
        let s = &mut *self.s;
        s.stamp = s.stamp.wrapping_add(1);
        if s.stamp == 0 {
            for h in &mut s.hot {
                (h.ride_stamp, h.ready_stamp) = (0, 0);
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
                    self.s.hot[slot as usize].first.sflags |= F_EGRESS;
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
                self.s.hot[slot].first.sflags |= f;
                *self.s.sflags.get_mut(vs, 0) |= f;
            }
            for &(s, secs) in v.arrive.iter().filter(|&&(s, secs)| (s as usize) < n && secs >= 0) {
                let slot = self.egress_slot((j * n) as u32 + s);
                self.s.hot[slot].first.sflags |= F_EGRESS;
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
        s.hot.clear();
        s.hot.shrink_to(MAX_KEEP_SLOTS);
        s.labels.clear();
        s.labels.shrink_to(2 * MAX_KEEP_SLOTS);
        s.free = NONE;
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
        s.here.shrink_to(1024);
        s.due.shrink_to(1024);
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
            room(&mut self.s.boards, 1);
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
        let ((pmin, pmax), wraps, mut best_dep, mut best) = ((h.min, h.max), h.wraps, before, None);
        for d in 0..3usize {
            let (shift, date) = (self.days.shift(d as i32 - 1), self.q.date + d as Date - 1);
            if let Some((lv, back)) = self.live.and_then(|lv| self.pat_back(d, p).map(|b| (lv, b))) {
                let lo = t.saturating_sub(back);
                if pmax + shift < lo {
                    continue;
                }
                let early = self.bounds[d].early(p);
                if pmin + shift >= best_dep.saturating_add(early) {
                    continue;
                }
                let col = self.days.column(self.tt, h, d, i);
                let target = sub_shift(lo, shift);
                let mut first_slot = None;
                for j in col.first_at(target).into_iter().flat_map(|j| col.from(j)) {
                    let sd = col.at(j) + shift;
                    if sd >= best_dep.saturating_add(early) {
                        break;
                    }
                    let l = lv.trip(date, col.trip(j));
                    let Some(ld) = live_dep(l, i, sd) else { continue };
                    if ld >= t {
                        let slot = *first_slot.get_or_insert(j);
                        if ld < best_dep {
                            (best_dep, best) = (ld, Some((col.trip(j), d, slot, l)));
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
                let col = self.days.column(self.tt, h, d, i);
                let target = sub_shift(t, shift);
                if let Some(j) = col.first_at(target) {
                    let dep = col.at(j) + shift;
                    if dep < best_dep {
                        (best_dep, best) = (dep, Some((col.trip(j), d, j, None)));
                    }
                    if self.live.is_none() && !wraps {
                        break;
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
    fn prev_dep_ge(&self, h: &PatDays, i: usize, c: &Cur<'a>, r: Secs) -> bool {
        let d = (c.day + 1) as usize;
        let col = self.days.column(self.tt, h, d, i);
        if let Some(j) = col.before(c.slot as usize) {
            return col.at(j) + c.shift >= r;
        }
        for dd in (0..d).rev() {
            let shift = self.days.shift(dd as i32 - 1);
            if h.max + shift < r {
                return false;
            }
            let col = self.days.column(self.tt, h, dd, i);
            if let Some(j) = col.last() {
                return col.at(j) + shift >= r;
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
            let (col, date) = (self.days.column(self.tt, h, d, i), self.q.date + d as Date - 1);
            let target = sub_shift(slo, shift);
            for j in col.first_at(target).into_iter().flat_map(|j| col.from(j)) {
                let sd = col.at(j) + shift;
                if sd > shi {
                    break;
                }
                let Some(ld) = live_dep(live.and_then(|l| l.trip(date, col.trip(j))), i, sd) else { continue };
                if ld >= lo && ld <= hi {
                    f(col.trip(j), d as i8 - 1, ld);
                }
            }
        }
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
        if a.saturating_add(self.min_egress) >= self.target_best[k] {
            return (NONE, false);
        }
        let vs = if N == 1 { s } else { off + s };
        let (slot, loaded) = if sf & F_SLOT != 0 { (self.s.stop_slot.get(vs), true) } else { (NONE, false) };
        let slot = self.arrive_checked::<N>(k, off, s, slot, a, cur, i);
        (slot, loaded || slot != NONE)
    }

    /// Whether being at `vs` at `t` after `k` rides, with at least `more` to come, cannot improve any answer.
    #[inline]
    fn hopeless(&mut self, k: usize, vs: u32, t: Secs, boarding: bool, more: usize) -> bool {
        let all = k + self.q.rides.map_or(more, |r| r.left(self.rt, vs, boarding).max(more));
        all > self.rounds || self.lb.prune(vs, t, self.target_best[all]) || self.via_hopeless(vs, t, k + more)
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
        a: Secs,
        cur: &mut Cur<'a>,
        pos: usize,
    ) -> u32 {
        if slot != NONE {
            let (s, si) = (&mut *self.s, slot as usize);
            if s.hot[si].ride_stamp != self.ride_stamp {
                s.hot[si].ride = s.soonest(si, k, |l| l.ride);
                s.hot[si].ride_stamp = self.ride_stamp;
            }
            if a >= s.hot[si].ride {
                return slot;
            }
        }
        if self.hopeless(k, off + stop, a, false, 0) {
            return slot;
        }
        let vs = if N == 1 { stop } else { off + stop };
        if slot == NONE {
            slot = self.s.alloc_slot(vs);
        }
        let si = slot as usize;
        (self.s.hot[si].ride, self.s.hot[si].ride_stamp) = (a, self.ride_stamp);
        count!(8);
        let rec = self.rec(cur);
        let s = &mut *self.s;
        s.set_label(si, k, a, INF, |l| (l.ride, l.board, l.pos) = (a, rec, pos as u16));
        let fl = s.hot[si].first.sflags;
        if fl & F_IMPROVED == 0 {
            s.hot[si].first.sflags = fl | F_IMPROVED;
            add(&mut s.improved, (vs, slot));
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
        if a.saturating_add(self.min_egress) < self.target_best[k] {
            let slot = self.s.stop_slot.get(off + stop);
            self.arrive_checked::<L>(k, off, stop, slot, a, cur, pos);
        }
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
        if s.hot[si].ready_stamp != self.ready_stamp {
            s.hot[si].ready = s.soonest(si, k, |l| l.ready);
            s.hot[si].ready_stamp = self.ready_stamp;
        }
        s.hot[si].ready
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
        (s.hot[ti].ready, s.hot[ti].ready_stamp) = (cand, self.ready_stamp);
        s.set_label(ti, k, INF, cand, |l| (l.ready, l.from) = (cand, from));
        let fl = s.hot[ti].first.sflags;
        if fl & F_MARKED == 0 {
            s.hot[ti].first.sflags = fl | F_MARKED;
            *s.sflags.get_mut(to, 0) |= F_MARKED;
            add(&mut s.marked, (to, to_slot));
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
            && cur.dep(self.times, i) >= self.s.label(slot as usize, 0).map_or(INF, |l| l.ready)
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
            // (a trip, a layer and one of the days around that of the search)
            let key = b << 5 | (lay as u32) << 3 | (day + MAX_DAY as i8) as u32;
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
        h.through || h.wraps || (self.live.is_some() && (0..3).any(|d| self.pat_back(d, p).is_some()))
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
            if e.q.window > 0 && first.lay == 0 {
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
        for d in 0..3 {
            let day = d as i8 - 1;
            let shift = self.days.shift(day as i32);
            let (back, early) = self.pat_back(d, p).map_or((0, 0), |b| (b, self.bounds[d].early(p)));
            let lo = sub_shift(ready.start.saturating_sub(back), shift);
            let before = if through { ready.end } else { ready.end.min(limit) };
            if h.max < lo || h.min + shift - early >= before.min(self.target_best[k]) {
                continue;
            }
            let col = self.days.column(self.tt, h, d, i);
            let start = if day == first.day && i == first.pos as usize && first.slot != NONE {
                first.slot as usize
            } else {
                match col.first_at(lo) {
                    Some(j) => j,
                    None => continue,
                }
            };
            let mut reference = *first;
            let mut end = first_end;
            let mut scheduled = false;
            for j in col.from(start) {
                let earliest_dep = col.at(j) + shift - early;
                let cutoff = before.min(self.target_best[k]);
                if earliest_dep >= cutoff {
                    break;
                }
                let trip = col.trip(j);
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
        let h = &self.days.pat(self.rt, p);
        if h.mode & self.q.modes == 0 {
            return;
        }
        let check_others = self.needs_alternatives(h, p);
        let plain = !h.wraps;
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
                    let (r, upper) = (self.s.hot[si].ready, self.s.hot[si].bound);
                    if r < upper {
                        if let Some(nc) = self.earliest(h, p, i, r, upper) {
                            count!(6);
                            if check_others {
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
                    let (r, bound) = (self.s.hot[si].ready, self.s.hot[si].bound);
                    let upper = bound.min(times[c.base + 2 * i + 1] + c.t0);
                    if check_others {
                        self.ride_alternatives::<1>(k, h, p, i, &c, r..bound);
                    } else if r < upper && (!(plain && c.slot != NONE) || self.prev_dep_ge(h, i, &c, r)) {
                        if let Some(nc) = self.earliest(h, p, i, r, upper) {
                            self.follow::<1>(k, &mut c);
                            count!(6);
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
        let h = &self.days.pat(self.rt, p);
        if h.mode & self.q.modes == 0 {
            return;
        }
        let check_others = self.needs_alternatives(h, p);
        let plain = !h.wraps;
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
                let (r, bound) = (self.s.hot[si].ready, self.s.hot[si].bound);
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
                    Some(c) if plain && c.slot != NONE && !again => self.prev_dep_ge(h, i, c, r),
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

    /// The patterns with a departure from `s` between `ready` and `bound`, by day and time, no more than `budget` departures: `false` if there are more.
    /// (Compact: found pattern by pattern, as `DayData::stop_departures` has them in a list.)
    fn list_due(
        &mut self,
        s: StopIdx,
        here: &[Boardable],
        ready: Secs,
        bound: Secs,
        mut found: impl FnMut(PatternIdx, u16, &mut PatPos),
    ) -> bool {
        let (mut budget, mut due) = (2 * here.len() + 8, std::mem::take(&mut self.s.due));
        let mut fits = true;
        for d in 0..3usize {
            let shift = self.days.shift(d as i32 - 1);
            let (back, ahead) = match self.live {
                Some(_) => self.stop_back(d, s).map_or((0, 0), |b| (b, self.bounds[d].early_departure(s))),
                None => (0, 0),
            };
            let (from, to) =
                (sub_shift(ready.saturating_sub(back), shift).max(0), sub_shift(bound.saturating_add(ahead), shift));
            due.clear();
            // Of all of them together one more than there is room for, the first ones: that says that there are more.
            let (most, mut last) = (budget + 1, (Secs::MAX, u32::MAX));
            for (n, b) in here.iter().enumerate() {
                let h = self.days.pat(self.rt, b.pattern);
                if h.max < from || h.min >= to {
                    continue;
                }
                let col = self.days.column(self.tt, &h, d, b.pos as usize);
                let Some(first) = col.first_at(from) else { continue };
                let more = col.from(first).map(|j| (col.at(j), n as u32)).take_while(|x| x.0 < to);
                add_first(&mut due, &mut last, more, most);
            }
            due.sort_unstable();
            for &(_, n) in &due {
                if budget == 0 {
                    fits = false;
                    break;
                }
                budget -= 1;
                count!(2);
                let b = here[n as usize];
                found(b.pattern, b.pos, &mut self.s.queue_pos);
            }
            if !fits {
                break;
            }
        }
        self.s.due = due;
        fits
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
                add(queue, p);
                *slot = pos;
            } else if pos < *slot {
                *slot = pos;
            }
        };
        timed!(
            14,
            for (n, &(s, slot)) in marked.iter().enumerate() {
                if let Some(&(next, slot)) = marked.get(n + 6) {
                    crate::soon(&tt.stop_pattern_off, next as usize % self.s.n_stops);
                    crate::soon(&self.s.hot, slot as usize);
                }
                if let Some(&(next, _)) = marked.get(n + 3).filter(|_| crate::COMPACT) {
                    let off = tt.stop_pattern_off[next as usize % self.s.n_stops] as usize;
                    crate::soon(&tt.stop_patterns, off);
                    crate::soon(&tt.stop_patterns, off + 8);
                }
                let s = if N == 1 { s } else { s % self.s.n_stops as u32 };
                let si = slot as usize;
                if crate::COMPACT {
                    let bound = self.s.hot[si].bound;
                    let mut here = std::mem::take(&mut self.s.here);
                    here.clear();
                    here.extend(days.boardable(self.rt, s));
                    let ready = self.s.hot[si].ready;
                    if bound == INF
                        || here.len() <= 1
                        || !self.list_due(s, &here, ready, bound, |p, pos, qp| enqueue(qp, &mut queue, p, pos))
                    {
                        for &Boardable { pattern: p, pos, mode } in &here {
                            if mode & modes != 0 {
                                enqueue(&mut self.s.queue_pos, &mut queue, p, pos);
                            }
                        }
                    }
                    self.s.here = here;
                    continue;
                }
                let all = days.boardable_made(s);
                let bound = self.s.hot[si].bound;
                let mut listed = bound != INF && all.len() > 1;
                if listed {
                    let (ready, mut budget, list) = (self.s.hot[si].ready, 2 * all.len() + 8, tt.stop_patterns(s));
                    'days: for d in 0..3usize {
                        let (day, shift) = (&days.days[d], days.shift(d as i32 - 1));
                        let Some(deps) = day.stop_departures(s) else {
                            listed = false;
                            break;
                        };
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
                    count!(2, all.len());
                    for &Boardable { pattern: p, pos, mode } in all {
                        if mode & modes != 0 {
                            enqueue(&mut self.s.queue_pos, &mut queue, p, pos);
                        }
                    }
                }
            }
        );
        #[cfg(test)]
        if ORDERED.get() {
            queue.sort_unstable();
        }
        timed!(
            15,
            for (n, &p) in queue.iter().enumerate() {
                if let Some(&next) = queue.get(n + 8) {
                    crate::soon(self.patterns, next as usize);
                }
                if let Some(&next) = queue.get(n + 4) {
                    let pat = &self.patterns[next as usize];
                    let at = pat.stops_off as usize + *self.s.queue_pos.get_existing_mut(next) as usize;
                    crate::soon(self.pattern_stops, at);
                    crate::soon(self.pattern_flags, at);
                    if crate::COMPACT {
                        crate::soon(self.trip_times, (pat.trips_off + pat.n_trips / 2) as usize);
                        crate::soon(self.trip_times, (pat.trips_off + pat.n_trips) as usize - 1);
                    }
                }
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
            self.s.hot[slot as usize].first.sflags &= !F_MARKED;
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
        if ORDERED.get() {
            improved.sort_unstable();
        }
        let (onward, n_stops) = (k < self.rounds, self.s.n_stops);
        self.ready_stamp = self.next_stamp();
        let fp_slices = self.fp.map(|fp| (fp.off.as_slice(), fp.edges.as_slice()));
        let (speed, max_walk) = (self.speed, self.q.max_walk);
        for (n, &(vs, slot)) in improved.iter().enumerate() {
            if let (Some((off, edges)), Some(&(next, slot))) = (fp_slices.filter(|_| onward), improved.get(n + 4)) {
                crate::soon(&self.s.hot, slot as usize);
                crate::soon(edges, off[next as usize % n_stops] as usize);
            }
            let si = slot as usize;
            self.s.hot[si].first.sflags &= !F_IMPROVED;
            if !onward {
                continue;
            }
            let s = if N == 1 { vs } else { vs % n_stops as u32 };
            let off = vs - s;
            let a = self.s.hot[si].ride + self.margin;
            if a.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.hopeless(k, vs, a, false, 1) {
                continue;
            }
            let best = self.ready_star(k, slot);
            self.set_ready::<N>(k, off, s, slot, a, vs, best);
            if let Some((fp_off, fp_edges)) = fp_slices {
                for &e in &fp_edges[fp_off[s as usize] as usize..fp_off[s as usize + 1] as usize] {
                    if e.to == s || e.to as usize >= n_stops || e.fix_s as Secs > max_walk {
                        continue;
                    }
                    let w = ceil_walk_secs(e.var_m, e.fix_s, speed);
                    if w > max_walk {
                        continue;
                    }
                    count!(9);
                    let cand = a + w;
                    if cand.saturating_add(self.min_egress) >= self.target_best[k + 1] {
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
            let h = &self.days.pat(self.rt, p);
            if self.needs_alternatives(h, p) {
                self.ride_alternatives::<N>(1, h, p, sd.pos as usize, &first, sd.tau..INF);
            }
        }
    }

    #[inline]
    fn seeds_at(&self, s: StopIdx, a: Secs, walk: Secs, layer: u8, vstart: bool, seeds: &mut Vec<Seed>) {
        let (q, window) = (self.q, self.q.window.max(0));
        let r0 = q.from.saturating_add(walk);
        for Boardable { pattern: p, pos, mode } in self.days.boardable(self.rt, s) {
            if mode & q.modes == 0 {
                continue;
            }
            let (i, h) = (pos as usize, &self.days.pat(self.rt, p));
            if window == 0 {
                if let Some(first) = self.earliest(h, p, i, r0, INF) {
                    seeds.push(Seed { tau: r0, trip: first.trip, pos, day: first.day, lv: lv(layer, vstart) });
                }
            } else {
                self.trips_in(h, p, i, r0, r0.saturating_add(window), |trip, day, dep| {
                    seeds.push(Seed { tau: dep - a, trip, pos, day, lv: lv(layer, vstart) });
                });
            }
        }
    }

    fn run_seed_batch<const N: usize>(
        &mut self,
        tau: Secs,
        batch: &[Seed],
        access: &[(u32, Secs)],
        out: &mut Vec<Journey>,
    ) {
        count!(0);
        // A journey is made of the rides of its own batch.
        self.s.boards.clear();
        for &(slot, a) in access {
            let ready = tau.max(self.q.from) + a;
            self.s.set_label(slot as usize, 0, INF, ready, |l| l.ready = ready);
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

    fn run_access<const N: usize>(&mut self, out: &mut Vec<Journey>) {
        let (q, window, n_stops) = (self.q, self.q.window.max(0), self.s.n_stops);
        self.s.acc_stops.clear();
        for (n, &(s, secs)) in q.access.iter().enumerate() {
            if (s as usize) < n_stops && secs >= 0 {
                let h = q.access_late.get(n).copied().unwrap_or(0).clamp(0, DAY);
                let (total, mut slot) = (secs.saturating_add(h), self.s.stop_slot.get(s));
                if slot != NONE && self.s.hot[slot as usize].first.sflags & F_ACCESS != 0 {
                    if let Some(entry) = self.s.acc_stops.iter_mut().find(|x| x.0 == s && total < x.2) {
                        (entry.2, entry.3) = (total, h);
                    }
                } else {
                    if slot == NONE {
                        slot = self.s.alloc_slot(s);
                    }
                    self.s.hot[slot as usize].first.sflags |= F_ACCESS;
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
                if a.saturating_add(self.min_egress) < self.target_best[0] {
                    let lo = if N == 1 { 0 } else { cur.lay as u32 * self.s.n_stops as u32 };
                    let slot = self.s.stop_slot.get(lo + st);
                    self.arrive_checked::<N>(0, lo, st, slot, a, &mut cur, i);
                }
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
        let a = s.label(slot, k)?.ride;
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
            let a = s.label(slot, k)?.ride;
            let arr = a + s.egress[slot];
            legs.push(Leg::Egress { from: vs % n_st, dep: a, arr });
            (arr, slot)
        };
        let dep;
        loop {
            let l = s.label(slot, k)?;
            debug_assert!(l.ride != INF);
            let (mut rec, mut to_pos) = (*s.boards.get(l.board as usize)?, l.pos as usize);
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
            let from_vs = opt_idx(s.label(slot_of(off + board_stop)?, k)?.from)?;
            if from_vs >= VIA_PAR {
                let j = (from_vs - VIA_PAR) as usize / 2;
                let (on, w) = (first_dep - self.margin - after(j), self.leave_walk(j, board_stop)?);
                legs.push(Leg::FromVia { via: j as u8, to: board_stop, dep: on - w, arr: on });
                slot = self.to_via(k, from_vs, &mut legs)?.1;
                continue;
            }
            let (from, from_slot) = (from_vs % n_st, slot_of(from_vs)?);
            let t_dep = s.label(from_slot, k)?.ride;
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
    /// The first ones of several lists in order, never much more than those kept.
    #[test]
    fn the_first_of_many_lists() {
        for most in [1usize, 2, 9, 40, 5_000] {
            let list = |n: u32| (0..n % 70).map(move |i| ((i * (n % 7 + 1) + n * 31 % 50) as i32, n));
            let (mut kept, mut last) = (Vec::new(), (i32::MAX, u32::MAX));
            for n in 0..200 {
                super::add_first(&mut kept, &mut last, list(n), most);
                assert!(kept.len() <= 2 * most);
            }
            let mut all: Vec<_> = (0..200).flat_map(list).collect();
            all.sort_unstable();
            kept.sort_unstable();
            all.truncate(most);
            kept.truncate(most);
            assert!(kept == all, "{most}");
        }
    }

    #[test]
    fn the_layer_keys_fit_below_the_via_codes() {
        use super::{layers_fit, L, VIA_PAR};
        let most = VIA_PAR as usize / L;
        assert!(layers_fit(66_694) && layers_fit(most));
        assert!(!layers_fit(most + 1) && !layers_fit(usize::MAX / 2));
    }
}
