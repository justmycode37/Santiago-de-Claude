//! Range RAPTOR journey search with per-round labels and query-anchored paged scratch.

use crate::{Boardable, DaySet, Journey, Leg, Onboard, PatDays, Query, Router, EARLY_SLACK, ENT_BITS, MAX_DAY, MAX_RIDES};
use kante_core::time::{Date, Secs, DAY};
use kante_core::timetable::{Pattern, Trip, TripTimes};
use kante_core::{walk_secs, DelayBounds, Footpaths, LiveView, PatternIdx, StopIdx, Timetable, TripIdx, TripLive, FLAG_NO_DROPOFF, FLAG_NO_PICKUP, NONE};
use rustc_hash::FxHashMap;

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
    pub fn take() -> Vec<(&'static str, u64)> {
        C.with(|c| NAMES.iter().zip(c).map(|(n, c)| (*n, if n.starts_with("us_") { c.replace(0) / 1000 } else { c.replace(0) })).collect())
    }
}
macro_rules! count {
    ($i:expr) => { count!($i, 1) };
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
const MAX_CONT_GAP: Secs = 3 * 3600;
const MAX_PACKED_TIME: Secs = 1 << (32 - ENT_BITS);
const MAX_KEEP_SLOTS: usize = 32_768;
const MAX_KEEP_BOARDS: usize = 131_072;

const F_IMPROVED: u8 = 1;
const F_MARKED: u8 = 2;
const F_EGRESS: u8 = 4;
const F_ACCESS: u8 = 8;
const F_SLOT: u8 = 16;

/// Inline exact `walk_secs(var_m, fix_s, speed).ceil() as Secs`, avoiding `ceilf` PLT calls.
#[inline(always)]
pub(crate) fn ceil_walk_secs(var_m: u16, fix_s: u16, speed: f32) -> Secs {
    let v = walk_secs(var_m as f32, fix_s as f32, speed);
    let vi = v as Secs;
    vi + ((vi as f32) < v) as Secs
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

impl<T: Copy, const PAGE_BITS: u32, const WIN: usize, const KEEP: usize, const SENTINEL: bool> Paged<T, PAGE_BITS, WIN, KEEP, SENTINEL> {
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
        if rel < self.win.len() { unsafe { *self.win.get_unchecked(rel) } } else { self.get_paged(i) }
    }
    #[inline]
    fn get_paged(&self, i: u32) -> T {
        unsafe { *self.pool.get_unchecked(self.pool_idx(i)) }
    }
    #[inline(always)]
    pub(crate) fn get_mut(&mut self, i: u32, init: T) -> &mut T {
        let rel = (i as usize).wrapping_sub(self.win_base);
        if rel < self.win.len() { unsafe { self.win.get_unchecked_mut(rel) } } else { self.get_mut_paged(i, init) }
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
        if rel < self.win.len() { unsafe { self.win.get_unchecked_mut(rel) } } else { self.get_existing_mut_paged(i) }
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
    pub(crate) fn fill(&mut self, v: T) {
        self.win.fill(v);
        self.pool.fill(v);
    }
    pub(crate) fn heap_bytes(&self) -> usize {
        (self.win.capacity() + self.pool.capacity()) * std::mem::size_of::<T>() + (self.dir.capacity() + self.mapped.capacity()) * 4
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
const EMPTY_HOT: SlotHot = SlotHot { star_ride: Star { v: INF, stamp: 0 }, star_ready: Star { v: INF, stamp: 0 }, bound: INF, sflags: 0 };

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
    onboard: bool,
}

#[derive(Clone, Copy)]
struct Seed {
    tau: Secs,
    trip: TripIdx,
    pos: u16,
    day: i8,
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
    fn ensure(&mut self, n_stops: usize, n_patterns: usize, anchor_stop: usize, anchor_pat: usize) {
        (self.n_stops, self.n_patterns) = (n_stops, n_patterns);
        self.stop_slot.ensure(n_stops, anchor_stop, NONE);
        self.sflags.ensure(n_stops, anchor_stop, 0);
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
        let n = need.next_power_of_two().max(1024);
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

#[derive(Clone, Copy)]
struct Cur<'a> {
    base: usize,
    shift: Secs,
    t0: Secs,
    live: Option<&'a TripLive>,
    trip: TripIdx,
    rec: u32,
    prev: u32,
    slot: u32,
    pos: u16,
    day: i8,
    onboard: bool,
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
    target_best: [Secs; R],
    hits: [StopIdx; R],
    ride_stamp: u32,
    ready_stamp: u32,
}

pub(crate) fn plan(rt: &Router, q: &Query) -> Vec<Journey> {
    if q.egress.is_empty() || (q.onboard.is_none() && q.access.is_empty()) {
        return Vec::new();
    }
    let days = rt.days.set(&rt.tt, &rt.pat_span, q.date);
    SCRATCH.with(|s| run(rt, &days, q, s))
}

fn run(rt: &Router, days: &DaySet, q: &Query, s: &mut Scratch) -> Vec<Journey> {
    let tt: &Timetable = &rt.tt;
    let anchor_stop = q.access.first().or_else(|| q.egress.first()).map_or(0, |&(st, _)| st as usize);
    let anchor_pat = if anchor_stop < tt.stops.len() { days.boardable(anchor_stop as StopIdx).first().map_or(0, |b| b.pattern as usize) } else { 0 };
    s.ensure(tt.stops.len(), tt.patterns.len(), anchor_stop, anchor_pat);
    let fp = (q.footpaths.off.len() == tt.stops.len() + 1).then_some(q.footpaths);
    let speed = if q.walk_speed.is_finite() && q.walk_speed > 0.05 { q.walk_speed } else { kante_core::DEFAULT_SPEED_MPS };
    let live = q.live.filter(|l| (-(MAX_DAY as i32)..=MAX_DAY as i32).any(|d| l.delay_bounds(q.date.saturating_add(d)).any()));
    let bounds = live.map_or([DelayBounds::NONE; 3], |l| [0, 1, 2].map(|d| l.delay_bounds(q.date + d - 1).fit(tt.patterns.len(), tt.stops.len())));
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
                    self.s.egress[slot as usize] = self.s.egress[slot as usize].min(secs);
                }
                self.min_egress = self.min_egress.min(secs);
            }
        }
        self.min_egress != INF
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
        self.earliest_from(h, p, i, t, before, None)
    }

    #[inline]
    fn next_after(&self, h: &PatDays, p: PatternIdx, i: usize, c: &Cur<'a>, before: Secs) -> Option<Cur<'a>> {
        let dep = c.dep(self.times, i);
        self.earliest_from(h, p, i, dep, before, Some((dep, (c.day + 1) as usize, c.slot as usize)))
    }

    fn earliest_from(&self, h: &PatDays, p: PatternIdx, i: usize, t: Secs, before: Secs, after: Option<(Secs, usize, usize)>) -> Option<Cur<'a>> {
        count!(5);
        let later = |dep: Secs, d: usize, j: usize| after.is_none_or(|a| (dep, d, j) > a);
        let (pmin, pmax) = (h.min, h.max);
        let (backs, live) = match self.live {
            None => ([None; 3], None),
            Some(lv) => {
                let b = [0, 1, 2].map(|d| self.pat_back(d, p));
                (b, (b != [None; 3]).then_some(lv))
            }
        };
        let (mut best_dep, mut best) = (before, None);
        let sched_day = |d: usize, shift: Secs, best_dep: &mut Secs, best: &mut Option<(TripIdx, usize, usize, Option<&'a TripLive>)>| -> bool {
            let (col, trips) = self.days.column(h, d, i);
            let target = (t as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs;
            let mut j = col.partition_point(|&x| x < target);
            while j < col.len() && col[j] + shift < *best_dep && !later(col[j] + shift, d, j) {
                j += 1;
            }
            if j < col.len() {
                let dep = col[j] + shift;
                if dep < *best_dep {
                    (*best_dep, *best) = (dep, Some((trips[j], d, j, None)));
                }
                return true;
            }
            false
        };
        match live {
            None => {
                let wraps = h.wraps();
                for d in 0..3usize {
                    let shift = self.days.shift(d as i32 - 1);
                    if pmax + shift < t {
                        continue;
                    }
                    if pmin + shift >= best_dep || (sched_day(d, shift, &mut best_dep, &mut best) && !wraps) {
                        break;
                    }
                }
            }
            Some(lv) => {
                for (d, &back_opt) in backs.iter().enumerate() {
                    let (shift, date) = (self.days.shift(d as i32 - 1), self.q.date + d as Date - 1);
                    let Some(back) = back_opt else {
                        if pmax + shift >= t && pmin + shift < best_dep {
                            sched_day(d, shift, &mut best_dep, &mut best);
                        }
                        continue;
                    };
                    let lo = t.saturating_sub(back);
                    if pmax + shift < lo {
                        continue;
                    }
                    if pmin + shift >= best_dep.saturating_add(EARLY_SLACK) {
                        break;
                    }
                    let (col, trips) = self.days.column(h, d, i);
                    let target = (lo as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs;
                    for j in col.partition_point(|&x| x < target)..col.len() {
                        let sd = col[j] + shift;
                        if sd >= best_dep.saturating_add(EARLY_SLACK) {
                            break;
                        }
                        let l = lv.trip(date, trips[j]);
                        let ld = match l {
                            Some(l) if l.is_skipped(i) => continue,
                            Some(l) => sd + l.dep_delay_at(i),
                            None => sd,
                        };
                        if ld >= t && ld < best_dep && later(ld, d, j) {
                            (best_dep, best) = (ld, Some((trips[j], d, j, l)));
                        }
                    }
                }
            }
        }
        best.map(|(trip, d, j, live)| {
            let TripTimes { off, start } = self.trip_times[trip as usize];
            let shift = self.days.shift(d as i32 - 1);
            Cur { base: off as usize, shift, t0: start + shift, live, trip, rec: NONE, prev: NONE, slot: j as u32, pos: i as u16, day: d as i8 - 1, onboard: false }
        })
    }

    #[inline(always)]
    fn prev_dep_ge(&self, h: &PatDays, i: usize, c: &Cur<'a>, r: Secs) -> bool {
        let d = (c.day + 1) as usize;
        if c.slot > 0 {
            return self.days.column(h, d, i).0[c.slot as usize - 1] + c.shift >= r;
        }
        for dd in (0..d).rev() {
            let shift = self.days.shift(dd as i32 - 1);
            if h.max + shift < r {
                return false;
            }
            if let Some(&x) = self.days.column(h, dd, i).0.last() {
                return x + shift >= r;
            }
        }
        false
    }

    fn trips_in(&self, h: &PatDays, p: PatternIdx, i: usize, lo: Secs, hi: Secs, mut f: impl FnMut(TripIdx, i8, Secs)) {
        let (pmin, pmax) = (h.min, h.max);
        for d in 0..3usize {
            let shift = self.days.shift(d as i32 - 1);
            let (back, ahead, live) = self.pat_back(d, p).map_or((0, 0, None), |b| (b, EARLY_SLACK, self.live));
            let (slo, shi) = (lo.saturating_sub(back), hi.saturating_add(ahead));
            if pmax + shift < slo || pmin + shift > shi {
                continue;
            }
            let ((col, trips), date) = (self.days.column(h, d, i), self.q.date + d as Date - 1);
            let target = (slo as i64 - shift as i64).clamp(Secs::MIN as i64, Secs::MAX as i64) as Secs;
            for j in col.partition_point(|&x| x < target)..col.len() {
                let sd = col[j] + shift;
                if sd > shi {
                    break;
                }
                let ld = match live.and_then(|l| l.trip(date, trips[j])) {
                    Some(l) if l.is_skipped(i) => continue,
                    Some(l) => sd + l.dep_delay_at(i),
                    None => sd,
                };
                if ld >= lo && ld <= hi {
                    f(trips[j], d as i8 - 1, ld);
                }
            }
        }
    }

    #[inline]
    fn arrive_checked(&mut self, k: usize, stop: StopIdx, mut slot: u32, a: Secs, cur: &mut Cur<'a>, pos: usize) -> u32 {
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
        (s.lab[si][k].ride, s.par[si].board[k], s.par[si].pos[k]) = (a, rec, pos as u16);
        let fl = s.hot[si].sflags;
        if fl & F_IMPROVED == 0 {
            s.hot[si].sflags = fl | F_IMPROVED;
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
    fn set_ready(&mut self, k: usize, to: StopIdx, mut to_slot: u32, cand: Secs, from: StopIdx, best: Secs) {
        if cand >= best || cand.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(to, cand, self.target_best[k + 1]) {
            return;
        }
        count!(10);
        if to_slot == NONE {
            to_slot = self.s.alloc_slot(to);
        }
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

    fn ride(&mut self, k: usize, cur: &mut Cur<'a>, from: usize) {
        let pat = &self.patterns[self.trips[cur.trip as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times);
        count!(7, n - from - 1);
        for i in from + 1..n {
            let (s, sf, mut slot, mut loaded) = (stops[i], self.s.sflags.get(stops[i]), NONE, false);
            if flags[i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(times, i);
                if a.saturating_add(self.min_egress) < self.target_best[k] {
                    if sf & F_SLOT != 0 {
                        (slot, loaded) = (self.s.stop_slot.get(s), true);
                    }
                    slot = self.arrive_checked(k, s, slot, a, cur, i);
                    loaded |= slot != NONE;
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

    #[inline]
    fn walkable(&self, slot: u32, flag: u8, cur: &Cur<'a>, i: usize, n: usize) -> bool {
        i + 1 < n && flag & FLAG_NO_PICKUP == 0 && !cur.skipped(i) && cur.dep(self.times, i) >= self.s.lab[slot as usize][0].ready
    }

    fn follow(&mut self, k: usize, cur: &mut Cur<'a>) {
        if !self.rt.trip_has_cont(cur.trip) {
            return;
        }
        let tt = self.tt;
        let n = tt.patterns[tt.trips[cur.trip as usize].pattern as usize].n_stops as usize;
        if cur.skipped(n - 1) {
            return;
        }
        let (date_a, sched_arr) = (self.q.date + cur.day as Date, tt.times[cur.base + 2 * (n - 1)] + cur.t0);
        for c in tt.continuations_from(cur.trip) {
            if c.service != NONE && !tt.service_active(c.service, date_a) {
                continue;
            }
            let b = c.to;
            if tt.patterns[tt.trips[b as usize].pattern as usize].n_stops < 2 {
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
            if live_b.is_some_and(|l| l.is_skipped(0)) {
                continue;
            }
            let shift = self.days.shift(day as i32);
            if dep0 + shift + live_b.map_or(0, |l| l.dep_delay_at(0)) < cur.arr(&tt.times, n - 1) {
                continue;
            }
            if self.s.cont_done.get(&(b, day)).is_some_and(|&done| done as usize <= k) {
                continue;
            }
            self.s.cont_done.insert((b, day), k as u8);
            let prev = self.rec(cur);
            let mut child = Cur { base, shift, t0: start + shift, live: live_b, trip: b, rec: NONE, prev, slot: NONE, pos: 0, day, onboard: false };
            self.ride(k, &mut child, 0);
        }
    }

    #[inline]
    fn skips_after(c: &Cur<'a>, i: usize) -> bool {
        c.live.is_some_and(|l| l.any_skipped_after(i))
    }

    fn ride_alternatives(&mut self, k: usize, h: &PatDays, p: PatternIdx, i: usize, first: &Cur<'a>, before: Secs) {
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

    #[inline(never)]
    fn scan_pattern(&mut self, k: usize, p: PatternIdx, start: usize) {
        let pat = &self.patterns[p as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let (stops, flags, times) = (&self.pattern_stops[off..off + n], &self.pattern_flags[off..off + n], self.times);
        let h = self.days.pat(p);
        if h.mode & self.q.modes == 0 {
            return;
        }
        let has_live = self.live.is_some();
        let plain = !h.wraps() && (!has_live || (0..3).all(|d| self.pat_back(d, p).is_none()));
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
                    let (r, upper) = (self.s.lab[si][k - 1].ready, self.s.hot[si].bound);
                    if r < upper {
                        if let Some(nc) = self.earliest(h, p, i, r, upper) {
                            count!(6);
                            if has_live {
                                self.ride_alternatives(k, h, p, i, &nc, upper);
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
                let (sf, mut slot, mut loaded) = (self.s.sflags.get(s), NONE, false);
                if f & FLAG_NO_DROPOFF == 0 && (!has_live || !c.skipped(i)) {
                    let a = if has_live { c.arr(times, i) } else { times[c.base + 2 * i] + c.t0 };
                    if a.saturating_add(self.min_egress) < self.target_best[k] {
                        if sf & F_SLOT != 0 {
                            (slot, loaded) = (self.s.stop_slot.get(s), true);
                        }
                        slot = self.arrive_checked(k, s, slot, a, &mut c, i);
                        loaded |= slot != NONE;
                    }
                }
                if k >= 2 && sf & F_ACCESS != 0 {
                    let sl = if loaded { slot } else { self.s.stop_slot.get(s) };
                    if sl != NONE && self.walkable(sl, f, &c, i, n) {
                        continue 'outer;
                    }
                }
                if i + 1 < n && sf & F_MARKED != 0 && f & FLAG_NO_PICKUP == 0 {
                    let si = if loaded { slot } else { self.s.stop_slot.get(s) } as usize;
                    let (r, cd) = (self.s.lab[si][k - 1].ready, if has_live { c.dep(times, i) } else { times[c.base + 2 * i + 1] + c.t0 });
                    let upper = self.s.hot[si].bound.min(cd);
                    if r < upper && (!(plain && c.slot != NONE) || self.prev_dep_ge(h, i, &c, r)) {
                        if let Some(nc) = self.earliest(h, p, i, r, upper) {
                            self.follow(k, &mut c);
                            count!(6);
                            if has_live {
                                self.ride_alternatives(k, h, p, i, &nc, self.s.hot[si].bound);
                            }
                            c = nc;
                        }
                    }
                }
                i += 1;
            }
            self.follow(k, &mut c);
            return;
        }
    }

    #[inline(never)]
    fn scan_round(&mut self, k: usize) {
        self.ride_stamp = self.next_stamp();
        let mut marked = std::mem::take(&mut self.s.marked);
        let mut queue = std::mem::take(&mut self.s.queue);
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
        timed!(14, for &(s, slot) in &marked {
            let (all, si) = (days.boardable(s), slot as usize);
            let bound = self.s.hot[si].bound;
            let mut listed = bound != INF && all.len() > 1;
            if listed {
                let (ready, mut budget, list) = (self.s.lab[si][k - 1].ready, 2 * all.len() + 8, tt.stop_patterns(s));
                'days: for d in 0..3usize {
                    let (day, shift) = (&days.days[d], days.shift(d as i32 - 1));
                    if !day.sd_ok {
                        listed = false;
                        break;
                    }
                    let (lo_t, hi_t) = if has_live {
                        let (back, ahead) = self.stop_back(d, s).map_or((0, 0), |b| (b, EARLY_SLACK));
                        (ready.saturating_sub(back), bound.saturating_add(ahead))
                    } else {
                        (ready, bound)
                    };
                    if day.t_max.saturating_add(shift) < lo_t || day.t_min.saturating_add(shift) >= hi_t {
                        continue;
                    }
                    let deps = day.stop_departures(s);
                    let from = ((lo_t as i64 - shift as i64).clamp(0, (MAX_PACKED_TIME - 1) as i64) as u32) << ENT_BITS;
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
        });
        timed!(15, for &p in &queue {
            let start = std::mem::replace(self.s.queue_pos.get_existing_mut(p), u16::MAX);
            self.scan_pattern(k, p, start as usize);
        });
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

    fn transfers(&mut self, k: usize) {
        let mut improved = std::mem::take(&mut self.s.improved);
        let (onward, n_stops) = (k < self.rounds, self.s.n_stops);
        self.ready_stamp = self.next_stamp();
        let fp_slices = self.fp.map(|fp| (fp.off.as_slice(), fp.edges.as_slice()));
        let (speed, max_walk) = (self.speed, self.q.max_walk);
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
                    let to_slot = self.s.stop_slot.get(e.to);
                    let best = if to_slot != NONE { self.ready_star(k, to_slot) } else { INF };
                    if cand < best {
                        self.set_ready(k, e.to, to_slot, cand, s, best);
                    }
                }
            }
        }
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
        #[cfg(feature = "stats")]
        let t_seeds = std::time::Instant::now();
        for n in 0..self.s.acc_stops.len() {
            let (s, _, a, late) = self.s.acc_stops[n];
            let r0 = q.from.saturating_add(a - late);
            for &Boardable { pattern: p, pos, mode } in self.days.boardable(s) {
                if mode & q.modes == 0 {
                    continue;
                }
                let (i, h) = (pos as usize, self.days.pat(p));
                if window == 0 {
                    let (mut next, mut tries) = (self.earliest(h, p, i, r0, INF), 0);
                    while let Some(c) = next {
                        seeds.push(Seed { tau: c.dep(self.times, i) - a, trip: c.trip, pos, day: c.day });
                        tries += 1;
                        next = if tries < 5 && Self::skips_after(&c, i) { self.next_after(h, p, i, &c, INF) } else { None };
                    }
                } else {
                    self.trips_in(h, p, i, r0, r0.saturating_add(window), |trip, day, dep| seeds.push(Seed { tau: dep - a, trip, pos, day }));
                }
            }
        }
        #[cfg(feature = "stats")]
        stats::add(12, t_seeds.elapsed().as_nanos() as u64);
        if window == 0 {
            for i in 0..self.s.acc_stops.len() {
                let (_, slot, a, late) = self.s.acc_stops[i];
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
            seeds.sort_unstable_by(|a, b| b.tau.cmp(&a.tau).then(a.trip.cmp(&b.trip)).then(a.pos.cmp(&b.pos)));
            let mut i = 0;
            count!(1, seeds.len());
            while i < seeds.len() {
                count!(0);
                let tau = seeds[i].tau;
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
        cur.onboard = true;
        self.ride_stamp = self.next_stamp();
        for i in ob.next_pos as usize..n {
            if self.pattern_flags[off + i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let (a, st) = (cur.arr(self.times, i).max(self.q.from), self.pattern_stops[off + i]);
                if a.saturating_add(self.min_egress) < self.target_best[0] {
                    let slot = self.s.stop_slot.get(st);
                    self.arrive_checked(0, st, slot, a, &mut cur, i);
                }
            }
        }
        self.follow(0, &mut cur);
        self.transfers(0);
        self.rounds_from(1);
        self.collect(out);
    }

    fn build(&self, mut k: usize, stop: StopIdx) -> Option<Journey> {
        let (tt, s, q) = (self.tt, &*self.s, self.q);
        let egr_slot = s.stop_slot.get(stop);
        if egr_slot == NONE {
            return None;
        }
        let mut legs = Vec::with_capacity(2 * k + 3);
        let a = s.lab[egr_slot as usize][k].ride;
        let arr = a + s.egress[egr_slot as usize];
        legs.push(Leg::Egress { from: stop, dep: a, arr });
        let (mut rec_i, mut to_pos) = (s.par[egr_slot as usize].board[k], s.par[egr_slot as usize].pos[k] as usize);
        let dep;
        loop {
            let mut rec = *s.boards.get(rec_i as usize)?;
            let (first_dep, board_stop);
            loop {
                let c = self.inst(rec.trip, rec.day, rec.pos);
                let pat = &self.patterns[self.trips[rec.trip as usize].pattern as usize];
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
                    (first_dep, board_stop) = (r_dep, self.pattern_stops[pat.stops_off as usize + rec.pos as usize]);
                    break;
                }
                rec = *s.boards.get(rec.prev as usize)?;
                to_pos = self.patterns[self.trips[rec.trip as usize].pattern as usize].n_stops as usize - 1;
            }
            if rec.onboard {
                dep = q.from;
                break;
            }
            if k == 0 {
                return None;
            }
            if k == 1 && q.onboard.is_none() {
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
            let from_slot = if from == NONE { NONE } else { s.stop_slot.get(from) };
            if from_slot == NONE {
                return None;
            }
            let t_dep = s.lab[from_slot as usize][k].ride;
            let (var_m, fix_s, walk) = if from == board_stop {
                (0, 0, 0)
            } else {
                let (v, f) = self.fp?.get(from, board_stop)?;
                (v, f, ceil_walk_secs(v, f, self.speed))
            };
            legs.push(Leg::Transfer { from, to: board_stop, dep: t_dep, arr: t_dep + walk, var_m, fix_s });
            (rec_i, to_pos) = (s.par[from_slot as usize].board[k], s.par[from_slot as usize].pos[k] as usize);
        }
        legs.reverse();
        let rides = legs.iter().filter(|l| matches!(l, Leg::Ride { stay_seated: false, .. })).count();
        Some(Journey { dep, arr, transfers: rides.saturating_sub(1) as u8, legs })
    }
}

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
            if b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers || j < i) {
                keep[i] = false;
                break;
            }
        }
    }
    let mut it = keep.into_iter();
    v.retain(|_| it.next().unwrap());
    v
}
